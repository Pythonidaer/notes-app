import SwiftUI
import WebKit

@MainActor
final class PhoneEditor: ObservableObject {
    @Published var isEditing = false
    @Published var loadState = LoadState.loading
    @Published private(set) var showsFormatPanel = false
    @Published private(set) var formatState = PhoneFormatState()
    /// Distance the note is pulled below its resting top, in points. Zero hides the date.
    @Published private(set) var pullDistance: CGFloat = 0
    /// The note’s modified date, shown only while `pullDistance` is positive.
    @Published private(set) var dateHeading = ""
    weak var webView: WKWebView?

    enum LoadState {
        case loading, ready, failed
    }

    func format(_ command: String) {
        guard loadState == .ready else { return }
        webView?.callAsyncJavaScript("window.notesEditor.format(command)", arguments: ["command": command],
                                     in: nil, in: .page, completionHandler: nil)
    }

    func showFormatPanel() {
        guard loadState == .ready, let webView else { return }
        showsFormatPanel = true
        webView.evaluateJavaScript("window.phoneFormatting.open()") { [weak self] result, _ in
            self?.updateFormatState(result)
        }
    }

    func applyPanelFormat(_ command: String) {
        guard showsFormatPanel else { return }
        webView?.callAsyncJavaScript("return window.phoneFormatting.apply(command)",
                                     arguments: ["command": command], in: nil, in: .page) { [weak self] result in
            self?.updateFormatState(try? result.get())
        }
    }

    func closeFormatPanel(resumeEditing: Bool = true) {
        guard showsFormatPanel else { return }
        showsFormatPanel = false
        if resumeEditing { isEditing = true }
        webView?.evaluateJavaScript(resumeEditing ? "window.phoneFormatting.close(true)"
                                                 : "window.phoneFormatting.close(false)")
    }

    private func updateFormatState(_ value: Any?) {
        guard showsFormatPanel, let json = value as? String,
              let state = try? JSONDecoder().decode(PhoneFormatState.self, from: Data(json.utf8)) else { return }
        formatState = state
    }

    func insertChecklistAtEnd() {
        guard loadState == .ready else { return }
        webView?.evaluateJavaScript("window.insertPhoneChecklistAtEnd()")
    }

    func findInNote() {
        guard loadState == .ready else { return }
        finishEditing()
        webView?.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func finishEditing() {
        closeFormatPanel(resumeEditing: false)
        webView?.endEditing(true)
        webView?.evaluateJavaScript("document.activeElement?.blur()")
        isEditing = false
    }

    /// Tracks a top overscroll. The HTML date is clipped above the document, so the note screen draws this distance natively.
    func updatePull(distance: CGFloat, heading: String) {
        let next: CGFloat = distance > 1 ? distance : 0
        guard abs(next - pullDistance) > 0.5 else { return }
        if next > 0 { dateHeading = heading }
        pullDistance = next
    }

    func reload() {
        closeFormatPanel(resumeEditing: false)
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
        // Keep pinch zoom available while the viewport suppresses automatic focus zoom.
        config.ignoresViewportScaleLimits = true
        let content = config.userContentController
        content.add(context.coordinator, name: "noteChanged")
        content.add(context.coordinator, name: "noteEditing")
        content.addUserScript(WKUserScript(source: Self.mobileEditorScript, injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true))

        let resources = Bundle.main.bundleURL.appending(path: "Editor", directoryHint: .isDirectory)
        config.setURLSchemeHandler(EditorFileServer(directory: resources, localOnly: true),
                                   forURLScheme: EditorFileServer.pageURL.scheme!)
        let webView = NoteEditingWebView(frame: .zero, configuration: config)
        // SwiftUI already places this view below the navigation bar. UIKit's
        // automatic insets must not add a second navigation-bar offset.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isFindInteractionEnabled = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        editor.webView = webView
        context.coordinator.observePull(on: webView.scrollView)
        webView.load(URLRequest(url: EditorFileServer.pageURL))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopObservingPull()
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
        private var pullObservation: NSKeyValueObservation?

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
                  // The date sits above the document; no synthetic scroll offset is needed.
                  window.scrollTo(0, 0);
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

        func observePull(on scrollView: UIScrollView) {
            pullObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                guard let self, Thread.isMainThread else { return }
                let pulled = max(0, -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top))
                MainActor.assumeIsolated {
                    let heading = NoteCalendar.parse(self.library.note(id: self.noteID)?.modifiedAtSource)?
                        .formatted(date: .abbreviated, time: .shortened) ?? ""
                    self.editor?.updatePull(distance: pulled, heading: heading)
                }
            }
        }

        func stopObservingPull() {
            pullObservation?.invalidate()
            pullObservation = nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            editor?.loadState = .failed
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            editor?.closeFormatPanel(resumeEditing: false)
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
        const viewport = document.querySelector('meta[name="viewport"]');
        if (viewport) viewport.content += ", user-scalable=no";
        const surface = document.createElement("style");
        surface.textContent = `
          :root {
            --editor-accent: light-dark(\(PhonePalette.lightAccent), \(PhonePalette.darkAccent));
            color: light-dark(#221f22, #f8f7f8);
          }
          html, body { color: inherit; }
          .noteText {
            color: inherit;
            font: -apple-system-callout;
            line-height: calc(21em / 16);
            min-height: 100%;
            padding: 0 24px 80px;
          }
          .noteText p.note-date {
            position: absolute;
            top: calc(-1 * var(--note-date-height, 30px));
            left: 24px;
            right: 24px;
            text-align: center;
            font: -apple-system-footnote;
            line-height: calc(18em / 13);
            margin: 0;
            padding: 6px 0;
            color: light-dark(#666167, #adabb1);
            pointer-events: none;
            visibility: hidden;
          }
          .show-note-date .noteText p.note-date {
            visibility: visible;
          }
          .noteText p.note-title, .noteText p[data-note-title] {
            font: -apple-system-title2;
            line-height: calc(28em / 22);
            font-weight: 700;
            margin-top: 10px;
          }
          .noteText p[data-note-title]:has(> br.ProseMirror-trailingBreak:only-child)::before {
            content: "Title";
            color: light-dark(#666167, #adabb1);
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
          .noteText ul[data-type="taskList"] > li { gap: 10px; }
          .noteText ul[data-type="taskList"] > li > label {
            flex: none;
            font: inherit;
          }
          .noteText ul[data-type="taskList"] > li > label > input[type="checkbox"] {
            font: inherit;
            width: calc(22em / 17);
            height: calc(22em / 17);
            border-width: 1.5px;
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
        const editable = document.querySelector("#editor");
        editable.addEventListener("focusin", () => {
          if (root.classList.contains("show-note-date")) {
            root.classList.remove("show-note-date");
          }
          window.webkit.messageHandlers.noteEditing.postMessage(true);
        });
        editable.addEventListener("focusout", () => {
          window.webkit.messageHandlers.noteEditing.postMessage(false);
        });
        const phoneFormatState = editor => {
          const listItem = editor.isActive("taskItem") ? "taskItem" : "listItem";
          return JSON.stringify({
            ...JSON.parse(window.notesEditor.formatState()),
            bullet: editor.isActive("bulletList"),
            dash: editor.isActive("dashList"),
            ordered: editor.isActive("orderedList"),
            quote: editor.isActive("blockquote"),
            canIndent: editor.can().sinkListItem(listItem),
            canOutdent: editor.can().liftListItem(listItem)
          });
        };
        window.phoneFormatting = {
          open() {
            const field = document.querySelector(".ProseMirror");
            const editor = field.editor;
            editor.setEditable(false, false);
            field.blur();
            return phoneFormatState(editor);
          },
          close(resumeEditing) {
            const field = document.querySelector(".ProseMirror");
            const editor = field.editor;
            editor.setEditable(true, false);
            if (resumeEditing) {
              field.focus({ preventScroll: true });
              editor.view.focus();
              editor.commands.scrollIntoView();
            }
          },
          apply(command) {
            const editor = document.querySelector(".ProseMirror").editor;
            const listItem = editor.isActive("taskItem") ? "taskItem" : "listItem";
            if (command === "bold") editor.commands.toggleBold();
            else if (command === "italic") editor.commands.toggleItalic();
            else if (command === "underline") editor.commands.toggleUnderline();
            else if (command === "strike") editor.commands.toggleStrike();
            else if (command === "indent") editor.commands.sinkListItem(listItem);
            else if (command === "outdent") editor.commands.liftListItem(listItem);
            else if (command.startsWith("toggle-highlight:")) {
              const color = command.slice("toggle-highlight:".length);
              if (editor.getAttributes("highlight").color) {
                editor.commands.unsetMark("highlight", { extendEmptyMarkRange: true });
              } else {
                editor.commands.setMark("highlight", { color });
              }
            } else if (command.startsWith("set-highlight:")) {
              editor.commands.setMark("highlight", { color: command.slice("set-highlight:".length) });
            } else {
              window.notesEditor.format(command);
            }
            return phoneFormatState(editor);
          }
        };
        window.insertPhoneChecklistAtEnd = () => {
          const editable = document.querySelector(".ProseMirror");
          const editor = editable?.editor;
          if (!editor?.isEditable) return false;

          const { doc } = editor.state;
          const end = doc.content.size;
          const lastBlock = doc.lastChild;
          const start = lastBlock?.type.name === "paragraph" && lastBlock.content.size === 0
            ? end - lastBlock.nodeSize
            : end;
          const checklist = {
            type: "taskList",
            content: [{ type: "taskItem", content: [{ type: "paragraph" }] }]
          };
          const inserted = editor.chain()
            .insertContentAt({ from: start, to: end }, checklist, { updateSelection: false })
            .setTextSelection(start + 3)
            .run();
          if (!inserted) return false;

          // Keep the insertion and focus in one native evaluation so the keyboard opens at the item.
          editable.focus({ preventScroll: true });
          return editor.commands.focus(start + 3);
        };
        """
}

/// The note screen supplies the editing toolbar above the system keyboard.
private final class NoteEditingWebView: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}
