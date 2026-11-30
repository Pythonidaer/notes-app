import WebKit
import XCTest

final class EditorPlaybackTests: XCTestCase {
    private let session = EditorSession()

    @MainActor
    func testLocalEditorCanEditAndBlocksExternalSubresources() async throws {
        let webView = try await session.load(session.page, localOnly: true)
        try await session.evaluate(
            """
            window.notesEditor.setNote("Fixture", "<p>Format this</p>");
            window.notesEditor.selectText("Format this");
            window.notesEditor.format("heading");
            """, in: webView
        )
        let html = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(html.contains("<h2>Format this</h2>"), html)
        let blocked = try await webView.callAsyncJavaScript(
            """
            const violations = new Set();
            const handler = event => violations.add(event.effectiveDirective);
            document.addEventListener("securitypolicyviolation", handler);
            const target = "http://127.0.0.1:9/notes-policy-probe";
            const image = document.createElement("img");
            image.src = target;
            document.body.append(image);
            const script = document.createElement("script");
            script.src = target;
            document.body.append(script);
            const outside = document.createElement("img");
            outside.src = "file:///private/tmp/notes-policy-probe";
            document.body.append(outside);
            try { await fetch(target); } catch {}
            await new Promise(resolve => setTimeout(resolve, 100));
            document.removeEventListener("securitypolicyviolation", handler);
            return [...violations].sort().join(",");
            """, arguments: [:], in: nil, contentWorld: .page
        )
        XCTAssertEqual(blocked as? String, "connect-src,img-src,script-src-elem")
        XCTAssertFalse(EditorFileServer.isLocalResource(URL(string: "https://example.invalid/index.html")!))
        XCTAssertFalse(EditorFileServer.isLocalResource(URL(string: "notes-editor://unexpected/assets/file.js")!))
        XCTAssertFalse(EditorFileServer.isLocalResource(URL(string: "notes-editor://page/assets/../../outside")!))
    }

    @MainActor
    func testAudioCardSendsNativeCommandsAndRendersSharedState() async throws {
        let path = "user/scope/Confidence.mp3"
        let html = """
        <figure data-nn-storage-path="\(path)" data-nn-file-name="Confidence.mp3"
        class="nn-audio-embed"><figcaption>Confidence.mp3</figcaption></figure>
        """
        let webView = try await session.load(session.page)
        try await session.evaluate(
            """
            window.audioMessages = [];
            window.webkit = { messageHandlers: {
              audioToggle: { postMessage: body => window.audioMessages.push(JSON.parse(body)) },
              audioSelected: { postMessage: body => window.audioMessages.push("selected") },
            } };
            window.notesEditor.setNote("Title", \(try session.json(html)), "", 7);
            document.querySelector(".nn-audio-play").click();
            """,
            in: webView
        )
        let messages = try await session.string("JSON.stringify(window.audioMessages)", in: webView)
        XCTAssertEqual(messages, #"[{"generation":7,"storagePath":"user/scope/Confidence.mp3","fileName":"Confidence.mp3","uploadedAt":""}]"#)
        let saved = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(saved.contains("data-nn-storage-path=\"\(path)\""), saved)

        try await session.evaluate(
            """
            window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 12, duration: 51, isPlaying: true});
            window.notesEditor.setAudioMetadata({path: "\(path)", key: "fixture", duration: 51}, 7);
            """, in: webView
        )
        let card = """
        (() => [
          document.querySelector(".nn-audio-play").getAttribute("aria-label"),
          document.querySelector(".nn-audio-meta").textContent,
          document.querySelectorAll(".nn-audio-card audio").length
        ].join("|"))()
        """
        let playing = try await session.string(card, in: webView)
        XCTAssertEqual(playing, "Pause|Audio · 12s / 51s|0")

        try await session.evaluate(
            """
            window.notesEditor.setHTML("<p></p>");
            window.notesEditor.setNote("Title", \(try session.json(html)), "", 8);
            window.notesEditor.setAudioMetadata({path: "\(path)", key: "fixture", duration: 51}, 7);
            """, in: webView
        )
        let beforeMetadata = try await session.string(card, in: webView)
        XCTAssertEqual(beforeMetadata, "Play|Audio|0")
        try await session.evaluate(
            """
            window.notesEditor.setAudioMetadata({path: "\(path)", key: "fixture", duration: 51}, 8);
            window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 51, duration: 51, isPlaying: false, isComplete: true});
            """, in: webView
        )
        let completed = try await session.string(card, in: webView)
        XCTAssertEqual(completed, "Play|Audio · 51s / 51s|0")
    }

    @MainActor
    func testInlineButtonKeepsItsHitTargetAndSendsRapidToggles() async throws {
        let webView = try await session.load(session.page, localOnly: true)
        let trace = try await session.string(
            """
            (() => {
              const path = "fixture.wav";
              const messages = [];
              window.webkit = {messageHandlers: {
                audioToggle: {postMessage: body => messages.push(JSON.parse(body).storagePath)},
                audioSelected: {postMessage: () => messages.push("sidebar")}
              }};
              window.notesEditor.setNote("Title",
                '<figure class="nn-audio-embed" data-nn-storage-path="fixture.wav"></figure>', "", 1);
              window.notesEditor.setAudioMetadata({path, key: "fixture"}, 1);
              const button = document.querySelector(".nn-audio-play");
              const original = button.getBoundingClientRect();
              const children = [...button.childNodes];
              button.click();
              window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 0, duration: 38, isPlaying: true});
              const playing = button.getBoundingClientRect();
              const playingLabel = button.getAttribute("aria-label");
              window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 0.04, duration: 38, isPlaying: true});
              window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 0.08, duration: 38, isPlaying: true});
              button.click();
              window.notesEditor.setAudioPlayback({key: "fixture", elapsed: 0.08, duration: 38, isPlaying: false});
              const paused = button.getBoundingClientRect();
              button.click();
              button.click();
              const stableBounds = original.x === playing.x && original.width === playing.width
                && original.x === paused.x && original.width === paused.width;
              const stableContent = children.every((child, index) => button.childNodes[index] === child);
              return [stableBounds, stableContent, playingLabel, button.getAttribute("aria-label"), ...messages].join("|");
            })()
            """, in: webView
        )
        XCTAssertEqual(trace, "true|true|Pause|Play|fixture.wav|fixture.wav|fixture.wav|fixture.wav")
    }

    @MainActor
    func testRecordedAudioInsertsAsOneUndoableFigureAfterTheTitle() async throws {
        let webView = try await session.load(session.page)
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Set list")), \(try session.json("<p>Opener</p>")))",
            in: webView
        )
        let audio = RecordedAudio(
            storagePath: "0b1e.m4a",
            fileName: "Tom & \"Jerry\"",
            mimeType: "audio/mp4",
            sizeBytes: 2048,
            uploadedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let payload = String(data: try JSONEncoder().encode(audio), encoding: .utf8) ?? ""
        let inserted = try await webView.evaluateJavaScript(
            "window.notesEditor.insertAudio(\(try session.json(payload)))"
        )
        XCTAssertEqual(inserted as? Bool, true)

        let html = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(html.contains("data-nn-storage-path=\"0b1e.m4a\""), html)
        XCTAssertTrue(html.contains("data-nn-file-name=\"Tom &amp; &quot;Jerry&quot;\""), html)
        XCTAssertTrue(html.contains("data-nn-size-bytes=\"2048\""), html)
        let title = try await session.string("window.notesEditor.getTitle()", in: webView)
        XCTAssertEqual(title, "Set list")
        let card = try await session.string(
            "document.querySelector('figure.nn-audio-card .nn-audio-name')?.textContent ?? ''",
            in: webView
        )
        XCTAssertEqual(card, "Tom & \"Jerry\"")

        let rejected = try await webView.evaluateJavaScript(
            "window.notesEditor.insertAudio(\(try session.json("{\"storagePath\":\"../escape.m4a\"}")))"
        )
        XCTAssertEqual(rejected as? Bool, false)

        try await session.evaluate("window.notesEditor.undo()", in: webView)
        let undone = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertFalse(undone.contains("0b1e.m4a"), undone)
    }

    @MainActor
    func testTableInsertsTwoByTwo() async throws {
        let webView = try await session.load(session.page)
        try await session.evaluate(
            "window.notesEditor.setNote(\(try session.json("Title")), \(try session.json("<p>Body text</p>")))",
            in: webView
        )
        try await session.evaluate("window.notesEditor.selectText(\"Body text\")", in: webView)
        try await session.evaluate("window.notesEditor.format(\"table\")", in: webView)
        let html = try await session.string("window.notesEditor.getHTML()", in: webView)
        XCTAssertTrue(html.contains("<table"), html)
        XCTAssertEqual(html.components(separatedBy: "<td").count - 1, 4, html)
        let title = try await session.string("window.notesEditor.getTitle()", in: webView)
        XCTAssertEqual(title, "Title")
    }
}
