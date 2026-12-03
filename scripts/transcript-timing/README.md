# Offline transcript timing maintenance

This tool is separate from the Notes app and is intended for an explicitly approved, backed-up maintenance run while project Notes is closed. It uses the same modern saved-file recognizer and word resolver as Notes. It reads audio in place and publishes validated sidecars.

Use distinct, non-overlapping directories for the verified snapshot, managed and legacy live audio roots, and work directory. Keep the snapshot and work directory private and outside the checkout. The lock coordinates only invocations using the same work directory. The process-name check is best effort. The operator must ensure exclusive access to the live roots during each tool invocation and any rollback, including closing project Notes and excluding other writers or tooling that uses another work directory.

From the repository root, build the staging helper with the selected Xcode toolchain:

```sh
xcrun swiftc -O -D NOTES_DEV_TESTS \
  scripts/transcript-timing/StageTranscript.swift \
  macos/NotesCore/{AudioTranscript,AudioLocator,LibraryModels,SavedFileTranscription,ReadingHTML,NoteTypography}.swift \
  macos/Notes/ModernFileTranscriber.swift -o /path/to/private/stage-transcript
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/transcript-timing -v
```

Pass the verified backup to `--snapshot`, the actual audio roots to `--managed` and `--legacy`, a private working directory to `--work`, and the helper path to `--helper`. Run `inventory` first, then `pilot --pilot "<attachment name or filename>"` with a selector that resolves uniquely. The pilot can publish a live sidecar. Review the pilot in Notes and close Notes normally before running `batch --pilot "<same selector>" --pilot-verified` with the same inputs. The batch reuses completed results for byte-identical sources with the same locale and maintains separate sidecar identities.

The inventory uses the saved locale when available and uses English (US) for uncached audio in this library. It considers timing adequate when at least 80 percent of recognized words map unambiguously and every occupied passage region has some timed words. Longer clips require at least three mapped words. Replacement also checks for substantial text divergence or loss and temporal coverage loss against the old transcript. These are conservative review thresholds and do not measure acoustic alignment. Ambiguous names, invalid identities, unsupported locales, and rejected candidates remain available for manual review.

## Resume and rollback

Keep the private work directory, including `inventory.json`, `progress.json`, staged candidates, and any `.original` recovery files. The verified snapshot is the durable recovery copy.

- `started` records an attempt before helper work begins. A crash can leave this state behind. Resume skips it.
- `prepared` records the digest of the validated candidate before publication. Resume compares the installed sidecar to that digest. A match records `upgraded` without recognition or publication. An absent or different sidecar records `interrupted` for manual review.
- `interrupted` records cancellation before preparation or an unmatched prepared recovery. Resume skips it, along with failed, unsupported, and completed attempts.

Resume with the same inputs, pilot selector, and work directory. Only entries that never started can begin new work. Preserve the journal and staged evidence. Any intentional retry needs separate review and approval.

For rollback, work from the original inventory, journal, and verified snapshot with exclusive live-root access. Resolve the exact sidecar from the inventory and confirm it is a regular file at the expected path. Before restoring or removing it, compute its SHA-256 and compare it with the journal's `candidate_sha256`. If the installed file is absent, the digest is missing, or it differs, stop and investigate.

- **Replaced sidecar.** Verify the saved `.original` bytes or the matching snapshot sidecar against the journal's `previous_sha256`. Stop on mismatch. Restore those exact bytes by atomically replacing the installed sidecar from a temporary file in its directory. Verify the restored digest.
- **New cache.** Confirm `previous_sha256` is null and the verified snapshot had no sidecar at that path. Remove only the installed cache whose digest matched the journal.

Record the rollback separately and retain the original journal. Leave notes, audio, and other sidecars untouched.
