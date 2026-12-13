# Swift Notes iPhone review checklist

These 25 items capture Johnny’s December 13, 2026 simulator feedback. The checked items have been implemented and checked in the [iPhone review sessions](SESSION_HANDOFF.md#iphone-highlight-and-format-review). The Record Audio placement and waveform icon are in the simulator build. Connecting that action to recording is part of the [physical iPhone trial](IOS_COMPANION_PLAN.md#build-in-stages).

Johnny will compare the visual details and transitions against the iPhone reference. Use native iOS control patterns, Swift Notes’ own visual treatment, and the system pink accent selectively. For new features, agree on the final Swift Notes appearance where the reference leaves a design decision open. The reference also shows iCloud status, sharing, pinning, gallery and Smart Folder controls. Keep the scope to the requested Swift Notes features.

## Folders and search

1. [x] Add a bottom Liquid Glass search field and a separate circular compose icon in Folders. Give the icon the accessible label **New Note**.
2. [x] Use the same local search experience for notes, files, and attachments. Follow the references for **Top Hits**, **Notes**, and **Attachments**, result counts, highlighted matches, note previews with folder context, and attachment rows with filename and metadata. Check the search field above the keyboard, the clear and dismiss actions, and the results when the keyboard is hidden. Use sample attachment metadata and reuse desktop search logic where practical.
3. [x] Remove **On this iPhone** below the Folders heading.
4. [x] Remove the square backing from folder icons.
5. [x] Put **All Notes** first in the same group as the other folders.
6. [x] Use the lighter Swift Notes pink for folder and ellipsis glyphs. Keep row fills neutral. Start each horizontal divider at the folder label, leaving the icon gutter clear.
7. [x] Remove the group’s perimeter stroke. In dark mode use white folder names, subdued gray dividers and counts, and a distinct gray for the disclosure chevrons. Compare the existing Mac colors and the iPhone reference before choosing the mobile values.
8. [x] Add top-right **New Folder** and **Edit** glass controls. Use the iOS text styles and compare the icon, label, sizes, and spacing against the reference.
9. [x] Animate the folder group into Edit mode. Expand the hierarchy and indent nested folders. Show the label-aligned row dividers and the divider before the reorder handles. Give each folder an ellipsis action and a drag handle except **All Notes**, which is gray and disabled in Edit mode. Support reordering siblings and dragging a folder into and out of another folder. Reject a drop into the folder itself or one of its descendants.
10. [x] Open a glass menu anchored to the row ellipsis with **Add Folder**, **Rename**, and **Delete**. Give each action an icon and style Delete as destructive. Compare the menu’s sizing, shape, and placement with the reference. Verify folder deletion with a disposable folder containing notes or subfolders.
11. [x] While editing, replace **Edit** with a pink checkmark. Tap it to animate the group back to browsing, with the saved order and hierarchy visible.

## Notes and nested folders

12. [x] Apply the neutral dark palette to the screen inside a folder, including its nested **Folders** section, note groups, headings, and secondary text.
13. [x] Remove the note-count subtitle under the folder title.
14. [x] Show the body excerpt without a date inside folders. Use the date in the section heading and keep inline dates in search results.
15. [x] Refine group corner radius, insets, row spacing, typography, colors, and truncation. Compare a single nested folder, a section with several notes, long titles, and long previews.
16. [x] Use the same bottom glass search field and round compose control as Folders. Check note groups while scrolling behind the controls.
17. [x] Add a circular Liquid Glass ellipsis button at the top right.
18. [x] From that ellipsis, expose **Add Folder**, **Move This Folder**, **Rename**, **Select Notes**, **Sort By**, and **Group By Date**. Use icons and show the current sort and grouping values under their labels.
    - **Sort By** shows **Default (Date Edited)**, **Date Edited**, **Date Created**, and **Title**, with one selected. Below a divider, show **Newest First** and **Oldest First**, with one selected. Reuse the existing note arrangement types where practical.
    - **Group By Date** shows **Default (On)**, **On**, and **Off**, with the current choice selected. Each submenu has its label and current value at the top, followed by a divider.
    - Opening either submenu moves the parent menu back, scales it down, and darkens it with more transparency. After a choice, the submenu dissolves and the parent menu returns with the updated value. Both submenu transitions were checked against Johnny’s screen recording.

## Open note

19. [x] Keep the centered timestamp hidden on open and when tapping to start editing. Reveal it only when the user scrolls back above the title. Item 19 is interpreted as the timestamp based on the screenshots and earlier feedback.
20. [x] Review note canvas and text colors, title and body typography, line and paragraph spacing, and insets against the reference. Check both reading and editing modes with a short note and a long note.
21. [x] In an open note that is still in reading mode, add a round compose icon at the bottom right. It should create a note in the current note’s folder, including when the source note was opened through All Notes or Search.
22. [x] New Note should open ready to type, with a blinking pink insertion point in the title, Back at the top left, the pink checkmark at the far top right, and the keyboard and formatting toolbar visible. Verify this from Folders, a folder’s list, and an open note.
23. [x] In reading mode place **Checklist** and **Attachment** in one glass pill at the bottom left, alongside the separate bottom-right compose icon. Keep access to the note text when it scrolls behind the controls.
24. [x] Tapping **Checklist** in reading mode inserts a checklist at the bottom or the nearest available blank line, enters editing, and puts the caret in the new item. Check empty and nonempty notes, and verify the checklist survives relaunch.
25. [ ] Connect **Record Audio** in the existing Attachment menu to the recorder during the physical iPhone trial.

The simulator checks covered persistence of folder changes, sort and grouping choices, notes, and checklist edits. The [session handoff](SESSION_HANDOFF.md) records the builds and serial suite results.
