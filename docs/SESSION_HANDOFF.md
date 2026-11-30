# Notes Dev session handoff

## Repository state

The session ended on November 30, 2026 in `/Users/johnnyhammond/Documents/notes-app` on `feature/voice-recorder`. HEAD and the local `origin/feature/voice-recorder` ref both point to `4c25c24`. The local `main` ref is `4f34150`. The recorder baseline is in `8168898` and `8113bad`. This session's implementation, tests, and documentation are uncommitted in the working tree, with nothing staged. No remote refs were fetched, and nothing was committed or pushed. Read `AGENTS.md` before editing Swift APIs.

Phase 1 implementation and manual acceptance are complete. Phase 2 has not started. Carry forward the existing working tree when starting a fresh session.

## Completed work and architecture

- `AudioPlaybackCoordinator` owns one app-wide native `AVPlayer`. Inline TipTap cards, recorder sidebars, and paused recording previews share it across note windows. Attachment playback is keyed by resolved file URL. Changing the active attachment replaces the player item. Sidebar close, reopen, and waveform/transcript switches preserve the session. Playback and note presentation are separate.
- TipTap sends playback commands through `NoteEditorWebView`. The native bridge resolves playback identity before duration and sends whole-second progress to the editor. Inline Play and Pause share a stable hit area and persistent label nodes. The native timeline retains finer updates for seeking and transcript highlighting.
- `VoiceRecorderCoordinator` keeps the originating note ID. Record, Pause, Resume, and paused preview use existing capture and composition logic. Done or Close finalizes the M4A and inserts it into the originating note. Attachment removal preserves the audio file.
- The current Speech pipeline uses `SFSpeechRecognizer` with on-device requests. `LiveTranscriber` uses the buffer request for microphone capture, and `TranscriptionService` uses the URL request for saved files. Opening an uncached clip's transcript can start recognition. Sidecars preserve timestamped segments and are checked against a source SHA-256 hash. A matching sidecar is used as the transcript.
- Notes Dev has a separate Xcode scheme, build configuration, app identity, and sandbox container. `LibraryStorage` routes database, playback, recording, duplication, and sidecar I/O. Dev storage requires the expected container and fixture marker, rejects symlinks, hard links, special files, and foreign-owned entries, and has no production fallback. The running app holds a shared fixture lock. Seed, update and reset use an exclusive lock.
- The Notes Dev launcher allows exactly `com.apple.security.app-sandbox`, `com.apple.security.device.microphone`, and `com.apple.security.network.client`. The last entitlement is process-wide and was required for WebKit startup on the tested macOS 26.6.2 build. The development editor only navigates to its bundled editor page. The scheme handler limits bundled reads and a Content Security Policy blocks remote subresources and connections. The signed app has no added filesystem entitlements. The native reader fallback renders saved text and native audio controls if WebKit stops or fails to initialize. Rich-text editing and in-note Find require TipTap.
- The speech resource prepared for commit is synthesized from invented text. Seeding creates a 38.47-second WAV with an 11-segment reference transcript ending in “lighthouse” and a separate WAV attachment without a sidecar. The reference transcript uses sentence timestamps aligned to pauses. Upgrading an existing fixture updates the recognized old sample sidecar and adds the new attachment without resetting the library or rewriting the original WAV. Existing custom transcripts are preserved.

## Verification

- The final isolated suite passed 92 macOS tests and 12 Node editor tests. These include native state and segment handling, TipTap round-trips and rapid inline controls, the local resource policy, fixture update and locking, and harmless link-escape and storage-boundary tests. Tests that previously opened real library locations were removed. The unhosted test build uses separate Derived Data so Xcode's test support cannot add entitlements to the runnable app.
- The signed Notes Dev app was built, its signature and exact entitlement set verified, and its fixture checked headlessly. Runtime probes passed TipTap formatting, inline and sidebar synchronization, all 11 reference segments, blocking of remote navigation and subresources, and denial of a harmless outside-container read. The inline regression failed before the fix on hit-area and DOM stability. The signed app subsequently passed 12 alternating inline toggles and two queued clicks with the sidebar closed. That probe used programmatic clicks.
- The user reported successful manual checks of rich-text editing, shared playback, waveform seeking, sidebar controls, complete reference transcript display, uncached synthetic playback, microphone recording and transcription, and recording persistence. An intermittent rapid inline Pause issue was then fixed and verified as above. Phase 1 manual acceptance is complete per the user.
- The original Notes scheme was checked with a build-only run during the session. Production and Notes Nursery data were left untouched. Wrap-up validation covers diffs, build artifacts, and documentation.

## Wrap-up review

The editor bundle rebuilt byte-for-byte and its entry HTML references the current hashed JS and CSS. The two old generated assets are replaced by that pair. The only audio asset proposed for Git is the bundled synthetic M4A. The working-tree inventory contains no real audio, databases, SQLite journals, transcript output, or temporary probe source. Test and build output, dependencies, and local Aider files are ignored. The signed development bundle contains the three approved entitlements, and the production signing configuration was preserved.

## Outstanding work and limitations

- The existing-file recognition failure is still open. A reported 51-second WAV with audible speech displayed “No speech was found in this recording.” The current app uses that message for both Apple Speech error 1110 and a final result that produced no usable text. Neither establishes that the audio contained no speech. The actual callback, decoded format, locale, and availability for that file remain unverified.
- The cached reference is synthetic test data. It provides rendering and timestamp coverage. Automated Apple Speech recognition for the uncached WAV and modern API behavior remain unverified. The deployment target is macOS 14, so modern Apple Speech must be availability-gated and the on-device legacy path retained.
- Existing transcript tasks still have panel-coupled lifetime and cancellation edge cases. Phase 2 addresses recognition behavior and error accuracy. Phase 3 owns automatic jobs, retries, duplicate-work prevention, and transcript indexing.
- Read-only native fallback has simplified text rendering. Launch recovery of abandoned recording stages, a managed Audio Library, and new stable asset IDs remain future work. Current attachment identity uses the existing storage path and contained resolution.
- Separate signed runtime verification is needed for system sandbox and WebKit integration. The unhosted test suite cannot establish those platform behaviors alone.

## Storage and safety

| Use | Location |
| --- | --- |
| Production SQLite | `~/Library/Application Support/com.pythonidaer.notes/notes.sqlite` and adjacent SQLite sidecars if present |
| Production managed audio | `~/Library/Application Support/com.pythonidaer.notes/note-audio/` |
| Production transcript sidecars | `~/Library/Application Support/com.pythonidaer.notes/note-audio/transcripts/` |
| Legacy original audio | `/Users/johnnyhammond/Documents/notesnursery/notes-export/note-audio/` |
| Notes Dev fixture | `~/Library/Containers/com.pythonidaer.notes.swift.dev/Data/Library/Application Support/Notes Dev/fixture/` |
| Dev build and tests | `macos/.derived/dev/` and `macos/.derived/dev-tests/`, both ignored |

Use Notes Dev exclusively for development and acceptance. Keep production access, copying, backups, import, migrations, and resets outside routine development. Preserve original recordings, permissions, and all filesystem isolation. Do not copy real data into the repository. Do not launch production or modify Notes Nursery for testing. Keep network and filesystem permissions limited to the established workflow. Production entitlement settings remain unchanged.

## Development commands

- `npm run dev:seed` initializes a new synthetic fixture and refuses to replace an existing one.
- `npm run app:dev` builds and validates the signed dev app and opens it. Look for the yellow Synthetic Library banner.
- `npm run dev:update` updates speech fixtures. Quit Notes Dev first. The current local fixture has already received the update.
- `npm run dev:reset` replaces only the marked synthetic fixture with typed terminal confirmation. It discards notes and recordings made in that fixture. Preserve the existing dev library unless a reset is explicitly wanted.
- `npm run test:dev` runs the isolated automated suites without seeding the interactive library.
- `npm run build` regenerates the bundled TipTap assets from `macos/editor/`. Keep the matching hashed JS and CSS files and entry HTML together. `npm run app` is the production launch command.

## Pending production backup and verification

Backups have neither been authorized nor taken during this session. The live journal mode and WAL presence have not been inspected. Rehearse the following with a disposable database in WAL mode containing a committed row still in its WAL. This rehearsal can run without production access.

1. Obtain explicit approval for production backup access and an approved private, preferably encrypted destination outside the repository and dev container. Finish pending recording and transcript work, then quit the project’s production Notes app normally so the database and external media describe the same quiescent library.
2. Open the SQLite source read-only and use the SQLite Online Backup API or the CLI `.backup` command to write a new SQLite snapshot. Committed data visible through the WAL belongs in the snapshot. Avoid taking a raw copy of a live main file, forcing a checkpoint, deleting sidecars, changing journal mode, or using immutable mode against a live database. If a read-only connection cannot open the source and its WAL state, stop and report the condition.
3. Copy managed audio, including the transcript subtree and any staged recordings, and the legacy audio tree to separately named backup roots. Preserve names, relative paths, and bytes. Preserve links as links and review targets outside the approved trees before following them. Keep production and backup paths out of test launch configuration.
4. Verify the destination snapshot with `PRAGMA integrity_check` and compare relevant row and attachment counts in the approved backup workflow. Verify file counts and checksums, test attachment resolution from the backup roots, and sample transcript source-hash pairing. Rehearse restoring to a separate disposable location. Record what was verified, when, and any missing or skipped files. Keep the source and originals in place and show the verification results before the checkpoint is marked complete.

References are the [SQLite Online Backup API](https://www.sqlite.org/backup.html) and [SQLite WAL documentation](https://www.sqlite.org/wal.html#read_only_databases).

## Roadmap and next session

| Stage | Work |
| --- | --- |
| Phase 1 · Complete | Shared playback and voice recording. |
| Production safety checkpoint · Pending | Verify database, managed and original audio, and transcript backups. |
| Phase 2 · Pending | Reliable transcription of existing audio, including evaluation of modern Apple Speech APIs. |
| Phase 3 · Planned | Automatic background transcription and searchable transcripts. |
| Phase 4 · Planned | Native iOS companion and local device synchronization. |
| Phase 5 · Planned | Laughter detection and laughs-per-minute analytics. |

1. Confirm `git status --short --branch` and `git diff --check` in the fresh session. Review the proposed commits below. Stage or commit only after user approval. Pushing requires separate approval.
2. Rehearse the WAL-aware backup procedure on disposable files. Obtain explicit production backup approval and verify all backup components before any real-world transcription experiment.
3. Start Phase 2 only after approval. Reproduce behavior using an uncached synthetic speech WAV and a silent fixture in Notes Dev. Capture decode format, duration, locale, permission and model availability, final callback or error, and timing. Distinguish a completed empty result from recognition failure and evaluate `SpeechAnalyzer` and `SpeechTranscriber` on supported systems. Preserve on-device behavior and sidecar compatibility.
4. After backup verification and separate approval to copy that recording, the **first real-world transcription experiment should use a disposable copy of `PositiveArbymations.wav` inside Notes Dev**. Verify the approved source identity and copy checksum, assign a fixture attachment identity without reusing a reference sidecar, and use the copy for playback and recognition diagnostics. Preserve the original and keep the real audio and any resulting transcript out of Git.

## Proposed commits

1. **Share native audio playback between inline cards and the recorder sidebar.** Include the player, bridge and TipTap source, rapid-click regression, native playback tests, and generated editor bundle refresh.
2. **Add an isolated Notes Dev library and WebKit-safe fixture workflow.** Include the dedicated scheme, storage and locking, synthetic resources and updates, exact dev entitlements, local WebKit policy, native reader fallback, launcher, and isolation tests.
3. **Document Phase 1 completion, backup checkpoint, and next-session plan.** Include README, architecture pages, and this handoff.

The first two commits need hunk-level staging in shared files including the Xcode project, recorder coordinator, editor bridge and playback tests. Keep each commit buildable. Do not stage or commit until approved.
