# Notes

A local Mac app for the imported Pythonidaer library. The window has three columns: folders, the note list, and the note. A folder can contain folders and notes. A note is in one folder, or in none. All notes is a view of every note.

New notes go in the selected folder. When All notes is selected, a new note goes in Comedy. Deleting a folder asks first, then deletes that folder, the folders inside it, and their notes. Audio files stay on disk.

Production uses `~/Library/Application Support/com.pythonidaer.notes/notes.sqlite`. Managed recordings and duplicate audio live beside it in `note-audio/`, with transcript sidecars in `note-audio/transcripts/`. Imported audio stays in `/Users/johnnyhammond/Documents/notesnursery/notes-export/note-audio`. Playback resolves the attachment's final path component against the configured roots, managed first, and checks containment.

Record Audio opens the recorder from the attachment menu or Edit menu. Record, Pause, Resume, and preview paused segments. Done or Close joins the segments into one M4A and attaches it to the originating note. Inline and sidebar controls share a single native player across note windows. Closing the sidebar or switching between waveform and transcript preserves playback. A different attachment replaces the active item. The sidebar also supports rename, export, removal from the note, and inserting transcript text below the clip.

Right-click an inline audio card and choose **Move to**. Choose a folder and an existing note, or choose **New Note** and a folder to create an untitled destination. The move keeps the audio file and its cached transcript together. The source note stays in place, including any transcript text previously inserted into it. Typing Undo and Redo still apply to text edits after the move. The move itself has no Undo.

Apple Speech runs on-device. Notes attempts live recognition while recording. Opening a saved recording's transcript reads its matching cache. Choose **Transcribe** to recognize uncached audio or **Transcribe Again…** to request a replacement. Notes switches to the replacement after saving it. **Add Transcript to Note** inserts the displayed text on request.

## Build

Quit this app, then run `npm run app`. That is the Xcode build and open in one command. It sets `DEVELOPER_DIR` to `/Applications/Xcode.app/Contents/Developer`, builds the Notes scheme into `macos/.derived`, and opens `macos/.derived/Build/Products/Debug/Notes.app`. The Xcode build also rebuilds the editor. `npm run build` builds only the editor. Do not quit `/System/Applications/Notes.app`.

Library Search sits at the trailing end of the note toolbar. At constrained widths, click the magnifying glass to expand and focus the field inline. Clicking outside dismisses suggestions and ends focus while leaving the field expanded. Widening into the roomy layout resets that temporary expansion. Narrowing again shows the icon, and reopening it preserves the query and scope. While the field is empty, the suggestions menu lists Notes with Checklists and Notes with Attachments. Typing filters the list in the selected folder. The clear button empties the query and the list returns to the folder. Search matches the title, the note text, and attachment names, including an audio filename. Each word matches on its own. Command-F finds inside the open note and does not filter the list. OCR, cards, Memorize by Heart, Bluetooth sync, and laugh-aware transcription stay out. Share and lock stay out.

The toolbar appearance and interactions are accepted in Notes Dev and production. The working production app is `/Users/johnnyhammond/Documents/notes-app/macos/.derived/toolbar-production-fbf8384/Build/Products/Debug/Notes.app`, built from `fbf8384`. The verified backup and prior runnable bundle are under `/Users/johnnyhammond/NotesBackups/notes-app/toolbar-production-final-review-20261205/`. The post-review comparison found only the designated synthetic note added. The final Notes Dev suite passed 177 macOS tests and 12 editor tests. A small gutter between native toolbar items does not start a window drag. Full VoiceOver, live system Reduce Motion, and macOS 14 and 15 runtime checks remain open. See the [session handoff](docs/SESSION_HANDOFF.md#production-toolbar-acceptance).

## Isolated development

Use the **Notes Dev** scheme for development and recorder testing. The app has its own bundle ID and separate Notes Dev window titles. It can run alongside Notes. The existing `npm run app` command still builds and opens Notes with the production configuration.

| Command | Action |
| --- | --- |
| `npm run dev:seed` | Build Notes Dev and create its synthetic library. An existing fixture is preserved and the command reports that it already exists. |
| `npm run app:dev` | Activate the running Notes Dev instance. If none is running, build separately and reopen the last explicitly selected fixture, or use the standard fixture on first launch. |
| `npm run dev:update` | Quit Notes Dev first. Update the original seeded speech transcript and add an uncached speech note without resetting the fixture. |
| `npm run dev:reset` | Quit Notes Dev first. From an interactive terminal, type `RESET NOTES DEV` when prompted to replace its synthetic library. This discards notes and recordings made in the fixture. |
| `npm run test:dev` | Run editor and macOS tests with temporary fixtures. Seeding the interactive library is unnecessary. |

Ordinary `npm run app:dev` uses the same saved-file transcription policy as production. For an uncached recording, Notes uses on-device SpeechTranscriber on macOS 26 or later when available for the requested locale, and selects the legacy on-device recognizer on unsupported systems, devices, or locales. The existing `npm run app:dev -- --modern-file-transcription` spelling remains accepted and follows the same policy. Valid cached transcripts and live microphone transcription keep their existing behavior.

For review relaunches, use `npm run app:dev -- --bundle "$review_bundle" --fixture "$fixture_name"` to keep the same executable. The fixture name is the directory containing `fixture` inside the Notes Dev sandbox's Application Support. The launcher validates the signed bundle and its database before opening it. When Notes Dev is already running, the launcher reports its executable and open database and brings it forward. To switch deliberately, save and quit that instance normally, then launch with the chosen bundle and fixture. A validated explicit fixture choice is remembered across quits. A missing or invalid remembered fixture stops startup. To switch back to the standard fixture, use `--fixture "Notes Dev"` after quitting. Seed, reset, and update still target the standard fixture. The current build flushes pending editor drafts on normal quit and keeps the app open if a save fails. Older bundles lack the app-level guard, so use the launcher for them and avoid opening duplicate copies directly.

Notes Dev signs with exactly App Sandbox, microphone, outgoing-network client, and user-selected read-only file access. The launcher checks the signature and exact entitlement allowlist. The network entitlement is process-wide. The editor separately allows only its bundled page and local resources.

The dev fixture lives under `~/Library/Containers/com.pythonidaer.notes.swift.dev/Data/Library/Application Support/Notes Dev/fixture`. An invalid or missing fixture stops startup. Notes Dev uses its own App Sandbox container for SQLite, recordings, legacy-style playback, duplicate audio, and transcript sidecars. It has microphone access for recording and scoped fixture exports. Production and Notes Nursery paths are unavailable to the dev build. Production backups use a separate, explicitly approved workflow.

Select or create a destination note, then choose **Edit → Import Audio…** or **Attachment → Import Audio…**. Browse to a folder and select one or more files in the macOS Open panel. You can also drag files from Finder onto the note’s editor area, including an empty note. The importer validates the audio content, copies supported M4A, WAV, and MP3 files into managed storage, and reports individual failures. Transcription remains an explicit action.

If system WebKit cannot start inside the development sandbox, the note opens in a native reading view. Audio cards, the recorder, and the playback sidebar work in this view. Rich-text editing and in-note Find require the WebKit editor.

`npm run test:dev` rebuilds the tracked editor bundle from source and runs unhosted macOS tests and Node editor tests. The suite uses disposable fixtures. Signed runtime checks have separately exercised the actual Notes Dev WebKit bridge and App Sandbox. Work on editor source in `macos/editor/` and include only the matching generated assets in `macos/Notes/Editor/`.

For Phase 1 acceptance, use **Synthetic speech and transcript** and **Legacy tone and missing clip** in the nested **Rehearsal** folder. Start playback inline, open the sidebar, seek and pause, close and reopen it, and switch waveform/transcript views. Verify both controls update and playback continues. Start the other clip from a separate note window and verify the previous clip stops. Then use the blank note in **Comedy** to record, pause, preview, resume, switch notes, and finish. Relaunch Notes Dev and verify the attachment plays from the originating note. The formatting note includes a checklist, table, and searchable text such as `lighthouse`. The reference transcript ends with “lighthouse.” Use **Synthetic speech without transcript** for a clip without a seeded sidecar.

## Status

Folders replaced labels. The open database was migrated in place: 158 notes, 20 root folders, no label tables, 43 audio display names. Comedy is still `4102f124-0352-4bb6-afef-05f745b0bd82`. A note that had Comedy is in Comedy. Otherwise it is in its earliest former label. One note has no folder and still appears in All notes. Do not migrate or import again. Do not modify Notes Nursery. Do not create, migrate, or import `notes.sqlite`.

Swift is the app, bundle `com.pythonidaer.notes.swift`. It refuses to create, migrate, or import the database. Quit this app and run `npm run app` to build and open it. Do not quit `/System/Applications/Notes.app`.

A save writes `title`, `body_html`, `created_at_source`, and `updated_at`. It does not write `modified_at_source`, so the list date stays the original Apple date.

The window has three columns. A folder row selects across the whole row, and only the current folder keeps the accent pill. A note opens on click. Dragging a note onto a folder, or a folder beside another folder, saves. Weekday dates such as "Wednesday, June 3, 2026 at 8:10:03 PM" group with the month instead of Unknown Date. Section labels such as Previous 30 Days and September are 15pt bold, larger than the 13pt semibold note titles, and a hairline sits under each label. The date and the opening text are 12pt regular in a lighter gray. Each note row shows the title, then one line with a short date such as 11/6/26 and the opening text, cut off at the edge. A hairline separates notes. Note titles sit farther in from the left than the section labels. The note body fills the detail panel. The date is the first line inside the note, centered, as month, day, year, at, and the time. It is small and secondary, and it scrolls with the note. It is not a pill in the toolbar. The title is the next block and scrolls with the note. The folder name is not shown there. In dark mode the note column is a darker gray than the note list, `rgb(30, 30, 30)`. Click the text to edit. Typing saves that note. Where a note had a filename caption such as Confidence.mp3, the note shows an audio player instead. The files stay in the export folder, and the storage path stays stable. There is no play button at the bottom right. The editor round-trip keeps tasks, colored text, and the audio figure.

One toolbar spans the note list and the note. The thin list/detail divider starts below it and can move independently of the toolbar controls. Dragging the flexible empty toolbar space moves the window. The selected folder's name and note count sit above the list. At compact widths the title truncates, and the toolbar separator and list More button give way to inline Search. Sort By and Group By Date remain available in the circular » menu immediately before Search. The folder sidebar collapses automatically when space is needed. A manual hide survives resizing. While a search is active, the list title is Search and the subtitle is Found n notes, Found 1 note, or No Results. Results sit under the heading Notes. The matched letters are a distinct color. The line beside the date is the part of the note where the word was found, and the folder name sits under that. Search stays in the selected folder. All notes is still every note. Command-F opens a find and replace panel over the open note. The note starts below that panel. The panel has the find field, the match count, previous and next, Done, and Replace. Checking Replace adds a second row in the panel: a Replace field as wide as the find field, then Replace and All connected together, and Done on that row under the Replace checkbox. Replace changes the current match. All changes every match in that note. Done closes the bar, keeps the replaced text, and clears the highlights. Sort By, with an up-and-down arrow, lists Default (Date Edited), Date Edited, Date Created, and Title, then a divider, then Newest First and Oldest First. Group By Date, with a calendar, lists Default (On), On, and Off. The current choice in each group is marked. Create a note sits at the leading edge of the detail controls when it fits. In the compact layout with at most one visible formatting action, it groups with overflow near Search. The formatting pill progressively moves attachment, table, checklist, and Aa into » as space runs out. They return in reverse order as the window widens. Expanded Search can move Create a note into » too. Right-click a note in the list to delete it with confirmation. Aa opens a formatting menu and closes when Aa is clicked again. Table inserts a table of two columns and two rows. Tab moves between cells and adds a row at the end. The attachment button opens a menu. The rows are Choose Photo or Video, Record Audio, and Attach File, each with its icon. Record Audio opens the recorder. Capture starts when Record is pressed. The menu has bold, italic, underline, strikethrough, a highlight pencil with the current color dot beside it, Title, Heading, Subheading, Body, Monostyled, bulleted, dashed, and numbered lists, and Block Quote. Title, Heading, Subheading, and Body apply to the selected block. Title updates the title the list shows. Double-clicking the title selects that block. New Folder is available while the folder sidebar is open. The folders header keeps the native window controls at the left and places New Folder immediately before the sidebar toggle at the trailing edge. When folders are hidden, the toolbar keeps the sidebar toggle available at the leading edge. New Folder opens a dialog with the name selected, Cancel, and OK. A folder created while another folder is selected is added inside that folder, at the end of that folder's children. The parent opens and the new folder is selected. With All notes selected, New Folder still adds a folder at the top level. The disclosure arrow sits beside the folder it opens, including on a nested folder. Deleting a folder stays on the folder's menu. Deleting a note stays in the current folder and selects the next note in that list. The last note selects the one before it. The only note leaves that folder selected and the list empty.

Highlight matches Apple Notes. The pencil and the current color dot stay in the top row. Hovering the dot shows a background behind it. Its help is "Choose a highlight color". Clicking the dot opens a separate menu of Purple, Pink, Orange, Mint, and Blue. Each row is a dot and the name, and the current color is marked. The pencil applies the current color. The mark sets the font to that color and the background to a lighter shade, a 15% wash of the same color. In dark mode, mint text measures about `rgb(99, 215, 195)`. Choosing the same color again removes the highlight. The name is stored as `data-color` on `<mark>`, so existing notes still round-trip. The TipTap Color extension stays so existing colored text, including `#2563eb`, still round-trips. Bare `<mark>` and the commands `"highlight"` and `"color"` do nothing.

## Apple Notes type

Apple Notes uses the system font. This app does too.

In the list, a section label such as Today, Previous 30 Days, or October is 15pt bold. It is white, like the title, and a hairline sits under it. The note title is 13pt semibold. The date and the opening text are 12pt regular, in a lighter gray.

In the note, the title is 22px bold with a 26px line height. The body is 13px regular with a 16px line height. A heading is 13px bold. A subheading is 13px semibold. Monospaced text is 13px. These sizes are the macOS Human Interface Guidelines stand-ins. None of them has been measured in Notes yet. The record is in `typography.md`. A highlight color, such as the teal on a title, is the highlight, not the title style. The date stays inside the note, centered at the top, small and secondary. Search is the trailing field on the note bar. A click focuses it. Typing filters the note list, including notes with attachments, and highlights the letters that matched. An empty field opens the suggestions menu. Command-F is a separate find and replace for the open note.

The note scrolls vertically only. A sideways trackpad swipe does not move it.

The target is `macos/`. Its editor is TipTap in `macos/editor/`, built into `macos/Notes/Editor/` by an Xcode phase: `cd "$SRCROOT/.." && npm exec vite -- --config macos/editor/vite.config.js build`. That build uses the root `node_modules`, including `vite`, `@tiptap/core`, and `dompurify`.

Swift rules go in `AGENTS.md`.

## Roadmap

| Stage | Scope |
| --- | --- |
| Phase 1 · Complete | Shared playback across inline and sidebar controls, voice recording, and Notes Dev acceptance. |
| Production safety checkpoint · Pending approval | Verify a SQLite snapshot and backups of managed and original audio and transcript sidecars. |
| Phase 2 | Make transcription of existing audio reliable. Evaluate modern Apple Speech APIs and retain an on-device compatibility path. |
| Phase 3 | Automatic background transcription and searchable transcripts. |
| Phase 4 | Native iOS companion and local device synchronization. |
| Phase 5 | Laughter detection and laughs-per-minute analytics. |

After separately approved production backup verification and separate approval to copy the recording, use a disposable copy of `PositiveArbymations.wav` inside Notes Dev for the first real-world transcription experiment. See the [session handoff](docs/SESSION_HANDOFF.md) for the backup procedure and next steps.

## Other backlog

Recently Deleted can go at the bottom of the folder list. A folder needs a … button that appears on hover and opens a menu for rename and the other folder actions.

The app needs the Mac menu bar at the top of the screen while it is the active application. That is the application menu, not another control in the window toolbar.

Later: review why choosing a search suggestion always asks to allow access to Documents. Compare the checklist component and the search suggestion menu with Apple Notes.

Later: the menu bar no longer has a File menu. Review the menus, and the menu for each item, against Apple Notes, then add what this app needs of its own.

Later: closing the main window leaves no Notes menu bar to reopen it from. The menu bar switches to the next app, such as Messages or Finder, so reopening takes `npm run app`. Decide whether the close button should quit the app, or whether clicking the Dock icon should reopen the window.
