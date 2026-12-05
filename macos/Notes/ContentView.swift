import SwiftUI

extension Notification.Name {
    static let showAudioTranscriptionResults = Notification.Name("notes.showAudioTranscriptionResults")
}

struct ContentView: View {
    @ObservedObject var store: LibraryStore
    @StateObject private var noteWindows = NoteWindowPresenter()
    @State private var splitVisibility = NavigationSplitViewVisibility.automatic
    @State private var prefersFolderSidebar = true
    @State private var sidebarCollapsedForWidth = false
    @State private var newFolderShown = false
    @State private var showsBatchResults = false
    @State private var windowWidth: CGFloat = 0
    @State private var noteListWidth: CGFloat = 320
    @Environment(\.appearsActive) private var appearsActive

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
                NavigationSplitView(columnVisibility: .constant(splitVisibility)) {
                    FolderSidebar(store: store, newFolderShown: $newFolderShown)
                        .toolbar(removing: .sidebarToggle)
                        .toolbar {
                            if sidebarOpen {
                                // The sidebar's toolbar segment ends at its tracking separator.
                                ToolbarItem(id: "folder-header-space", placement: .primaryAction) {
                                    Spacer(minLength: 0)
                                }
                                ToolbarItem(id: "new-folder", placement: .primaryAction) {
                                    newFolderButton
                                }
                                ToolbarItem(id: "folder-header-toggle", placement: .primaryAction) {
                                    sidebarToggle
                                }
                            }
                        }
                } content: {
                    NoteListColumn(store: store, compactHeader: compactHeader) { noteID in
                        noteWindows.openNoteInNewWindow(noteID)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        if width > 0 {
                            noteListWidth = width
                            updateSidebarAvailability()
                        }
                    }
                } detail: {
                    NoteDetailColumn(
                        store: store,
                        windowWidth: windowWidth,
                        folderSidebarRequested: sidebarOpen,
                        compactHeader: compactHeader
                    )
                }
                .toolbar {
                    if !sidebarOpen {
                        ToolbarItem(id: "folder-sidebar-toggle", placement: .navigation) {
                            sidebarToggle
                        }
                    }
                    if compactHeader {
                        ToolbarItem(id: "compact-note-list-title", placement: .navigation) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(NoteListHeader.title(for: store))
                                    .font(.system(size: 13, weight: .bold))
                                Text(NoteListHeader.subtitle(for: store, count: store.notesMatchingSearch().count))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .frame(width: 51, alignment: .leading)
                            .opacity(appearsActive ? 1 : 0.48)
                            .accessibilityElement(children: .combine)
                        }
                        .compactTitleBackground()
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            windowWidth = $0
            updateSidebarAvailability()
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

    private var sidebarOpen: Bool {
        prefersFolderSidebar && !sidebarCollapsedForWidth
    }

    private var compactHeader: Bool {
        windowWidth > 0 && windowWidth < 580
    }

    private var newFolderButton: some View {
        Button {
            newFolderShown = true
        } label: {
            Image(systemName: "folder.badge.plus")
        }
        .help("New Folder")
        .accessibilityLabel("New Folder")
    }

    private var sidebarToggle: some View {
        Button(action: toggleFolderSidebar) {
            Image(systemName: "sidebar.left")
        }
        .help(sidebarToggleTitle)
        .accessibilityLabel(sidebarToggleTitle)
    }

    private var sidebarToggleTitle: String {
        if sidebarCollapsedForWidth {
            return prefersFolderSidebar ? "Keep Sidebar Hidden" : "Show Sidebar When Space Allows"
        }
        return sidebarOpen ? "Hide Sidebar" : "Show Sidebar"
    }

    private func toggleFolderSidebar() {
        prefersFolderSidebar.toggle()
        splitVisibility = sidebarOpen ? .all : .doubleColumn
    }

    private func updateSidebarAvailability() {
        guard windowWidth > 0 else { return }
        // Fit the folder sidebar's 180-point minimum alongside the current note list
        // and enough detail width for the editor. Leave margin before reopening it.
        let minimumOpenWidth = 180 + noteListWidth + 280
        if windowWidth < minimumOpenWidth && !sidebarCollapsedForWidth {
            sidebarCollapsedForWidth = true
            splitVisibility = .doubleColumn
        } else if windowWidth >= minimumOpenWidth + 60 && sidebarCollapsedForWidth {
            sidebarCollapsedForWidth = false
            splitVisibility = prefersFolderSidebar ? .all : .doubleColumn
        }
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

private extension ToolbarContent {
    @ToolbarContentBuilder
    func compactTitleBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
