"""Explicit offline maintenance. Keep the working directory private and outside Git."""
import argparse
from collections import Counter, defaultdict
import difflib
import fcntl
import hashlib
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import unicodedata


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1_048_576), b""):
            sha.update(chunk)
    return sha.hexdigest()


def key(name):
    return unicodedata.normalize("NFD", name).casefold()


def basename(path):
    return re.split(r"[/\\]", path.strip())[-1]


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def persist(path, value):
    payload = json.dumps(value, indent=2).encode() + b"\n"
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        stream.write(payload)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, path)
    sync_directory(path.parent)
    return payload


class Figures(HTMLParser):
    def __init__(self):
        super().__init__()
        self.references = []

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "figure" and "nn-audio-embed" in (attrs.get("class") or "").split():
            self.references.append((attrs.get("data-nn-storage-path") or "", attrs.get("data-nn-file-name") or ""))


def regular(path):
    return path.is_file() and path.resolve() == path


def inventory(snapshot, roots, helper):
    refs = defaultdict(list)
    connection = sqlite3.connect(snapshot.joinpath("notes.sqlite").as_uri() + "?mode=ro", uri=True)
    with connection:
        for note, title, body in connection.execute("SELECT id,title,body_html FROM notes"):
            figures = Figures()
            figures.feed(body or "")
            for storage, name in figures.references:
                refs[key(basename(storage))].append({"note": note, "title": title, "storage": storage, "name": name})
    connection.close()
    files = defaultdict(list)
    excluded = []
    for label, root in roots.items():
        for path in sorted(root.rglob("*")):
            relative = path.relative_to(root)
            if label == "managed-audio" and relative.parts[0] == "transcripts":
                continue
            if path.is_symlink():
                excluded.append({"root": label, "file": str(relative), "reason": "symlink"})
            elif path.is_file():
                playable = subprocess.run(["/usr/bin/afinfo", str(path)], capture_output=True).returncode == 0
                if not playable:
                    excluded.append({"root": label, "file": str(relative), "reason": "not recognized as audio"})
                    continue
                files[key(path.name)].append({"root": label, "file": str(relative), "sha256": digest(path)})
    sidecars = defaultdict(list)
    for path in sorted((roots["managed-audio"] / "transcripts").glob("*")):
        if path.name.endswith(".transcript.json"):
            sidecars[key(path.name.removesuffix(".transcript.json"))].append(path)
    recordings = []
    for name, sources in files.items():
        previous = sidecars.get(name, [])
        names = {Path(source["file"]).name for source in sources}
        references = refs.get(name, [])
        blocked = (len(names) != 1 or len({source["sha256"] for source in sources}) != 1
                   or any("/" in source["file"] for source in sources)
                   or any(basename(ref["storage"]) not in names for ref in references)
                   or len(previous) > 1)
        if blocked:
            excluded.append({"sources": sources, "references": references, "reason": "ambiguous cache basename or inaccessible nested audio"})
            continue
        source = sources[0]  # Managed root precedes legacy.
        storage = references[0]["storage"] if references else source["file"]
        filename = Path(source["file"]).name + ".transcript.json"
        destination = roots["managed-audio"] / "transcripts" / filename
        if (previous and (previous[0] != destination or not regular(previous[0]))) or (not previous and os.path.lexists(destination)):
            excluded.append({"sources": sources, "references": references, "reason": "ambiguous sidecar path"})
            continue
        record = dict(source, aliases=sources[1:], references=references, storage=storage, cache=filename,
                      previous=None, classification="missing", locale="en_US")
        if previous:
            record["previous"] = digest(destination)
            candidate = subprocess.run(
                [str(helper), "inspect", str(roots[source["root"]] / source["file"]), str(destination)],
                capture_output=True, text=True,
            )
            if candidate.returncode:
                record["classification"] = "invalid"
                record["detail"] = candidate.stderr.strip()
            else:
                decoded = json.loads(destination.read_bytes())
                record["locale"] = decoded["localeIdentifier"]
                record["storage"] = decoded["storagePath"]
                if basename(record["storage"]) != Path(source["file"]).name:
                    record["classification"] = "invalid"
                    record["detail"] = "sidecar storage path disagrees with its basename"
                else:
                    stats = json.loads(candidate.stdout)
                    record["coverage"] = stats["coverage"]
                    record["classification"] = (
                        "timed" if stats["adequate"] else
                        "partial" if any(segment.get("timedSpans") for segment in decoded["segments"]) else
                        "passage"
                    )
        recordings.append(record)
    return {
        "snapshot": str(snapshot),
        "roots": {k: str(v) for k, v in roots.items()},
        "recordings": recordings,
        "aliases_by_content": {h: [r["cache"] for r in recordings if r["sha256"] == h]
                               for h, count in Counter(r["sha256"] for r in recordings).items() if count > 1},
        "excluded": excluded,
        "missing_references": [ref for name, rows in refs.items() if name not in files for ref in rows],
        "orphan_sidecars": [str(path) for name, paths in sidecars.items() if name not in files for path in paths],
        "ref_count": sum(map(len, refs.values())),
    }


def check_identity(source, expected):
    if not regular(source) or digest(source) != expected:
        raise ValueError("Audio path or content changed")


def check_sidecar(path, previous):
    if os.path.lexists(path):
        if previous is None or not regular(path) or digest(path) != previous:
            raise ValueError("Sidecar path or bytes changed")
    elif previous is not None:
        raise ValueError("Original sidecar disappeared")


def words(document):
    return re.findall(r"\w+", " ".join(s["text"] for s in document["segments"]).casefold())


def validate(candidate, previous, report, old_report):
    if not report["adequate"]:
        raise ValueError(f"Inadequate timed word coverage: {report['coverage']}")
    if not previous:
        return
    old, new = words(previous), words(candidate)
    if len(new) < 0.8 * len(old) or difflib.SequenceMatcher(None, old, new, autojunk=False).ratio() < 0.65:
        raise ValueError("Substantial text loss or divergence compared with the old transcript")
    old_end = max(s["start"] + s["duration"] for s in previous["segments"])
    new_end = max(s["start"] + s["duration"] for s in candidate["segments"])
    if old_end - new_end > max(3, old_end * 0.10):
        raise ValueError("Candidate loses the tail of the old transcript")
    if len(set(old_report["passageWindows"]) - set(report["coverage"]["timedWindows"])) > 1:
        raise ValueError("Candidate loses timing coverage in multiple regions of the old transcript")


def install(candidate_bytes, destination, previous, source, expected, guard):
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as stream:
        temporary = Path(stream.name)
        stream.write(candidate_bytes)
        stream.flush()
        os.fsync(stream.fileno())
    try:
        guard()
        check_identity(source, expected)
        check_sidecar(destination, previous)
        if previous is None:
            os.link(temporary, destination)
        else:
            os.replace(temporary, destination)
        sync_directory(destination.parent)
    finally:
        temporary.unlink(missing_ok=True)


def process(record, manifest, journal, state, helper, quiet):
    name = record["cache"]
    if name in state:
        if state[name]["status"] == "prepared":
            destination = Path(manifest["roots"]["managed-audio"]) / "transcripts" / name
            state[name]["status"] = (
                "upgraded" if regular(destination) and digest(destination) == state[name]["candidate_sha256"]
                else "interrupted"
            )
            persist(journal, state)
        return state[name]["status"]
    if record["classification"] == "timed":
        return "timed"
    if record["classification"] == "invalid":
        return "blocked"
    root = Path(manifest["roots"]["managed-audio"])
    source = Path(manifest["roots"][record["root"]]) / record["file"]
    destination = root / "transcripts" / name
    previous = record["previous"]
    staged = journal.parent / (name + ".candidate")
    exact = journal.parent / (name + ".original")
    status = state[name] = {"status": "started", "audio_sha256": record["sha256"], "previous_sha256": previous}
    persist(journal, state)
    try:
        quiet()
        if destination.parent.resolve() != destination.parent:
            raise ValueError("Unexpected transcript directory")
        check_identity(source, record["sha256"])
        check_sidecar(destination, previous)
        original = None
        if previous is not None:
            old_bytes = destination.read_bytes()
            backup_bytes = (Path(manifest["snapshot"]) / "managed-audio/transcripts" / name).read_bytes()
            if old_bytes != backup_bytes:
                raise ValueError("Original sidecar differs from verified snapshot")
            with exact.open("xb") as stream:
                stream.write(old_bytes)
                stream.flush()
                os.fsync(stream.fileno())
            sync_directory(exact.parent)
            original = json.loads(old_bytes)
        alias = next((entry for other, entry in state.items()
                      if other != name and entry["status"] == "upgraded"
                      and entry["audio_sha256"] == record["sha256"] and entry.get("locale") == record["locale"]), None)
        if alias:
            alias_path = Path(alias["staged"])
            if not regular(alias_path):
                raise ValueError("Previously validated alias candidate changed")
            alias_bytes = alias_path.read_bytes()
            if hashlib.sha256(alias_bytes).hexdigest() != alias["candidate_sha256"]:
                raise ValueError("Previously validated alias candidate changed")
            candidate = json.loads(alias_bytes)
            candidate["storagePath"] = record["storage"]
            candidate_bytes = persist(staged, candidate)
            report = alias["coverage"]
        else:
            result = subprocess.run(
                [str(helper), "stage", str(source), record["storage"], record["locale"], str(staged)],
                capture_output=True, text=True, timeout=900,
            )
            if result.returncode == 3:
                status.update(status="unsupported", detail=result.stderr.strip())
                persist(journal, state)
                return status["status"]
            if result.returncode:
                raise ValueError(result.stderr.strip() or "Modern recognition failed")
            report = json.loads(result.stdout)
            candidate_bytes = staged.read_bytes()
            candidate = json.loads(candidate_bytes)
        if (candidate["sourceHash"] != record["sha256"] or candidate["storagePath"] != record["storage"]
                or "SpeechTranscriber" not in candidate["engine"]):
            raise ValueError("Candidate identity or recognition engine disagrees with the manifest")
        validate(candidate, original, report, record.get("coverage"))
        status.update(status="prepared", candidate_sha256=hashlib.sha256(candidate_bytes).hexdigest(),
                      coverage=report, locale=record["locale"], staged=str(staged), reused_alias=bool(alias))
        persist(journal, state)
        install(candidate_bytes, destination, previous, source, record["sha256"], quiet)
        status["status"] = "upgraded"
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        # Keep a prepared entry for recovery if the atomic write completed before an I/O error.
        if status["status"] != "prepared":
            status["status"] = "failed"
        status["detail"] = str(error)
    except KeyboardInterrupt:
        if status["status"] != "prepared":
            status["status"] = "interrupted"
        raise
    finally:
        persist(journal, state)
    return status["status"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["inventory", "pilot", "batch"])
    for option in ("work", "snapshot", "managed", "legacy", "helper"):
        parser.add_argument("--" + option, required=True, type=lambda value: Path(value).resolve())
    parser.add_argument("--pilot")
    parser.add_argument("--pilot-verified", action="store_true")
    args = parser.parse_args()
    if args.mode in {"pilot", "batch"} and not (args.pilot and args.pilot.strip()):
        parser.error(f"{args.mode} requires --pilot with an attachment name or filename")
    args.work.mkdir(mode=0o700, exist_ok=True)
    if args.work.stat().st_mode & 0o077:
        parser.error("Use a private working directory")
    manifest_path = args.work / "inventory.json"
    journal = args.work / "progress.json"
    roots = {"managed-audio": args.managed, "legacy-audio": args.legacy}

    def quiet():
        processes = subprocess.check_output(["/bin/ps", "-axo", "comm="], text=True)
        if any("/Notes.app/Contents/MacOS/Notes" in line and
               not line.strip().startswith("/System/Applications/") for line in processes.splitlines()):
            raise ValueError("Project Notes is running")

    with (args.work / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.mode == "inventory":
            if manifest_path.exists():
                parser.error("Inventory already exists")
            manifest = inventory(args.snapshot, roots, args.helper)
            persist(manifest_path, manifest)
            print(Counter(r["classification"] for r in manifest["recordings"]),
                  "references", manifest["ref_count"], "excluded", len(manifest["excluded"]),
                  "missing refs", len(manifest["missing_references"]))
            return
        manifest = json.loads(manifest_path.read_bytes())
        if manifest["snapshot"] != str(args.snapshot) or manifest["roots"] != {k: str(v) for k, v in roots.items()}:
            parser.error("Inputs differ from the inventoried roots")
        quiet()
        state = json.loads(journal.read_bytes()) if journal.exists() else {}
        pilot = [r for r in manifest["recordings"] if r["file"] == args.pilot or
                 any(ref["name"] == args.pilot for ref in r["references"])]
        if len(pilot) != 1:
            parser.error("Pilot recording did not resolve uniquely")
        if args.mode == "pilot":
            result = process(pilot[0], manifest, journal, state, args.helper, quiet)
            print(result)
            raise SystemExit(0 if result in {"upgraded", "timed"} else 2)
        if not args.pilot_verified or (pilot[0]["classification"] != "timed"
                                      and state.get(pilot[0]["cache"], {}).get("status") != "upgraded"):
            parser.error("Pilot must pass staging and production playback verification before the batch")
        outcomes = Counter()
        for record in manifest["recordings"]:
            quiet()
            status = process(record, manifest, journal, state, args.helper, quiet)
            outcomes[status] += 1
            print(sum(outcomes.values()), "of", len(manifest["recordings"]), status, flush=True)
        print(dict(outcomes))


if __name__ == "__main__":
    os.umask(0o077)
    main()
