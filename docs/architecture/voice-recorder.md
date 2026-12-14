# VoiceRecorder and audio attachments

Phase 1 playback and recording are implemented and accepted on `feature/voice-recorder`. See [architecture overview](README.md) for current code and database restrictions.

## Implemented so far

- Record Audio (waveform icon) in the attachment menu and Edit menu slides `VoiceRecorderPanel` in beside the note, modeled on the Notes panel. Red circle records; while recording a wide pill with red bars pauses; while paused a red RESUME pill resumes, Play and ±15 s are enabled, and the Done checkmark turns the accent color. The waveform scrolls past a fixed playhead and can be dragged to scrub. The ••• menu has Rename, Save Attachment, Copy Transcript, and Delete / Remove from Note. Done and Close slide the panel out.
- `VoiceRecorderCoordinator` owns state and the originating note ID. Done/Close inserts through `EditorBridge.insertAudioAttachment(_:)` (JSON payload, TipTap transaction, undoable) when that note is in the editor, otherwise appends the figure to the stored note through `LibraryStore.appendHTML(_:toNoteWithID:)`.
- `AudioRecordingService` uses `AVAudioEngine`, because live transcription needs the buffers. Each stretch between Record and Pause is a closed AAC/M4A segment, so a paused recording plays through an `AVMutableComposition`. Done merges segments with `AudioSegments.merge` (AppleM4A export; one segment is renamed as is). Capture refuses to start below 50 MB free, pauses when the input device changes, and stops on a write failure.
- `AudioPlaybackCoordinator` owns one app-wide `AVPlayer`. Attachments are keyed by resolved file URL and an unfinished preview uses a session UUID. The native panel and TipTap both control that session. Panel close and view switches leave attachment playback running.
- TipTap `noteAudio` preserves its saved figure and path. Play/Pause posts a native toggle. Clicking the card opens the sidebar. The editor gets file identity before duration is loaded and receives whole-second progress while the native waveform keeps finer updates. Stable label nodes and the same hit area support rapid inline clicks.
- Transcription is on-device only (`requiresOnDeviceRecognition`), and fails with an explanation when no on-device model exists. `LiveTranscriber` transcribes while recording, and the transcript is saved with the recording. Opening a saved recording's transcript reads its cache. **Transcribe** and **Transcribe Again…** explicitly request file recognition. Transcripts are sidecar JSON keyed by file name and source SHA-256. **Add Transcript to Note** inserts paragraphs tagged `data-nn-transcript-for` on request.

- Modern saved-file recognition retains optional timed text spans in new sidecars. In dark mode, the sidebar dims transcript text to gray and shows the current word in white when one complete word has unambiguous timing. Passage-only transcripts remain gray. Per-passage timestamp labels are hidden, and clicking a passage still seeks to its start. Existing caches are read as saved and gain no word timing automatically.

Not yet: launch-time recovery of abandoned `.recording-*` files (`RecordingStorage.abandonedStagingFiles` lists them), AudioAsset/AudioAttachment IDs, multiple retained ranges, and formatted transcript revisions. The Audio Library is implemented, including the December 14 speed and table follow-ups in Notes Dev.

## Development fixture

Use the sandboxed Notes Dev library for playback and recorder acceptance. Its managed speech WAV and 11-segment reference transcript, uncached copy of the same speech, legacy-style tone, missing attachment, and blank recording note exercise both audio roots and sidecar lookup. The reference text comes from the original synthesis script, with sentence timestamps aligned to pauses. Quit Notes Dev and run `npm run dev:update` to update an existing fixture while preserving its audio and notes. Recordings and duplicate audio go into the fixture's managed root. The production library and the Notes Nursery export stay outside this workflow. See [isolated macOS development](README.md#isolated-macos-development) for storage and reset behavior.

## Proposed audio tools

Attachment menu → Record Audio opens a native recording panel with Record, elapsed time, input level, and Stop. Record starts capture only after permission. Stop finalizes a playable file. The user can insert it into the original note, keep it in the audio library, or discard it. Switching notes must not attach the result to a different note.

**Import Audio…** accepts multiple WAV, MP3, and M4A files and captures the selected destination before opening the native picker. Finder file drops over the note are handled by AppKit before WebKit can process them. A drop captures the note under the pointer, and the reader fallback uses the same drop session. Core Audio identifies the actual container and AVFoundation decodes the copied audio in bounded buffers. The managed copy uses a UUID basename and a content-derived extension, and the existing figure keeps the source filename. A single SQLite update appends successful figures in selection order. Cancellation or a failed append discards the new copies. Imports use the existing playback and transcript identities. The transcript icon and **Transcribe Missing Audio** remain explicit entry points, and **Add Transcript to Note** remains manual.

**Move Audio…** is planned for the card context menu. Move only the selected card to an existing note, including notes in nested folders, or create a note in a chosen folder. Preserve its managed audio and transcript identity. The source note and destination note updates will need to commit together.

**Trim Clip** previews a selected time range and saves an independent M4A in a new note in the chosen folder. The complete original and its transcript are retained. The derived clip has a separate transcript identity and a zero-based playback timeline. Multiple ranges and existing-note destinations remain planned.

The Audio Library is in Notes Dev and production. It lists present WAV, MP3, and M4A files from the managed root and the imported export folder, with play and pause, display names, length, created date, type, and note references. Delete removes a recording that is not in any note, including an unused export-folder file. A legacy file that a note still uses stays on disk and is only detached from that note. Rename and convert are available. Convert to MP3 uses the bundled LAME helper.

The December 14 speed and table follow-ups are installed in production Notes from `421f5a9`. See the [session handoff](../SESSION_HANDOFF.md#production-install-of-audio-library-speed). Audio appears when it is selected, and the inventory scan publishes once off the main thread. Known row fields appear together; missing lengths update the length cells in place. The Delete confirmation closes before the library work. Column titles stay in a band above the rows while the rows scroll. **Convert** is one menu item whose submenu shows MP3, WAV, and M4A, with the current format disabled.

## Services and state

| Proposed component | Responsibility |
| --- | --- |
| VoiceRecorderCoordinator | Recording state, originating note ID, insertion, user-visible errors |
| AudioRecordingService | AVFoundation capture and microphone permission |
| AudioAssetRepository | Managed files, metadata, reference tracking, trash |
| AudioExportService | Decode/transcode and export a selected time range |
| TranscriptionService | Timestamped verbatim transcript and model metadata |
| TranscriptFormattingService | Optional readable formatting as a separate revision |

State: idle → requestingPermission → recording → finalizing → ready; failures include permissionDenied, inputUnavailable, diskFull, and interrupted. Repeated Stop is safe. Capture callbacks cannot touch UI or the SQLite handle. Persist a temporary recording manifest, finalize by atomic rename, and recover interrupted sessions on launch where the container permits recovery. Do not promise recovery of every interrupted compressed file.

Use AVAudioRecorder for a small Record/Stop MVP; use AVAudioEngine only if metering/streaming requirements justify it. iOS also needs an AVAudioSession adapter for route changes and interruptions. Include microphone usage descriptions and sandbox/audio-input entitlements as required by the eventual target.

## Durable model (proposed)

- AudioAsset: UUID, relativePath, originalName, MIME/container/codec, byteCount, durationMilliseconds, sampleRate, channels, contentHash, createdAt, ownership (managed/legacyExternal), availability.
- AudioAttachment: UUID, noteID, assetID, order or editor-node identity.
- AudioClip: UUID, sourceAssetID, startMilliseconds, endMilliseconds, optional materializedAssetID.
- Transcript: UUID, assetID/clipID, sourceHash, language, engine/modelVersion, raw text, timestamped segments, review status.
- TranscriptRevision: original transcript ID, formatted text, formatting options, acceptedAt.

An asset and an attachment are different: several notes can use the same asset. Clip ranges use the original timeline; exported clips have their own timeline plus a source offset. Validate 0 ≤ start < end ≤ duration.

File and database commits are not one transaction: stage/copy → verify hash and playable duration → commit metadata → attach in an undoable editor transaction. Keep a recovery journal and remove unreferenced staged files after a grace period. A failed insertion must leave a recoverable asset, not a silent loss.

## Fit the existing editor

Extend the existing `noteAudio` figure rather than inventing a second embed. Add stable assetID and attachmentID while retaining legacy storagePath parsing. Use UUID filenames for new files, preserve display names separately, and keep AudioLocator's containment and symlink checks.

Add a narrow typed bridge operation such as `insertAudioAttachment(_:in:)`. Validate payload, note identity, and editor readiness; serialize JSON instead of interpolating filenames into JavaScript. Insert/remove through TipTap transactions so undo/redo and autosave work. Update ReadingHTML parsing, sanitization allowlists, read mode, and search together. A missing asset renders a recoverable placeholder.

Legacy figures without IDs remain playable. Do not silently rewrite all imported HTML. A separately reviewed compatibility mapping can associate legacy paths with portable IDs. Undo history and other open windows count as retention references before any file purge.

## Formats and splitting

Prefer AAC in an M4A container for ordinary recording/storage. Preserve imported originals. WAV is a useful lossless working/export format but consumes more space. Renaming an extension is not conversion.

Use AVFoundation export for compatible M4A destinations and validate supported output types at runtime. MP3 encoding is a separate capability: do not assume AVAssetExportSession provides it. Isolate an optional embedded encoder (for example a reviewed LAME-based implementation) behind AudioExportService; verify licensing, build/signing, and actual device support before adopting it. No system-installed ffmpeg dependency in the shipped iOS app. Unsupported MP3 export should be explained, with M4A available.

Split UI: waveform, keyboard-accessible range controls, add split point, preview selection, and Export selected clips. Splitting creates multiple non-destructive ranges first; export each to a distinct managed asset only on request. Retain the original. Handle cancellation and disk exhaustion without partial attachments. Decode/re-encode when sample-accurate boundaries are required; compressed passthrough may not cut exactly at the selected sample.

## Optional transcription and formatting

Phase 2 evaluates `SpeechAnalyzer` and `SpeechTranscriber` on supported systems while retaining an on-device legacy path. Investigate decoded format, locale and assets, result finalization, cancellation, and error classification using disposable fixtures. Reserve an empty-transcript message for verified empty results and distinguish recognition failures. Keep timestamped sidecars compatible. Phase 3 owns automatic background jobs, duplicate-work prevention, and searchable transcript indexing. See the [handoff](../SESSION_HANDOFF.md) for the backup gate and first real-world test.

Keep verbatim timestamped text separate from formatting. Start with punctuation/paragraph cleanup, offer a preview/diff, and require Apply before replacing note text. Preserve jokes, profanity, timing markers, and original wording; generative cleanup may change meaning. Capture note revision when the job starts; if it changes, offer insertion or a new revision rather than overwriting it. An LLM formatter is optional and independent of laugh detection. Silence/music can produce transcription hallucinations; review remains necessary.

## Future transcript corrections

Store a correction overlay separately from the original recognized text and timing. Bind it to the clip and the exact recognition revision so edits cannot silently attach to replacement text. Keep timing for unambiguous same-word replacements and punctuation edits. Insertions and ambiguous mappings stay untimed, and deletions leave gaps. Passage-only caches still support passage seeking after edits. Copy Transcript and new manual Add Transcript to Note insertions would use the corrected text. Each insertion is a snapshot and later corrections leave previously inserted note text intact.

## Acceptance checks

- Permission denied, unavailable microphone, repeated Stop, interruption, cancel, and full disk have clear outcomes.
- A recording survives restart; switching notes during capture attaches only to the chosen destination.
- Import/insert/remove/undo/save/reopen round-trip without losing audio metadata.
- Legacy playback, copied-note independent audio, malicious paths, and symlink escape regression checks pass.
- Several clips export in the right order; boundaries and source offsets match playback.
- Detach from one note keeps other references playable; purging never deletes the legacy export.
- Transcription cancellation leaves the original intact; formatting cannot silently overwrite newer edits.

## Sources and implementation references

- AVFoundation export/trimming: https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/AVFoundationPG/Articles/05_Export.html
- Export session capability checks: https://developer.apple.com/documentation/avfoundation/avassetexportsession
