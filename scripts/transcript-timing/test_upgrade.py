from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import upgrade


class UpgradeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.managed = self.root / "managed"
        self.legacy = self.root / "legacy"
        self.snapshot = self.root / "snapshot"
        for directory in (self.managed / "transcripts", self.legacy, self.snapshot / "managed-audio/transcripts"):
            directory.mkdir(parents=True)
        self.journal = self.root / "progress.json"
        self.state = {}
        self.manifest = {"roots": {"managed-audio": str(self.managed), "legacy-audio": str(self.legacy)},
                         "snapshot": str(self.snapshot)}
        self.record = self.fixture("clip.wav")
        self.report = {"adequate": True, "coverage": {"timedWindows": [0]}}

    def fixture(self, name):
        source = self.managed / name
        source.write_bytes(b"synthetic identity")
        record = {"file": name, "root": "managed-audio", "storage": name,
                  "sha256": upgrade.digest(source), "cache": name + ".transcript.json",
                  "locale": "en_US", "classification": "passage", "coverage": {"passageWindows": [0]}}
        destination = self.managed / "transcripts" / record["cache"]
        old = dict(sourceHash=record["sha256"], storagePath=name,
                   segments=[dict(text="Synthetic speech checks the upgrade", start=0, duration=2)])
        destination.write_text(json.dumps(old))
        record["previous"] = upgrade.digest(destination)
        (self.snapshot / "managed-audio/transcripts" / record["cache"]).write_bytes(destination.read_bytes())
        return record

    def recognize(self, args, **kwargs):
        self.assertEqual(args[1], "stage")
        candidate = json.loads((self.managed / "transcripts" / (args[3] + ".transcript.json")).read_bytes())
        candidate["engine"] = "Apple SpeechTranscriber (on-device)"
        Path(args[-1]).write_text(json.dumps(candidate))
        return subprocess.CompletedProcess(args, 0, json.dumps(self.report), "")

    def process(self, record=None, guard=lambda: None):
        return upgrade.process(record or self.record, self.manifest, self.journal, self.state, "helper", guard)

    def assert_original(self):
        self.assertEqual(upgrade.digest(self.managed / "transcripts" / self.record["cache"]), self.record["previous"])

    def test_bypasses_passage_cache_reuses_alias_and_resumes(self):
        with patch.object(upgrade.subprocess, "run", side_effect=self.recognize) as runner:
            self.assertEqual(self.process(), "upgraded")
            self.assertEqual(self.process(self.fixture("alias.wav")), "upgraded")
            self.assertEqual(self.process(), "upgraded")
            self.assertEqual(runner.call_count, 1)
        alias = json.loads((self.managed / "transcripts/alias.wav.transcript.json").read_bytes())
        self.assertEqual(alias["storagePath"], "alias.wav")
        self.assertEqual(upgrade.digest(self.root / (self.record["cache"] + ".original")), self.record["previous"])

    def test_partial_candidate_does_not_replace(self):
        self.record["classification"] = "partial"
        self.report["adequate"] = False
        with patch.object(upgrade.subprocess, "run", side_effect=self.recognize):
            self.assertEqual(self.process(), "failed")
        self.assert_original()

    def test_recognition_failure_is_not_retried(self):
        with patch.object(upgrade.subprocess, "run", return_value=subprocess.CompletedProcess([], 1, "", "failure")) as runner:
            self.assertEqual(self.process(), "failed")
            self.assertEqual(self.process(), "failed")
            self.assertEqual(runner.call_count, 1)
        self.assert_original()

    def test_cancellation_and_late_result_leave_old_cache(self):
        checks = iter([None, KeyboardInterrupt()])
        def guard():
            if isinstance(next(checks), KeyboardInterrupt):
                raise KeyboardInterrupt()
        with patch.object(upgrade.subprocess, "run", side_effect=self.recognize):
            with self.assertRaises(KeyboardInterrupt):
                self.process(guard=guard)
            self.assertEqual(self.process(), "interrupted")
        self.assert_original()

    def test_ambiguous_basename_blocks_both_identities(self):
        (self.legacy / "clip.wav").write_bytes(b"distinct identity")
        connection = upgrade.sqlite3.connect(self.snapshot / "notes.sqlite")
        connection.execute("CREATE TABLE notes(id, title, body_html)")
        connection.close()
        with patch.object(upgrade.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
            inventory = upgrade.inventory(self.snapshot, {"managed-audio": self.managed, "legacy-audio": self.legacy}, "helper")
        self.assertFalse(inventory["recordings"])
        self.assertEqual(len(inventory["excluded"]), 1)

    def test_result_cannot_replace_changed_sidecar(self):
        destination = self.managed / "transcripts" / self.record["cache"]
        def recognize(args, **kwargs):
            result = self.recognize(args, **kwargs)
            destination.write_bytes(b"newer change")
            return result
        with patch.object(upgrade.subprocess, "run", side_effect=recognize):
            self.process()
            self.assertEqual(self.process(), "interrupted")
        self.assertEqual(destination.read_bytes(), b"newer change")

    def test_staged_change_after_validation_cannot_change_installed_bytes(self):
        staged = self.root / (self.record["cache"] + ".candidate")
        destination = self.managed / "transcripts" / self.record["cache"]
        validate = upgrade.validate
        validated_bytes = None

        def change_staged_after_validation(*args):
            nonlocal validated_bytes
            validate(*args)
            validated_bytes = staged.read_bytes()
            staged.write_bytes(b'{"unvalidated": true}')

        with patch.object(upgrade.subprocess, "run", side_effect=self.recognize):
            with patch.object(upgrade, "validate", side_effect=change_staged_after_validation):
                self.assertEqual(self.process(), "upgraded")
        self.assertEqual(destination.read_bytes(), validated_bytes)
        self.assertNotEqual(destination.read_bytes(), staged.read_bytes())
        self.assertEqual(upgrade.digest(destination), self.state[self.record["cache"]]["candidate_sha256"])

    def test_pilot_requires_explicit_selector_before_any_work(self):
        work = self.root / "work"
        args = ["upgrade.py", "pilot", "--work", str(work), "--snapshot", str(self.snapshot),
                "--managed", str(self.managed), "--legacy", str(self.legacy), "--helper", "fake-helper"]
        errors = io.StringIO()
        with patch("sys.argv", args), redirect_stderr(errors):
            with patch.object(upgrade, "process") as process, patch.object(upgrade, "install") as install:
                with patch.object(upgrade.subprocess, "run") as recognize:
                    with self.assertRaises(SystemExit) as error:
                        upgrade.main()
        self.assertEqual(error.exception.code, 2)
        self.assertIn("pilot requires --pilot", errors.getvalue())
        self.assertFalse(work.exists())
        process.assert_not_called()
        install.assert_not_called()
        recognize.assert_not_called()
        self.assert_original()

    def test_prepared_publication_reconciles_without_recognition_or_rewrite(self):
        destination = self.managed / "transcripts" / self.record["cache"]
        install = upgrade.install

        def publish_then_fail(*args):
            install(*args)
            raise OSError("synthetic failure after publication")

        with patch.object(upgrade.subprocess, "run", side_effect=self.recognize) as recognize:
            with patch.object(upgrade, "install", side_effect=publish_then_fail):
                self.assertEqual(self.process(), "prepared")
            self.state = json.loads(self.journal.read_bytes())
            self.assertEqual(self.state[self.record["cache"]]["status"], "prepared")
            self.assertEqual(upgrade.digest(destination), self.state[self.record["cache"]]["candidate_sha256"])
            before = destination.stat()
            installed_bytes = destination.read_bytes()
            with patch.object(upgrade, "install") as retry_install:
                self.assertEqual(self.process(), "upgraded")
            retry_install.assert_not_called()
            self.assertEqual(recognize.call_count, 1)
        after = destination.stat()
        self.assertEqual((after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns))
        self.assertEqual(destination.read_bytes(), installed_bytes)
        self.assertEqual(json.loads(self.journal.read_bytes())[self.record["cache"]]["status"], "upgraded")


if __name__ == "__main__":
    unittest.main()
