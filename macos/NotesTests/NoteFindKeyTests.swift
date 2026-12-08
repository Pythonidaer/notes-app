import AppKit
import WebKit
import XCTest

final class NoteFindKeyTests: XCTestCase {
    @MainActor
    func testCommandFAndControlFOpenNoteFind() {
        XCTAssertTrue(isNoteFindKeyEquivalent(keyEvent(flags: .command)))
        XCTAssertTrue(isNoteFindKeyEquivalent(keyEvent(flags: .control)))
        XCTAssertFalse(isNoteFindKeyEquivalent(keyEvent(flags: [.command, .shift])))
        XCTAssertFalse(isNoteFindKeyEquivalent(keyEvent(flags: [.control, .option])))
        XCTAssertFalse(isNoteFindKeyEquivalent(keyEvent(flags: [], characters: "f")))
    }

    @MainActor
    func testControlFIsLimitedToNoteEditorTargets() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let field = NSTextField(string: "library")
        window.contentView = field
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)

        let controlF = keyEvent(flags: .control)
        XCTAssertFalse(shouldHandleNoteFindKeyEquivalent(controlF, in: window))

        let commandF = keyEvent(flags: .command)
        XCTAssertTrue(shouldHandleNoteFindKeyEquivalent(commandF, in: window))

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let web = WKWebView(frame: root.bounds)
        let innerEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        web.addSubview(innerEditor)
        root.addSubview(web)
        window.contentView = root
        window.makeFirstResponder(innerEditor)

        XCTAssertTrue(
            shouldHandleNoteFindKeyEquivalent(controlF, in: window),
            "Control-F should work when the first responder is inside the note WKWebView."
        )
    }

    private func keyEvent(flags: NSEvent.ModifierFlags, characters: String = "f") -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 3
        )!
    }
}
