#!/usr/bin/env python3
"""Copy the five confirmed production recordings into laughter-test/raw/.

Opens the production database read-only to record display names and whether a
note references each file. Copies audio bytes only. Never writes the production
database or the production audio directories.
"""

import csv
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys

REPO_ROOT = Path(__file__).resolve().parents[2]
RAW_DIR = REPO_ROOT / "laughter-test" / "raw"
MANIFEST = REPO_ROOT / "laughter-test" / "manifest.csv"
DATABASE = Path.home() / "Library/Application Support/com.pythonidaer.notes/notes.sqlite"
MANAGED_ROOT = DATABASE.parent / "note-audio"
NURSERY_ROOT = Path("/Users/johnnyhammond/Documents/notesnursery/notes-export/note-audio")
PRODUCTION_ROOTS = (MANAGED_ROOT.resolve(), NURSERY_ROOT.resolve())

# Confirmed recordings. A second nursery file ends in ErectileDysfunction.mp3
# and is labeled HardRock.mp3, so it is not in this list.
RECORDINGS = (
    {
        "original_file_name": "PositiveArbymations.wav",
        "source": NURSERY_ROOT / "a6618882-4f7d-4a8c-a369-3d1c269d72b8_PositiveArbymations.wav",
    },
    {
        "original_file_name": "LongHair-Jungle.mp3",
        "source": NURSERY_ROOT / "0bd6b99c-4c0d-46e3-933d-f9774b2ba452_LongHair-Jungle.mp3",
    },
    {
        "original_file_name": "LinkedIn Year-In Review.m4a",
        "source": MANAGED_ROOT / "d2427325-fe9b-4c82-83b1-75e47bea99de.m4a",
    },
    {
        "original_file_name": "ErectileDysfunction.mp3",
        "source": NURSERY_ROOT / "b59a3012-77be-49a0-b6de-27435db9051e_ErectileDysfunction.mp3",
    },
    {
        "original_file_name": "GloveboxMMABoxingBestSet.mp3",
        "source": MANAGED_ROOT / "4624c7f7-ca64-4270-ae9c-220630504fd0.mp3",
    },
)


def duration_seconds(path):
    result = subprocess.run(
        [
            "ffprobe", "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=nw=1:nk=1",
            str(path),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return float(result.stdout.strip())


def root_name(path):
    resolved = path.resolve()
    if resolved.is_relative_to(MANAGED_ROOT.resolve()):
        return "managed"
    if resolved.is_relative_to(NURSERY_ROOT.resolve()):
        return "nursery"
    raise RuntimeError(f"{path} is outside the production audio roots.")


def open_read_only():
    uri = f"file:{DATABASE}?mode=ro"
    return sqlite3.connect(uri, uri=True)


def note_references(connection, storage_name):
    rows = connection.execute(
        "SELECT title FROM notes WHERE body_html LIKE ? ORDER BY title",
        (f"%{storage_name}%",),
    ).fetchall()
    return [title if title else "(untitled)" for (title,) in rows]


def display_name(connection, storage_name):
    row = connection.execute(
        """
        SELECT display_name FROM audio_display_names
        WHERE storage_path = ? OR storage_path LIKE ?
        ORDER BY CASE WHEN storage_path = ? THEN 0 ELSE 1 END
        LIMIT 1
        """,
        (storage_name, f"%/{storage_name}", storage_name),
    ).fetchone()
    return row[0] if row else ""


def assert_safe_source(source):
    resolved = source.resolve()
    if not resolved.is_file():
        raise RuntimeError(f"Missing recording: {source}")
    if not any(resolved.is_relative_to(root) for root in PRODUCTION_ROOTS):
        raise RuntimeError(f"Refusing to read outside production audio roots: {source}")
    name = resolved.name
    if name.startswith(".") or resolved.parent.name == "transcripts":
        raise RuntimeError(f"Refusing sidecar or staging file: {source}")


def assert_safe_destination(destination):
    resolved = destination.resolve()
    if any(resolved.is_relative_to(root) for root in PRODUCTION_ROOTS):
        raise RuntimeError(f"Refusing to write into production audio: {destination}")
    if DATABASE.resolve() == resolved:
        raise RuntimeError("Refusing to write the production database.")
    if not resolved.is_relative_to(RAW_DIR.resolve()):
        raise RuntimeError(f"Refusing to write outside laughter-test/raw: {destination}")


def copy_recordings():
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    connection = open_read_only()
    rows = []
    try:
        for recording in RECORDINGS:
            source = recording["source"]
            assert_safe_source(source)
            destination = RAW_DIR / recording["original_file_name"]
            assert_safe_destination(destination)
            shutil.copy2(source, destination)
            if destination.stat().st_size != source.stat().st_size:
                raise RuntimeError(f"Copy size mismatch for {destination.name}")
            references = note_references(connection, source.name)
            rows.append({
                "original_file_name": recording["original_file_name"],
                "storage_path": str(source),
                "display_name": display_name(connection, source.name),
                "root": root_name(source),
                "duration_seconds": f"{duration_seconds(source):.3f}",
                "referenced_by": "; ".join(references),
            })
    finally:
        connection.close()

    with MANIFEST.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    return rows


def main():
    if not DATABASE.is_file():
        sys.exit(f"Production database is missing: {DATABASE}")
    for row in copy_recordings():
        print(
            f"{row['original_file_name']}\t{row['root']}\t"
            f"{row['duration_seconds']}s\tnotes: {row['referenced_by'] or 'none'}"
        )
    print(f"Wrote {MANIFEST}")


if __name__ == "__main__":
    main()
