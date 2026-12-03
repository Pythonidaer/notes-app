import SwiftUI

extension Notification.Name {
    static let showAudioTranscriptionResults = Notification.Name("notes.showAudioTranscriptionResults")
}

struct ContentView: View {
    @ObservedObject var store: LibraryStore
    @StateObject private var noteWindows = NoteWindowPresenter()
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var showsBatchResults = false

    var body: some View {
        Group {
            if let loadError = store.loadError {
                ContentUnavailableView(
                    "Notes",
                    systemImage: "square.and.pencil",
                    description: Text(loadError)
                )
            } else if store.snapshot == nil {
                ProgressView("Loading")
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    FolderSidebar(store: store, sidebarOpen: sidebarOpen)
                } content: {
                    NoteListColumn(store: store) { noteID in
                        noteWindows.openNoteInNewWindow(noteID)
                    }
                } detail: {
                    NoteDetailColumn(store: store)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showAudioTranscriptionResults)) { _ in
            showsBatchResults = true
        }
        .sheet(isPresented: $showsBatchResults) {
            BatchTranscriptionResults()
        }
        .preferredColorScheme(store.colorSchemeName == "dark" ? .dark : .light)
        .task {
            noteWindows.connect(store)
            store.load()
        }
        .alert(
            store.confirmation?.title ?? "",
            isPresented: confirmationPresented
        ) {
            confirmButton
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.confirmation?.message ?? "")
        }
    }

    @ViewBuilder
    private var confirmButton: some View {
        let title = store.confirmation?.confirmTitle ?? "Delete"
        if store.confirmation?.isDestructive == false {
            Button(title) {
                store.confirmation?.action()
            }
        } else {
            Button(title, role: .destructive) {
                store.confirmation?.action()
            }
        }
    }

    /// The folder sidebar is open. A collapsed sidebar is `.doubleColumn` or `.detailOnly`.
    private var sidebarOpen: Bool {
        columnVisibility == .all || columnVisibility == .automatic
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(
            get: { store.confirmation != nil },
            set: { isPresented in
                if !isPresented {
                    store.confirmation = nil
                }
            }
        )
    }
}

struct BatchTranscriptionProgress: View {
    @ObservedObject private var queue = AudioTranscriptionQueue.shared

    var body: some View {
        if queue.isBatchActive {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(status)
                    .monospacedDigit()
                Button("Stop", action: queue.stop)
                    .disabled(queue.state == .stopping)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
    }

    private var status: String {
        switch queue.state {
        case .discovering: "Finding audio…"
        case .running: "\(queue.progress.finished) of \(queue.progress.total) processed"
        case .stopping: "Stopping…"
        case .idle, .finished, .stopped: ""
        }
    }
}

private struct BatchTranscriptionResults: View {
    @ObservedObject private var queue = AudioTranscriptionQueue.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Audio Transcription Results")
                .font(.headline)
            if queue.state == .stopped {
                Text("Stopped")
            }
            let progress = queue.progress
            Text("\(progress.saved) saved · \(progress.cached) cached · \(progress.failures.count) failed")
                .monospacedDigit()
            if progress.finished < progress.total {
                Text("\(progress.total - progress.finished) unfinished")
            }
            if let error = queue.discoveryError {
                Text(error)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if !progress.failures.isEmpty {
                List(progress.failures) { failure in
                    VStack(alignment: .leading) {
                        Text(failure.name).fontWeight(.medium)
                        Text(failure.message).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
                .frame(height: 180)
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 420)
    }
}
