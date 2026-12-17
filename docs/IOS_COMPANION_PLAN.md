# Swift Notes on iPhone and Mac

This is the implementation plan for editing the same Swift Notes library on iPhone and Mac. Both devices can work offline. You review what changed before either device replaces a version, moves something to Recently Deleted, or removes an attachment. The Mac starts as the recovery copy. The original iPhone build used sample notes. The December 17 real-library trial starts empty and pairs with Notes Dev Audio Actions; see the current session handoff.

## Plain-language checklist

1. [ ] Start a new session and paste the [starter prompt](#paste-ready-prompt).
2. [ ] Attach screenshots of Apple Notes on your iPhone. Use a sample note so your private notes stay out of view.
3. [ ] Type **Start** after uploading the screenshots.
4. [ ] Open the sample iPhone app. Check that you can find, open, edit, and reopen a note.
5. [ ] Run the app on your iPhone from Xcode. Renew the test install each week.
6. [ ] Make a sample note and recording. Check that they survive a test install expiring and being renewed.
7. [ ] Open Swift Notes on your iPhone and Mac on the same Wi-Fi. Pair them and review a few sample changes.
8. [ ] Try editing the same note on both devices. Try deleting a note on one and editing it on the other. Check that both versions can be recovered.
9. [ ] Send a sample recording. Turn Wi-Fi off during the transfer, reconnect, and check that the recording arrives and plays.
10. [ ] Make a backup and recover a sample note and recording from it.
11. [ ] Copy one real folder to the phone. Check that its notes and recordings arrived before turning on two-way changes for that folder.

## First iPhone screens

Use the supplied Apple Notes screenshots to understand what feels familiar on that phone. Start with folder navigation, a searchable note list, and an editor with a title, date, text, and formatting controls. Map the features already in Swift Notes to iPhone-sized screens. Use SwiftUI navigation, sheets, and menus, with Swift Notes typography, icons, and layout. Keep Mac navigation suited to the desktop.

The most useful screenshots are **Folders**, the **note list**, and an **open sample note**. If convenient, add one with the keyboard and formatting controls open and one with a sample attachment. Folders and note titles can appear in navigation and search, so crop or redact private material around the sample. The first session uses the screenshots to plan a small working slice. Search and formatting can follow if the first slice needs to focus on stable editing and persistence.

| Screen | First useful behavior | Where it grows |
| --- | --- | --- |
| Folders | Open a folder and see its notes. | Create, rename, and move folders. Add Recently Deleted and a Sync entry. |
| Note list | See a title, preview, and date. Open or create a note. | Search, move, and restore notes. Surface **Only on iPhone** when there is no verified Mac copy. |
| Editor | Write and reopen a sample note offline. Reuse the existing rich-text format. | Add the iPhone formatting sheet, audio playback, and recording. Show pending audio in context. |
| Sync | Pair devices and open **Review Changes**. | Show connection status, changes awaiting decisions, transfers, and an activity history. |

## Install and renew the iPhone test app

1. Open `macos/Notes.xcodeproj` in Xcode and select the **NotesPhone** scheme.
2. In **Xcode → Settings → Apple Accounts**, add your Apple Account if needed. Select the **NotesPhone** target and open **Signing & Capabilities**. Enable **Automatically manage signing** and select your **Personal Team**. Keep the team setting local to your checkout. [Run on a device](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
3. Connect and unlock the iPhone. Accept **Trust This Computer** if prompted. Select the iPhone as the NotesPhone run destination in Xcode.
4. If Xcode asks for Developer Mode, open **Settings → Privacy & Security → Developer Mode** on the iPhone, enable it, and confirm after the restart. [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
5. Press **⌘R** in Xcode. On the iPhone, open **Swift Notes**, create a sample note, then quit and reopen the app to check that the note is still there. Record the iPhone model, iOS and macOS versions, Xcode version, signing team, and bundle identifier.

Apple says a Personal Team provisioning profile expires **seven days after issuance**. Plan to rebuild and install over the existing app from Xcode regularly. Apple documents this as a personal testing route and does not promise a permanent free install. TestFlight requires Apple Developer Program membership and gives a build up to 90 days of testing. [Apple developer accounts](https://developer.apple.com/help/account/basics/about-your-developer-account) · [TestFlight overview](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)

Record the signing team and bundle ID. With a sample note and recording that exist only on the phone, let the profile expire, renew over the same app, and confirm both are still there. Separately export and restore the sample data. Use that recovery copy if an identity change or a fresh installation is required. Deleting the app removes its local data. [App-update testing](https://developer.apple.com/documentation/xcode/testing-a-release-build) · [iPhone storage and app deletion](https://support.apple.com/en-gb/108429)

## December 17 real-library trial

Open Notes Dev on **Notes Dev Audio Actions** and Swift Notes on the physical iPhone on the same Wi-Fi. Open Review Changes in both, choose Connect, allow iPhone Local Network access, compare the six-digit codes, and choose Codes Match on both screens. Confirm again after reconnecting. The review compares saved local records directly; there are no demo source pickers or manifest import/export steps.

Check the required iPhone space, including audio. Select folders, notes and recordings separately, including required parent folders and the recording’s note change. Apply Selected saves those items to the receiving library. Unselected rows stay pending. This trial retains originals and leaves removals pending. Each recording is verified by byte count and SHA-256 before becoming playable; completed recording receipts show both values. Edit a folder, note or recording name, then Refresh on the review screen to compare again. Return to the normal libraries and reopen both apps to check persistence.

The approved phone reset runs once, in place, over the existing signed app identity; it does not export, delete or reinstall the app. Production Notes stays closed. Independent recovery export/restore, signing renewal and the remaining Stage 3 failure matrix remain follow-ups before any production pilot.

## Connect the iPhone and Mac

Start with both apps open on the **same Wi-Fi network**. Use Apple’s Network framework with Bonjour discovery. Ask for Local Network permission when the user first starts pairing. Require confirmation of a matching code on both screens, then remember the trusted device. Authenticate and encrypt the connection before exchanging library information. Provide **Forget Device** and explain how to retry when permission is denied or the Mac cannot be found.

Test direct peer-to-peer Wi-Fi without a shared router on the actual phone and Mac after the same-network path works. This approach can operate without an internet connection. Bluetooth-only transfer can be evaluated separately if it becomes a requirement. The initial design needs predictable reconnects and practical transfer of large recordings, so it uses foreground Wi-Fi. [Apple’s networking guidance](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api) · [Local Network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)

## Review changes before applying them

1. Open **Review Changes** on either device. The apps compare work done since the last acknowledged sync. The preview does not change notes or move items to trash.
2. Show how many changes are ready, how many need decisions, and how much audio will transfer. Show the note title, source device, date and time, and folder path. Make the direction visible, such as **iPhone → Mac**.
3. Open a row to see what changed. Use a side-by-side comparison on the Mac and a stacked comparison on iPhone. Show the last shared version when both devices made changes. Use full dates in the comparison and shorter dates in the list.
4. Select the routine changes you want and tap **Apply Selected**. Leave deletions and conflicts unchecked until you decide. **Later** leaves a change pending. A decision that keeps one version becomes the new shared version after both devices acknowledge it. Preserve earlier versions so the decision can be reversed from history.
5. Show what finished, what remains pending, and whether each recording arrived. Keep pending items visible after a disconnect or restart. When a note changes again after preview, refresh the affected row before applying the older decision.

| Situation | What you see and decide |
| --- | --- |
| A note was added on one device | Preview its text, folder, and attachments. Select it to copy it to the other device. An empty or freshly reset phone does not imply deletions on the Mac. |
| A note was edited on one device | Preview the difference and apply it. Preserve the previous version in history. |
| The same note was edited on both devices | Show the last shared version and both edits. Offer **Keep Mac Version**, **Keep iPhone Version**, and **Keep Both**. **Keep Both** creates a separate note and syncs both notes. Start with whole-note decisions for rich text and attachment placement. |
| A note was deleted on one device | Offer **Move to Recently Deleted on Both Devices** or **Keep Note on Both Devices**. Show any edits from the other device before the decision. Restore from Recently Deleted through another syncable change. |
| A note moved, or a folder was created, renamed, or moved | Show the old and new paths and keep the item’s identity. A rename carries through to the displayed paths of its contents. Include a new parent folder when applying a dependent move, or leave the move pending. |
| The devices moved the same item differently, or a folder was deleted while the other device added or moved notes into it | Show both destinations or the affected contents. Ask where the items should go. Validate that a move cannot put a folder inside itself or one of its descendants. |
| A recording was added or replaced | Show its note, duration, size, and transfer status. Show old and new recordings in a replacement preview. Resume interrupted transfers and mark a recording available only after the receiving device verifies the complete file. |
| An audio attachment was removed, or a note with audio was deleted | Show which references are affected. **Remove from Note** changes the note. **Free Space on This Device** removes a downloaded copy only when a recoverable copy is verified elsewhere. Keep the original recoverable while any note, retained version, or Recently Deleted item still references it. Treat permanent deletion as a separate explicit action. |

## Storage, versions, and recovery

- Use independent local libraries. Keep the existing Mac database opener and storage boundaries. Give iOS its own versioned library creator in the app sandbox. Reuse portable models and the TipTap document format behind the platform-specific editor wrappers. Transfer notes, folders, and asset records with their files. Live SQLite databases and journal files stay on their respective devices.
- Give notes, folders, and recordings stable IDs. Store the parent revision or revisions of each change, its source device, and its timestamp. Compare revision history to decide whether a change advances the last common version or branches from it. A clock adjustment does not change that decision.
- Record changes durably as part of the same local save. Revalidate the reviewed revision and coordinate with open editors and autosave before applying a decision. Retries must be safe after a restart, and each peer advances its sync checkpoint only after a durable commit. If devices disconnect during application, resume the pending decision and show which device still needs to receive it.
- Keep durable deletion records so a long-offline device cannot revive deleted notes by reconnecting. Keep recoverable versions through the pilot. Decide retention and permanent cleanup policy separately after recovery works. A retired device returning later needs an explicit new baseline.
- Give audio files immutable identities and check their size and digest. Save incomplete transfers under temporary names. Publish a file for playback after verification. Keep an **Only on iPhone** indicator for notes and recordings awaiting their first verified Mac copy.
- Build an export and restore path that works independently of sync. Include notes, folders, recordings, attachment references, transcript sidecars, and the history needed to recover pending work. Existing practice data should be included in a full Mac recovery backup where present. Waveforms and other rebuildable caches can be regenerated. Test a restore to an isolated library before relying on the backup. The phone export must be accessible outside its app container before signing or device recovery is needed.

The [technical architecture](architecture/ios-and-sync.md) covers platform adapters, transport, and protocol details. Apple Notes is a visual reference for the first session. Import from Apple Notes is a separate, user-driven workflow to investigate if needed.

## Build in stages

| Stage | Deliverable and completion check |
| --- | --- |
| 1. Offline iPhone app | A simulator build with a disposable library. Navigate folders and notes, create and edit a sample note offline, then quit and reopen to verify persistence. Confirm the existing Mac target still builds and its tests pass. |
| 2. Physical-phone trial | Install with Personal Team signing. Add sample playback, then recording. Exercise microphone permission, app relaunch, profile expiry and renewal, and independent export and restore. |
| 3. Reviewable two-device sync | Use disposable libraries and real devices. Test add and edit in both directions, two edits to one note, delete-versus-edit, folder moves, a fresh phone, and audio addition and removal. Exercise wrong clocks, denied permission, canceled pairing, retry after interruption, low storage, and repeat sync. Verify that retries produce no duplicate records and a failed transfer stays visible. |
| 4. Limited production pilot | After separate approval, verify a backup and isolated restore of the existing Mac library, including its audio. Copy one selected folder to the phone first. Compare note counts, hierarchy, and playable audio, then enable two-way changes for that folder. Keep the Mac as the recovery baseline and expand scope after the pilot succeeds. |

Before device testing, record the iPhone model and iOS version, the Mac version, and the size of a typical long recording. Choose the minimum iOS target based on the actual device and Xcode support. The first session can build the simulator slice while hardware details are pending.

## Paste-ready prompt

```text
I’m starting Stage 2, the physical iPhone trial for Swift Notes, on feature/voice-recorder. I’ll install NotesPhone with Personal Team signing using the “Install and renew the iPhone test app” section of docs/IOS_COMPANION_PLAN.md. Start by checking whether Swift Notes opens on my iPhone and whether a sample note survives a relaunch. If installation is blocked, help me diagnose the exact Xcode or device error.

Use the latest pushed checkpoint on feature/voice-recorder. Read AGENTS.md, docs/WORKFLOW.md, the current entry in docs/SESSION_HANDOFF.md, and Stage 2 in docs/IOS_COMPANION_PLAN.md. Record the iPhone model, iOS and macOS versions, Xcode version, signing team, bundle identifier, and typical recording size. Keep the signing choice local.

Use disposable sample data and the NotesPhone scheme. Start with sample audio playback, then connect Record Audio and verify microphone permission, playback, and persistence after relaunch. Track the signing expiry and renewal check and the independent export and restore check as Stage 2 follow-ups. Keep pairing, sync, and production data outside this trial. Record what we verify on the physical iPhone in docs/SESSION_HANDOFF.md.
```
