# Notes Dev session handoff

## Repository state

Phase 1 implementation and manual acceptance are complete. At the start of Phase 2 diagnostics, `feature/voice-recorder` was clean at `821232f` and matched the local `origin/feature/voice-recorder` tracking ref. Commit `821232f` contains shared native playback, Notes Dev isolation and fixtures, and the Phase 1 handoff. Commit `4c25c24` adds the local Aider ignore pattern. Commits `8168898` and `8113bad` provide the recorder baseline. Read `AGENTS.md` before editing Swift APIs.

The production safety checkpoint passed. Phase 2 approval covered synthetic diagnostics, one baseline attempt from snapshot `20261130T181730Z`, a controlled format comparison using the existing disposable copy, one modern-engine evaluation of each approved development input, and signed sidebar verification of the opt-in backend. Further real-audio attempts require separate approval.

## Completed work and architecture

- `AudioPlaybackCoordinator` owns one app-wide native `AVPlayer`. Inline TipTap cards, recorder sidebars, and paused recording previews share it across note windows. Attachment playback is keyed by resolved file URL. Changing the active attachment replaces the player item. Sidebar close, reopen, and waveform/transcript switches preserve the session. Playback and note presentation are separate.
- TipTap sends playback commands through `NoteEditorWebView`. The native bridge resolves playback identity before duration and sends whole-second progress to the editor. Inline Play and Pause share a stable hit area and persistent label nodes. The native timeline retains finer updates for seeking and transcript highlighting.
- `VoiceRecorderCoordinator` keeps the originating note ID. Record, Pause, Resume, and paused preview use existing capture and composition logic. Done or Close finalizes the M4A and inserts it into the originating note. Attachment removal preserves the audio file.
- The legacy Speech pipeline uses `SFSpeechRecognizer` with on-device requests. `LiveTranscriber` uses the buffer request for microphone capture. For saved files, `TranscriptionService` selects between the legacy URL request and the modern on-device backend. Opening an uncached clip's transcript can start recognition. Sidecars preserve timestamped segments and are checked against a source SHA-256 hash. A matching sidecar is used as the transcript. Notes Dev can opt in to the macOS 26 saved-file backend described below.
- Notes Dev has a separate Xcode scheme, build configuration, app identity, and sandbox container. `LibraryStorage` routes database, playback, recording, duplication, and sidecar I/O. Dev storage requires the expected container and fixture marker, rejects symlinks, hard links, special files, and foreign-owned entries, and has no production fallback. The running app holds a shared fixture lock. Seed, update and reset use an exclusive lock.
- The Notes Dev launcher allows exactly `com.apple.security.app-sandbox`, `com.apple.security.device.microphone`, and `com.apple.security.network.client`. The last entitlement is process-wide and was required for WebKit startup on the tested macOS 26.6.2 build. The development editor only navigates to its bundled editor page. The scheme handler limits bundled reads and a Content Security Policy blocks remote subresources and connections. The signed app has no added filesystem entitlements. The native reader fallback renders saved text and native audio controls if WebKit stops or fails to initialize. Rich-text editing and in-note Find require TipTap.
- The bundled speech resource was synthesized from invented text. Seeding creates a 38.47-second WAV with an 11-segment reference transcript ending in “lighthouse” and a separate WAV attachment without a sidecar. The reference transcript uses sentence timestamps aligned to pauses. Upgrading an existing fixture updates the recognized old sample sidecar and adds the new attachment without resetting the library or rewriting the original WAV. Existing custom transcripts are preserved.

## Verification

- The Phase 1 isolated suite passed 92 macOS tests and 12 Node editor tests. These include native state and segment handling, TipTap round-trips and rapid inline controls, the local resource policy, fixture update and locking, and harmless link-escape and storage-boundary tests. Tests that previously opened real library locations were removed. The unhosted test build uses separate Derived Data so Xcode's test support cannot add entitlements to the runnable app.
- The signed Notes Dev app was built, its signature and exact entitlement set verified, and its fixture checked headlessly. Runtime probes passed TipTap formatting, inline and sidebar synchronization, all 11 reference segments, blocking of remote navigation and subresources, and denial of a harmless outside-container read. The inline regression failed before the fix on hit-area and DOM stability. The signed app subsequently passed 12 alternating inline toggles and two queued clicks with the sidebar closed. That probe used programmatic clicks.
- The user reported successful manual checks of rich-text editing, shared playback, waveform seeking, sidebar controls, complete reference transcript display, uncached synthetic playback, microphone recording and transcription, and recording persistence. An intermittent rapid inline Pause issue was then fixed and verified as above. Phase 1 manual acceptance is complete per the user.
- The original Notes scheme was checked with a build-only run during the session. Production and Notes Nursery data were left untouched. Wrap-up validation covers diffs, build artifacts, and documentation.

## Wrap-up review

The editor bundle rebuilt byte-for-byte and its entry HTML references the current hashed JS and CSS. The two old generated assets are replaced by that pair. The only audio asset in the Phase 1 commit is the bundled synthetic M4A. Test and build output, dependencies, and local Aider files are ignored. The signed development bundle contains the three approved entitlements, and the production signing configuration was preserved.

## Outstanding work and limitations

- The existing-file recognition failure is still open. A reported 51-second WAV with audible speech displayed “No speech was found in this recording.” Before the opt-in backend landed, the app used that message both for Apple Speech error 1110 and for a final result with no usable text. Neither establishes that the audio contained no speech. The approved read-only backup copy reproduced that message through the final-result path below. The comparison below identifies why the app discarded the final segment. The reason the recognizer emitted an empty final result remains open.
- The cached reference is synthetic test data. It provides rendering and timestamp coverage. The signed synthetic recognition baseline is recorded below. The modern saved-file evaluation is recorded below. The deployment target is macOS 14, so modern Apple Speech must be availability-gated and the on-device legacy path retained.
- Existing transcript tasks still have panel-coupled lifetime and cancellation edge cases. Phase 2 addresses recognition behavior and error accuracy. Phase 3 owns automatic jobs, retries, duplicate-work prevention, and transcript indexing.
- Read-only native fallback has simplified text rendering. Launch recovery of abandoned recording stages, a managed Audio Library, and new stable asset IDs remain future work. Current attachment identity uses the existing storage path and contained resolution.
- Separate signed runtime verification is needed for system sandbox and WebKit integration. The unhosted test suite cannot establish those platform behaviors alone.

## Phase 2 synthetic diagnostics

On macOS 26.6.2 (25G83), signed Notes Dev used the existing on-device file recognizer with locale `en_US`. Speech authorization was granted, and the recognizer reported both on-device support and availability. Both inputs were 38.472-second, 16 kHz mono WAVs. The existing synthetic speech attachment had a matching sidecar, so the probe used the same audio file under a fresh diagnostic identity with no matching sidecar. The silent control also had no matching sidecar. The probe called the file transcription service directly and saved no transcripts.

- The initial fixture preparation stopped at a byte-for-byte WAV comparison. A later decoded-PCM comparison found matching format and frame count and a maximum sample difference of one 16-bit quantization step.
- The first direct executable launch that reached Speech authorization was terminated before a recognizer callback. The crash report recorded a TCC privacy-usage-description violation for `NSSpeechRecognitionUsageDescription`. The signed bundle contained that key. The reason TCC reported it as missing was not established.
- A subsequent launch through macOS LaunchServices obtained Speech authorization and completed both attempts.
- Speech returned a final result in 2.004 seconds from request start, with 113 recognizer segments and no error. The app grouped the result into five transcript segments, and the last recognized word was “lighthouse.”
- Silence returned no final result and reported `kAFAssistantErrorDomain` code `1110` in 0.497 seconds from request start. This confirms the raw callback for this control. The earlier reported speech failure remains undiagnosed.

### 51-second sidebar test

- Prepared a new spoken-only, 51.299-second synthetic WAV at 16 kHz mono with a 174-word invented reference. The first synthesis produced zero frames. Other nonempty drafts measured 39.631, 48.966, and 53.851 seconds before the final script and speaking rate were selected. These were preparation attempts.
- Installed a fresh synthetic attachment under the exclusive fixture lock. The installer and sidebar both confirmed a cache miss. The first signed app launch and reopen attempt exposed no window through Accessibility. A temporary open-window menu did not expose one, an availability-guarded scene build failed, and a revised scene presentation build still exposed no Accessibility window. WindowServer later reported an offscreen window with a temporary diagnostic window host. The reason for the initial window behavior was not established.
- The normal Show Transcript action started the single recognition attempt after the attachment details loaded. The sidebar stayed open through completion and displayed seven transcript segments. On macOS 26.6.2 (25G83), the recognizer was authorized and available with on-device support, locale `en_US`, dictation hint, punctuation enabled, and partial results disabled. The final callback arrived 3.423 seconds after the request began and about 14.8 seconds after the sidebar trigger, including authorization. It returned 169 recognizer segments and no raw error.
- The saved transcript contained 174 normalized words, ending with “lighthouse.” Comparison found six changed words and no dropped passages. The saved sidecar’s source SHA-256 and attachment identity matched the audio. After an automated close action did not locate the control, reopening through the UI loaded all seven segments from the sidecar. Showing the transcript again did not start another recognition request.

## Phase 2 approved real-audio baseline

One baseline ran on November 30, 2026. The verified backup catalog linked the requested display name and saved attachment to a single legacy manifest entry. An independent regular file was added to Notes Dev under the exclusive fixture lock and checked against the manifest’s byte size and SHA-256. The fresh attachment had no sidecar. The request used the copied bytes as-is.

- Notes Dev was signature-checked and launched through `npm run app:dev`. The normal Show Transcript action ran with the sidebar open. The input was a 51.000-second WAVE file with 32-bit integer linear PCM at 22,050 Hz mono. After authorization, the macOS 26.6.2 (25G83) recognizer reported locale `en_US`, on-device support, and availability. The URL request required on-device recognition and disabled reporting partial results.
- Six non-final callbacks nevertheless arrived, with timed segments extending to 48.06 seconds. The final callback arrived 1.979 seconds after request start, about 17.2 seconds after the sidebar trigger including authorization. It contained one segment ending at timestamp zero, with no raw error domain or code. The app produced no usable transcript and entered its empty-result failure path. No cancellation was observed.
- The unchanged WAV hash was verified after the attempt. There was no saved sidecar, so cached reopening was unavailable. The recognizer returned partial evidence of speech followed by an unusable final result. The callback sequence did not establish why the final result differed. The separately approved format comparison followed this baseline.

The disposable audio and diagnostic logs are local and outside Git. Live production and Notes Nursery were not accessed, and the backup was read-only.

### Controlled audio-format comparison

The original disposable WAV remained unchanged. Two fresh attachment identities pointed to independent files. The control was byte-identical to the original, and Apple `afconvert` produced a separate signed 16-bit linear PCM WAVE derivative at 16 kHz mono. Both decoded to 51.000 seconds. File hashes and full callback metadata were recorded privately. The backup and both live sources were outside this operation.

Signed Notes Dev launched with `npm run app:dev`. Both attachments had no sidecar before recognition. The comparison used the same authorized `en_US` on-device recognizer, dictation hint, punctuation on, and partial reporting off. Each request produced six non-final callbacks with nonblank segments through 48.06 seconds, then one final callback with an empty segment string and an empty formatted string at 0.00–0.00 seconds. No raw Speech error, invalid timing, or cancellation was recorded. The control finished in 1.396 seconds. A second control request was observed and finished in 1.474 seconds with the same outcome. The converted case ran once and finished in 1.146 seconds. Neither attachment saved a sidecar.

The app’s grouping function excludes strings that become empty after trimming whitespace. A standalone check of the committed grouping code confirmed that it retains nonblank text with zero timing. The callback instrumentation directly confirmed a zero-character final segment string in both formats. The earlier baseline log lacked text counts, but its empty-result failure follows the same text filter. Conversion did not recover a usable final result in this comparison. The reason the recognizer emitted an empty final callback remains open.

### Modern saved-file engine evaluation

On macOS 26.6.2 (25G83) on Apple silicon, the opt-in signed Notes Dev probe found `SpeechTranscriber.isAvailable == true` and resolved `en_US` to `en_US`. Build and launch went through the signed development workflow with the existing entitlement allowlist. The diagnostic used a macOS 26 availability guard and the project’s macOS 14 deployment target. `AssetInventory` reported `supported` before installation. Its installation request completed in 0.765 seconds and status changed to `installed`. Recognition used the on-device `SpeechAnalyzer` and `SpeechTranscriber` path.

The probe validated each saved fixture attachment and its previously recorded SHA-256, then used fresh disposable copies with distinct identities and no sidecars. It requested audio timing and final-only reporting, excluded any non-final results from the model, explicitly finalized through the last input sample, and drained the results stream before building an `AudioTranscript` in memory. It ran sequentially with exactly two recognition attempts, both successful. Elapsed times below cover analysis, finalization, and result consumption after audio preparation.

| Input | Source and analyzer formats | Final result |
| --- | --- | --- |
| 51.299-second synthetic WAV | 16 kHz mono signed 16-bit PCM, decoded as Float32 and converted in memory to 16 kHz mono Int16 | 0.971 seconds. 10 final passages, 174 words and 174 timed runs. Passage ranges extend from 0.00 to 51.00 seconds. The transcript ended with “lighthouse.” After normalizing punctuation, case, and numeral spellings, it had two word substitutions and no omitted passages. |
| Unchanged 51.000-second disposable WAV | 22.05 kHz mono signed 32-bit PCM, decoded as Float32 and converted in memory to 16 kHz mono Int16 | 0.571 seconds. 17 final passages, 125 words and 125 timed runs. Passage ranges extend from 0.00 to 48.84 seconds. This was usable finalized output. There was no accuracy reference for the real recording, and passage timings alone do not establish word-level accuracy or completeness. |

Both streams ended normally with no errors or non-final results. Both original hashes were unchanged, the prior synthetic sidecar remained present, and the real copy still had no sidecar. The probe removed both scratch copies and persisted no transcripts. Temporary diagnostic code was removed from the working tree.

The legacy live recorder feeds microphone buffers into on-device requests, retains current and committed words, and ends input with a bounded wait when the recording finishes. It then hashes the finalized audio and saves a matching sidecar. Reopening that sidecar demonstrates cache retrieval. The saved-file probe exercised a separate input and finalization path, and no live recording behavior was changed.

### Opt-in Notes Dev saved-file backend

Quit Notes Dev normally before switching engines. Launch with `npm run app:dev -- --modern-file-transcription` to use the modern saved-file backend on macOS 26 or later. At that checkpoint the ordinary Notes Dev launch and production builds selected the legacy engine. The production policy has since been prepared as described below. The macOS 14 deployment target, live microphone pipeline, initial cache lookup, and sidecar schema are unchanged.

The modern backend resolves the locale, checks and prepares model assets, streams compatible PCM off the main actor, explicitly finishes analysis, and drains the results. Only valid finalized passages enter the model, with duplicate timing ranges consolidated. Saved-file recognition checks the original attachment hash before and after recognition. A valid existing sidecar wins, and cancellation or an empty final result does not write a completed transcript. Empty final results and recognizer failures have separate messages.

Signed runtime verification on macOS 26.6.2 used a new synthetic attachment identity and the existing unchanged real copy, both uncached. The first synthetic attempt hit a decoder error and wrote nothing. The reader now bounds its final read to the remaining frames, with automated coverage for direct and resampled EOF. The synthetic retry saved 10 passages ending in “lighthouse,” and the single real attempt saved 17 passages. Both sidecars recorded the modern engine and `en_US` and matched the original WAV hashes. The prior synthetic reference sidecar remained byte-identical. A new signed app process loaded both modern sidecars through the normal sidebar without starting another recognition request or rewriting either sidecar. There were three starts total and zero after restart. Real speech accuracy was outside this verification.

Seven new automated tests cover engine selection, asset readiness, finalized timestamp mapping and deduplication, stream completion and errors, cancellation, audio conversion at EOF, and source-hash/cache compatibility. `npm run test:dev` passed 99 macOS tests and 12 Node editor tests. Signed runtime verification used the installed English model on one Apple silicon Mac. macOS 14 runtime behavior and other locales were not exercised. No background jobs or default-engine change are included.

### Saved-file review fixes

The user accepted the disposable real recording’s transcript as usable with some incorrect words. That acceptance applies to that recording. The review follow-up used synthetic data only.

Saved-file recognition and save retries now belong to a single current request. Closing the owning window or removing its canvas cancels that request. An older or canceled request cannot publish a result, change a newer request’s status, or persist a sidecar. Live recording continues to use its existing lifecycle.

A completed transcript stays visible if its sidecar cannot be saved. The sidebar shows the save failure separately and offers Retry Save, which checks the current source hash and uses the completed transcript already in memory. Cache reads and preservation require nonblank segments with finite, nonnegative timing. An invalid matching sidecar is a cache miss and remains on disk until a successful atomic replacement. Valid sidecars remain byte-for-byte unchanged.

`npm run test:dev` passed 105 macOS tests and 12 Node editor tests. New tests host the teardown modifier in an AppKit window and use controlled late-return doubles for model preparation, finalization, and supersession. They also cover retaining the completed transcript after a write failure and invalid and valid sidecar handling. In signed Notes Dev, a fresh uncached synthetic attachment started modern analysis. Closing its owning window about 0.19 seconds later invoked canvas teardown and stopped the analyzer. There was no completion event or sidecar write, and the pre-existing synthetic sidecar remained byte-for-byte unchanged. Earlier desktop automation attempts could not focus the window and started no requests.

### Input and cache validation follow-up

- The analyzer reader now raises a corrupt-file error if decoding returns no frames while the input still declares frames remaining. A synthetic truncation check also found that AVAudioFile can report a shorter length for a truncated WAV. The reader now checks the declared RIFF/WAVE container and chunk lengths before analysis. Tests cover standard WAV truncation, a shortened outer header with a truncated inner chunk, direct and converted zero-frame reads, and normal EOF.
- Modern finalized timings are checked against the duration of the PCM supplied to the analyzer. One sample of tolerance covers boundary rounding. Malformed or out-of-range finalized timings fail the request. Trailing silence is allowed, and timestamps are preserved as returned.
- Saved transcript rows use their order in the transcript for identity. Existing valid sidecars retain the same schema and bytes. Signed Notes Dev displayed two synthetic cached rows with identical timestamps as separate rows without changing their sidecar.
- A recognition double replaced the synthetic source before returning final passages. The request raised `sourceChanged`, created no new transcript, and preserved the previous sidecar byte-for-byte.

The latest `npm run test:dev` passed 111 macOS tests and 12 Node editor tests. Container checks cover standard RIFF/WAVE. Other formats rely on decoder errors and expected-frame checks. Apple asset-download cancellation and cancellation at a specific platform finalization stage remain platform verification limits.

### Production saved-file selection prepared

Production now prefers `SpeechAnalyzer` with `SpeechTranscriber` for uncached saved files on macOS 26 and later when the device reports availability and Apple Speech resolves the requested locale to a supported locale. Older systems, unsupported devices, and unsupported locales select the legacy on-device URL recognizer before recognition starts. An available but missing model goes through the existing asset preparation path. Asset, decoding, and recognition errors follow the normal error path. Cancellation stops the request through the existing lifecycle. Each request uses one engine.

Notes Dev still defaults to legacy. Launching it with `npm run app:dev -- --modern-file-transcription` exercises the production capability-based policy with the isolated fixture. A usable matching sidecar is loaded before engine selection. Recognition still hashes the original audio, and matching valid sidecars, their schema, and the live microphone pipeline are preserved.

On December 2, 2026, `npm run test:dev` passed 114 macOS tests and 12 editor tests. The production `Notes` scheme passed a build-only `xcodebuild` run using separate Derived Data. The initial command-sandbox attempts failed in Xcode’s Swift macro service. Both passed on rerun outside that sandbox. The production app was never launched, and the production library, Notes Nursery, and backup were outside this validation.

The isolated selection tests cover automatic selection with a resolved locale, Notes Dev opt-in and default, unavailable devices, and unsupported locales. Prior signed runtime evidence covers macOS 26.6.2 on one Apple silicon Mac with `en_US`. Older macOS runtime behavior, other device and locale combinations, Apple asset-download cancellation, and cancellation at a specific Apple finalization stage remain unverified.

### Separately approved one-recording production trial

1. Obtain separate approval for a production launch, the one named uncached saved recording, and any backup or verification access. Establish whether snapshot `20261130T181730Z` still covers the current library, including the database, managed audio and transcripts, and legacy audio dependencies. If the library has changed or freshness cannot be established, obtain approval and make a fresh verified backup with an independent disposable restore before launching production.
2. Launch the build for the trial and open only the approved attachment. Confirm it has no valid matching sidecar, then use Show Transcript once. If a valid sidecar exists, keep it and stop the recognition trial. Keep the owning window open for the attempt. Record the selected engine, locale, and outcome. If model preparation or recognition fails, report the failure and stop.
3. On success, assess the transcript while listening to that recording, check the sidecar's engine, locale, and source SHA-256, and verify the original audio hash. After a normal quit and relaunch, reopen the same transcript and verify that the cache loads without a recognition start or a sidecar rewrite. Keep audio, transcript content, and verification details private.

### One-recording production trial completed

On December 2, 2026, the project’s production Notes process was closed and the approved database and audio sources had no open handles. A fresh private backup at `~/NotesBackups/notes-app/20261202T173050Z/` passed verification before the production launch. The November 30 snapshot was preserved. The read-only SQLite Online Backup API created a standalone database with matching counts and a passing integrity check. The source used DELETE journal mode and had no adjacent SQLite sidecars. Both audio roots matched their relative inventories, file sizes, and SHA-256 checksums. All 42 attachments resolved, the existing transcript matched its source hash, and no links required review. An independent disposable restore passed the same checks using its own roots and was removed afterward.

The verified snapshot identified exactly one `PositiveArbymations.wav` attachment. Before launch, the live WAV matched its snapshot hash and had no sidecar. The signed production build opened through LaunchServices. The production log recorded one modern recognition start and one completion 0.736 seconds later, covering analysis and finalization after audio preparation. The initial transcript was already open when the sidebar state was verified, so the initiating UI action was not directly observed. The resulting sidecar recorded `Apple SpeechTranscriber (on-device)`, locale `en_US`, and 17 finalized passages. Its source hash matched the original WAV. No recognition retry or other attachment was exercised.

After a normal quit and relaunch, the same recording’s transcript displayed a passage verified against the sidecar through Accessibility. The sidecar retained the same SHA-256, modification time, and inode. The production log recorded zero modern recognition starts after relaunch. Cache loading is inferred from the matching displayed passage, unchanged sidecar, and recognition log because production does not emit the Notes Dev cache-hit log. A final comparison with the snapshot found that production database schema and application rows matched and the new transcript sidecar was the only audio inventory change. No listening or accuracy assessment was performed. Private manifests, transcript data, and detailed logs remain outside Git.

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

## Production safety checkpoint

Passed on November 30, 2026. The user reviewed and accepted snapshot `20261130T181730Z` and its independent disposable restore. The production app was closed, and the read-only SQLite Online Backup API produced a standalone snapshot. Integrity and row-count checks passed. The managed and legacy audio trees matched their source inventories, byte sizes, and SHA-256 checksums. All 42 saved audio attachments resolved, with no missing, invalid, or shadowed attachments. The transcript sidecar matched its source audio hash. The restore repeated verification using only restored roots and was removed afterward.

The backup is private and encrypted at rest by FileVault on the Mac’s internal drive. It does not protect against loss or failure of that drive. Detailed manifests and verification records are kept with the backup outside the repository and development storage.

### Procedure for future backups

The procedure was rehearsed with disposable synthetic data containing a committed row still in its WAL.

1. Obtain explicit approval for production backup access and an approved private, preferably encrypted destination outside the repository and dev container. Finish pending recording and transcript work, then quit the project’s production Notes app normally so the database and external media describe the same quiescent library.
2. Open the SQLite source read-only and use the SQLite Online Backup API or the CLI `.backup` command to write a new SQLite snapshot. Committed data visible through the WAL belongs in the snapshot. Avoid taking a raw copy of a live main file, forcing a checkpoint, deleting sidecars, changing journal mode, or using immutable mode against a live database. If a read-only connection cannot open the source and its WAL state, stop and report the condition.
3. Copy managed audio, including the transcript subtree and any staged recordings, and the legacy audio tree to separately named backup roots. Preserve names, relative paths, and bytes. Preserve links as links and review targets outside the approved trees before following them. Keep production and backup paths out of test launch configuration.
4. Verify the destination snapshot with `PRAGMA integrity_check` and compare relevant row and attachment counts in the approved backup workflow. Verify file counts and checksums, test attachment resolution from the backup roots, and sample transcript source-hash pairing. Rehearse restoring to a separate disposable location. Record what was verified, when, and any missing or skipped files. Keep the source and originals in place and show the verification results before the checkpoint is marked complete.

References are the [SQLite Online Backup API](https://www.sqlite.org/backup.html) and [SQLite WAL documentation](https://www.sqlite.org/wal.html#read_only_databases).

## Roadmap and next session

| Stage | Work |
| --- | --- |
| Phase 1 · Complete | Shared playback and voice recording. |
| Production safety checkpoint · Passed | Fresh snapshot `20261202T173050Z` and independent restore verified. November 30 snapshot preserved. |
| Phase 2 · One-recording production trial completed | Modern recognition and cached reopening verified for the approved recording. |
| Phase 3 · Planned | Automatic background transcription and searchable transcripts. |
| Phase 4 · Planned | Native iOS companion and local device synchronization. |
| Phase 5 · Planned | Laughter detection and laughs-per-minute analytics. |

Broader compatibility testing and automatic library processing are separate work. Further real-audio trials require separate approval. Keep real audio and resulting transcripts outside Git.
