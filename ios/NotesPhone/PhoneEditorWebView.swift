import SwiftUI
import WebKit

@MainActor
final class PhoneEditor: ObservableObject {
    @Published var isEditing = false
    @Published var loadState = LoadState.loading
    weak var webView: WKWebView?

    enum LoadState {
        case loading, ready, failed
    }

    func format(_ command: String) {
        guard loadState == .ready else { return }
        webView?.callAsyncJavaScript("window.notesEditor.format(command)", arguments: ["command": command],
                                     in: nil, in: .page, completionHandler: nil)
    }

    func finishEditing() {
        webView?.endEditing(true)
        webView?.evaluateJavaScript("document.activeElement?.blur()")
        isEditing = false
    }

    func reload() {
        loadState = .loading
        webView?.load(URLRequest(url: EditorFileServer.pageURL))
    }
}

struct PhoneEditorWebView: UIViewRepresentable {
    let noteID: String
    let library: PhoneLibrary
    let editor: PhoneEditor
    let startsEditing: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(noteID: noteID, library: library, editor: editor, startsEditing: startsEditing)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let content = config.userContentController
        content.add(context.coordinator, name: "noteChanged")
        content.add(context.coordinator, name: "noteEditing")
        content.addUserScript(WKUserScript(source: Self.mobileEditorScript, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true))

        let resources = Bundle.main.bundleURL.appending(path: "Editor", directoryHint: .isDirectory)
        config.setURLSchemeHandler(EditorFileServer(directory: resources, localOnly: true),
                                   forURLScheme: EditorFileServer.pageURL.scheme!)
        let webView = NoteEditingWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        editor.webView = webView
        webView.load(URLRequest(url: EditorFileServer.pageURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "noteChanged")
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "noteEditing")
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let noteID: String
        private let library: PhoneLibrary
        private weak var editor: PhoneEditor?
        private var lastRevision = -1
        private var shouldFocusOnLoad: Bool

        init(noteID: String, library: PhoneLibrary, editor: PhoneEditor, startsEditing: Bool) {
            self.noteID = noteID
            self.library = library
            self.editor = editor
            shouldFocusOnLoad = startsEditing
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url == EditorFileServer.pageURL && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let note = library.note(id: noteID) else {
                editor?.loadState = .failed
                return
            }
            lastRevision = -1
            let date = NoteCalendar.parse(note.modifiedAtSource)
            let arguments: [String: Any] = [
                "title": note.title,
                "html": note.bodyHTML,
                "date": date?.formatted(date: .abbreviated, time: .shortened) ?? ""
            ]
            webView.callAsyncJavaScript(
                """
                await document.fonts.ready;
                if (window.notesEditor.setNote(title, html, date, 1) === null) return false;
                const timestamp = document.querySelector(".note-date");
                if (timestamp) {
                  const height = Math.ceil(timestamp.getBoundingClientRect().height);
                  document.documentElement.style.setProperty("--note-date-height", height + "px");
                  window.scrollTo(0, height);
                }
                return true;
                """,
                arguments: arguments, in: nil, in: .page
            ) { [weak self] result in
                guard let self else { return }
                guard ((try? result.get()) as? Bool) == true else {
                    editor?.loadState = .failed
                    return
                }
                editor?.loadState = .ready
                if shouldFocusOnLoad {
                    shouldFocusOnLoad = false
                    // WebKit opens the keyboard when a native evaluation focuses the element directly.
                    webView.evaluateJavaScript("""
                        document.querySelector(".ProseMirror")?.focus({ preventScroll: true });
                        window.notesEditor.focusStart();
                        """)
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            editor?.isEditing = false
            editor?.loadState = .failed
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url == EditorFileServer.pageURL,
                  editor?.loadState == .ready else { return }
            if message.name == "noteEditing", let isEditing = message.body as? Bool {
                editor?.isEditing = isEditing
                return
            }
            guard message.name == "noteChanged", let json = message.body as? String,
                  let change = try? JSONDecoder().decode(Change.self, from: Data(json.utf8)),
                  change.generation == 1, change.documentRevision > lastRevision else { return }
            lastRevision = change.documentRevision
            library.saveNote(id: noteID, title: change.title, html: change.html)
        }

        private struct Change: Decodable {
            let generation: Int
            let documentRevision: Int
            let title: String
            let html: String
        }
    }

    private static let mobileEditorScript = """
        const surface = document.createElement("style");
        surface.textContent = `
          :root {
            --editor-accent: light-dark(\(PhonePalette.lightAccent), \(PhonePalette.darkAccent));
            color: light-dark(#241c23, #f1eaf0);
          }
          html, body { color: inherit; }
          .noteText {
            color: inherit;
            font: -apple-system-body;
            line-height: calc(22em / 17);
            min-height: calc(100% + var(--note-date-height, 0px));
            padding: 0 25px 34px;
          }
          .noteText p.note-date {
            text-align: center;
            font: -apple-system-footnote;
            line-height: calc(18em / 13);
            margin: 0;
            padding: 6px 0;
            color: light-dark(#6b5b67, #b8a8b5);
            pointer-events: none;
            visibility: hidden;
          }
          .show-note-date .noteText p.note-date {
            visibility: visible;
          }
          .noteText p.note-title, .noteText p[data-note-title] {
            font: -apple-system-title1;
            line-height: calc(34em / 28);
            font-weight: 700;
            margin-top: 10px;
          }
          .noteText p[data-note-title]:has(> br.ProseMirror-trailingBreak:only-child)::before {
            content: "Title";
            color: light-dark(#6b5b67, #b8a8b5);
            float: left;
            height: 0;
            pointer-events: none;
          }
          .noteText > .note-date + p.note-title:has(+ p:not(.note-title)) { margin-bottom: 9px; }
          .noteText > p:not(.note-title):not([data-note-title]):has(br.ProseMirror-trailingBreak:only-child),
          .noteText > p:not(.note-title):not([data-note-title]):empty { min-height: calc(22em / 17); }
          .noteText h1, .noteText h2 {
            font: -apple-system-headline;
            line-height: calc(22em / 17);
          }
          .noteText h3 {
            font: -apple-system-subheadline;
            font-weight: 600;
            line-height: calc(20em / 15);
          }
          .noteText pre, .noteText .nn-code-block {
            font-size: 1em;
            line-height: inherit;
          }
          .noteText p.note-title::selection, .noteText *::selection {
            background: color-mix(in srgb, var(--editor-accent) 30%, transparent);
          }
        `;
        document.head.append(surface);
        const root = document.documentElement;
        const dateHeight = () => parseFloat(root.style.getPropertyValue("--note-date-height")) || 0;
        const revealDateNearTop = () => {
          if (window.scrollY <= dateHeight() + 12) root.classList.add("show-note-date");
        };
        let touchStartY;
        document.addEventListener("touchstart", event => {
          touchStartY = event.touches[0]?.clientY;
        }, { passive: true });
        document.addEventListener("touchmove", event => {
          if (event.touches.length === 1 && event.touches[0].clientY - touchStartY >= 12) {
            revealDateNearTop();
          }
        }, { passive: true });
        document.addEventListener("wheel", event => {
          if (event.deltaY < 0) revealDateNearTop();
        }, { passive: true });
        window.addEventListener("scroll", () => {
          const height = dateHeight();
          if (height && !root.classList.contains("show-note-date") && window.scrollY < height) {
            window.scrollTo(0, height);
          }
        }, { passive: true });
        const editable = document.querySelector("#editor");
        editable.addEventListener("focusin", () => {
          window.webkit.messageHandlers.noteEditing.postMessage(true);
        });
        editable.addEventListener("focusout", () => {
          window.webkit.messageHandlers.noteEditing.postMessage(false);
        });
        """
}

/// The note screen supplies the editing toolbar above the system keyboard.
private final class NoteEditingWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}
