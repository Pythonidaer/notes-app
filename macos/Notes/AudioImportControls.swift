import AppKit
import SwiftUI

extension Notification.Name {
    static let importAudio = Notification.Name("notes.importAudio")
    static let flushAudioImportEdits = Notification.Name("notes.flushAudioImportEdits")
}

@MainActor
enum AudioImportPanel {
    static func chooseFiles(in window: NSWindow) async -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Import Audio"
        panel.prompt = "Import"
        panel.message = "Choose M4A, WAV, or MP3 files."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        // Let content validation report mislabeled and unsupported files.
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }
}

@MainActor
struct AudioImportDropTarget {
    let noteID: String
    let canImport: Bool
    let setHighlighted: (Bool) -> Void
    let importFiles: ([URL], String) -> Void

    static func containsFiles(_ drag: NSDraggingInfo) -> Bool {
        // Inspect types during hover. Read the authorized URLs only when the user drops.
        drag.draggingPasteboard.types?.contains(.fileURL) == true
    }

    func accept(_ drag: NSDraggingInfo) -> Bool {
        guard let urls = drag.draggingPasteboard.readObjects(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
              ) as? [URL], !urls.isEmpty else { return false }
        importFiles(urls, noteID)
        return true
    }
}

/// Tracks the note under a file drag and rejects the drop if that canvas changes notes.
@MainActor
final class AudioImportDropSession {
    var target: AudioImportDropTarget?
    private var destinationID: String?

    func enter(_ drag: NSDraggingInfo) -> NSDragOperation {
        destinationID = target?.noteID
        return update(drag)
    }

    func update(_ drag: NSDraggingInfo) -> NSDragOperation {
        let operation = operation(for: drag)
        target?.setHighlighted(!operation.isEmpty)
        return operation
    }

    func leave() {
        target?.setHighlighted(false)
        destinationID = nil
    }

    func operation(for drag: NSDraggingInfo) -> NSDragOperation {
        guard let target, target.noteID == destinationID, target.canImport else { return [] }
        let allowed = drag.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        // Finder can advertise a generic operation. Import still only reads the source.
        return allowed.intersection(.generic)
    }

    func accept(_ drag: NSDraggingInfo) -> Bool {
        defer { leave() }
        guard !operation(for: drag).isEmpty, let target else { return false }
        return target.accept(drag)
    }
}

/// An AppKit drop destination for the reader used when WebKit is unavailable.
struct AudioImportReaderDropView<Content: View>: NSViewRepresentable {
    let target: AudioImportDropTarget
    let content: Content

    func makeNSView(context: Context) -> AudioImportReaderHost<Content> {
        let host = AudioImportReaderHost(rootView: content)
        host.registerForDraggedTypes([.fileURL])
        return host
    }

    func updateNSView(_ host: AudioImportReaderHost<Content>, context: Context) {
        host.rootView = content
        host.fileDrop.target = target
    }
}

final class AudioImportReaderHost<Content: View>: NSHostingView<Content> {
    let fileDrop = AudioImportDropSession()

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileDrop.enter(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileDrop.update(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        fileDrop.leave()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        fileDrop.accept(sender)
    }
}

struct AudioImportReport: Identifiable {
    let id = UUID()
    var result = AudioImport.Result()
    var error: String?
    var canceled = false
}

struct AudioImportResults: View {
    let report: AudioImportReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.canceled ? "Audio Import Canceled" : "Audio Import Results").font(.headline)
            let failures = report.result.failures.count
            Text("\(report.result.importedCount) imported · \(failures) \(failures == 1 ? "file failure" : "file failures")")
            if let error = report.error { Text(error) }
            if !report.result.failures.isEmpty {
                List(report.result.failures) { failure in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(failure.fileName).fontWeight(.medium)
                        Text(failure.reason).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .frame(minHeight: 160)
            }
            Button("Done") { dismiss() }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .frame(width: 480)
    }
}
