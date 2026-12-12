# Feature architecture plans

Phase 1 implementation and manual acceptance are complete. The linked future feature plans describe prospective work. Production backup and data access require separate approval.

## Read in this order

| Plan | Outcome |
| --- | --- |
| [Voice recorder and audio](voice-recorder.md) | Record, import, insert, remove, split, export, and optionally transcribe audio |
| [Laugh analysis](laugh-analysis.md) | Label audience reactions, evaluate local detection, and compare minutes |
| [Memorize by Heart](memorize-by-heart.md) | Practice a note by typing each word's initial |
| [iOS and nearby sync](ios-and-sync.md) | Keep a local library on each device and reconcile changes safely |

## What exists today

- SwiftUI/AppKit UI in `macos/Notes`; `LibraryStore` is a main-actor UI store.
- SQLite in `macos/NotesCore/LibraryDatabase*.swift`; the existing library must already exist. Opening refuses to create/import/migrate it.
- `LibraryModels.swift` currently imports AppKit. The directory called NotesCore is not yet a portable Swift package.
- TipTap source in `macos/editor`; generated editor assets in `macos/Notes/Editor`. Edit source, then rebuild assets through the existing build.
- `noteAudio` in `extensions.js` already round-trips audio figures and their storage metadata. Paragraphs support `data-nn-transcript-for`.
- `EditorBridge`, `ReadingHTML`, audio scheme handling, and `AudioLocator` supply existing integration points.
- Imported audio resolves from a hardcoded Mac export directory. Duplicate Note copies audio into app-owned `note-audio` beside the database. Deleting notes currently leaves audio on disk.

The root README describes the current app and development commands. The [session handoff](../SESSION_HANDOFF.md) records the verification and production safety checkpoint.

## Architectural boundaries

Views display state and send actions. Feature coordinators own workflows. Small services own recording, export, transcription, detection, and persistence. Do not put these workflows into LibraryStore or a WKWebView coordinator.

Proposed domain types are Foundation-only. Keep AppKit clipboard, colors, and drag/drop in macOS adapters; keep AVFoundation, WebKit, and network adapters separate from pure metric/game/sync rules. Extract shared code incrementally rather than moving the entire app first.

Use a serialized repository/database owner for future asynchronous writes; never share the current raw SQLite handle across tasks. Decode/model inference/file conversion run outside the main actor. Deliver progress and UI updates on the main actor. Cancellation is explicit.

## Data evolution

Do not create, migrate, import, or experiment on the user's current `notes.sqlite` or Notes Nursery export. Implement schema work against disposable fixtures and a backed-up copy first. A future, separately reviewed migration must include a version, backup/restore procedure, old-library compatibility checks, and failure recovery.

Until that migration exists, prototypes use an isolated library root and sidecar metadata. Production iOS fresh-library creation is a future requirement, not permission to change the current Mac opener.

Persist identifiers and relative managed paths, never machine-specific absolute paths, as the portable contract. Audio originals and accepted transcripts are durable user data. Waveform caches and unaccepted model predictions are reproducible.

## Isolated macOS development

The `Notes Dev` scheme uses a dedicated `Development` build configuration and the bundle identifier `com.pythonidaer.notes.swift.dev`. `LibraryStorage` selects production paths in the existing Notes configurations and the sandbox container fixture in the dev build. The dev build requires the expected container, fixture marker, database, managed audio, legacy fixture audio, and transcript directories. It rejects symlinks, hard links, special files, and foreign-owned fixture entries. SQLite, both WebKit integrations, recorder capture and finalization, duplication, and transcript I/O consume the selected storage.

The seeder shares the automated fixture schema, generates a tone, and decodes bundled synthetic speech to WAV. It stages the fixture before installing it. The application holds a shared process lock while running. Seed and reset require an exclusive lock, and reset requires interactive confirmation before replacing the marked fixture. The dev sandbox grants microphone access and keeps library writes in the container; dev attachment export is restricted to new files in the fixture's `exports` folder. The production build and storage configuration retain their existing behavior.

Notes Dev signs with App Sandbox, microphone, outgoing-network client, and user-selected read-only file access. Network access satisfies the system WebKit subprocess startup check. The development editor admits navigation only to the local document, and its scheme handler serves the entry page and bundled assets. Its Content Security Policy blocks remote scripts, media, images, styles, frames, and connections. The native audio importer reads files explicitly transferred by the Open panel or Finder drop and keeps managed output in the Notes Dev container.

If WebKit fails to start or initialize the bundled editor, the note canvas switches to a native reader and logs the failure. The reader uses saved note content and the shared playback session. The recorder can still append attachments, and sidebar attachment operations update the stored note directly while the editor is unavailable. Rich-text editing and Find remain WebKit features.

Run `npm run dev:seed` for a new fixture, `npm run dev:update` for the speech update on an existing fixture, and `npm run app:dev` for manual checks. `npm run dev:reset` replaces the fixture only after interactive confirmation and exclusive locking. Run `npm run test:dev` for the unhosted macOS and editor checks. The tests use disposable roots and harmless files to exercise database opening, legacy and managed playback resolution, recording finalization, duplication, transcript sidecars, and link-escape rejection. Production backups are a separate operation.

## Delivery roadmap

1. Phase 1 completed shared playback and voice recording.
2. The production safety checkpoint requires verified SQLite, audio, and transcript backups after explicit approval.
3. Phase 2 investigates reliable recognition of existing files and evaluates modern Apple Speech. Use synthetic fixtures first. The first real-world clip is a separately approved disposable copy of `PositiveArbymations.wav` in Notes Dev after verified backups.
4. Phase 3 adds automatic background transcription and searchable transcripts.
5. Phase 4 adds a native iOS companion and local device synchronization.
6. Phase 5 adds laughter detection and laughs-per-minute analytics.

The [session handoff](../SESSION_HANDOFF.md) describes the verification sequence for the safety checkpoint. The linked design proposals cover other product work such as Memorize by Heart.

### Review environments

Use Notes Dev with synthetic storage for everyday UI checks and local production for separately approved release checks. The two builds share the product UI and editor assets. Dev keeps its own signing identity, sandbox, and guarded storage. The fixture seed includes a compact note-list dataset, and the launcher verifies the mapped executable and open database before returning success. See the [session workflow](../WORKFLOW.md) for commands and fixture maintenance.
