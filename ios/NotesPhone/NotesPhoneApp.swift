import SwiftUI
import UIKit

@main
struct NotesPhoneApp: App {
    init() {
        let backIndicator = UIImage(systemName: "chevron.backward",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        let navigationBar = UINavigationBar.appearance()
        navigationBar.backIndicatorImage = backIndicator
        navigationBar.backIndicatorTransitionMaskImage = backIndicator
    }

    var body: some Scene {
        WindowGroup {
            PhoneLibraryView()
                .tint(PhonePalette.accent)
        }
    }
}

enum PhoneRoute: Hashable {
    case folder(String?)
    case note(String, startsEditing: Bool = false)
    case audio
    case reviewChanges
    case recentlyDeleted
}

enum PhoneFolderCommand: Identifiable {
    case add(parentID: String?)
    case rename(Folder)
    case delete(Folder)
    case moveFolder(Folder)
    case moveNotes(Set<String>)

    var id: String {
        switch self {
        case .add: "add"
        case .rename: "rename"
        case .delete: "delete"
        case .moveFolder: "move-folder"
        case .moveNotes: "move-notes"
        }
    }

    var title: String {
        switch self {
        case .add(let parentID): parentID == nil ? "New Folder" : "Add Folder"
        case .rename: "Rename Folder"
        case .delete: "Delete Folder"
        case .moveFolder: "Move This Folder"
        case .moveNotes: "Move Notes"
        }
    }
}

private struct PhoneLibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var library = PhoneLibrary()
    @State private var path: [PhoneRoute] = []
    @State private var folderOptions: PhoneFolderOptionsPresentation?
    @State private var audioOptions: PhoneAudioOptionsPresentation?
    @State private var nameCommand: PhoneFolderCommand?
    @State private var folderToDelete: Folder?
    @State private var moveCommand: PhoneFolderCommand?
    @State private var operationError: String?

    var body: some View {
        NavigationStack(path: $path) {
            PhoneFoldersScreen(library: library, createNote: { createNote(in: nil) },
                               openNote: openNote, onCommand: present, reportError: report)
                .navigationTitle("Folders")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: PhoneRoute.self) { route in
                    switch route {
                    case .folder(let folderID):
                        PhoneNoteList(library: library, folderID: folderID, createNote: { createNote(in: folderID) },
                                      openNote: openNote, onCommand: present, showOptions: showFolderOptions)
                    case .note(let noteID, let startsEditing):
                        PhoneNoteScreen(library: library, noteID: noteID, startsEditing: startsEditing, createNote: {
                            createNote(in: library.note(id: noteID)?.folderID)
                        }, openCreatedNote: openAudioNote, moveNote: { present(.moveNotes([noteID])) })
                        .id(noteID)
                    case .audio:
                        PhoneAudioScreen(library: library, openReferencedNote: openAudioNote,
                                         showOptions: showAudioOptions)
                    case .reviewChanges:
                        if let review = try? library.makeNearbyReview() {
                            PhoneReviewScreen(review: review)
                        } else {
                            ContentUnavailableView("Library Unavailable", systemImage: "exclamationmark.triangle")
                        }
                    case .recentlyDeleted:
                        PhoneRecentlyDeletedScreen(library: library, reportError: report)
                    }
                }
        }
        .accessibilityHidden(folderOptions != nil || audioOptions != nil)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = library.saveError {
                HStack {
                    Text(error).font(.footnote)
                    Spacer()
                    Button("Retry", action: library.retrySaves).font(.subheadline.bold())
                }
                .foregroundStyle(PhonePalette.ink)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(PhonePalette.accentSurface)
            }
        }
        .overlay {
            GeometryReader { geometry in
                if let folderOptions {
                    let frame = geometry.frame(in: .global)
                    let button = folderOptions.anchor
                    let top = max(0, button.minY - frame.minY)
                    let trailing = max(0, frame.maxX - button.maxX)
                    let center = UnitPoint(x: (button.midX - frame.minX) / max(frame.width, 1),
                                           y: (button.midY - frame.minY) / max(frame.height, 1))
                    PhoneFolderOptions(folder: folderOptions.folder, arrangement: folderOptions.arrangement,
                                       topInset: top, trailingInset: trailing,
                                       onCommand: { command in
                                           showFolderOptions(nil)
                                           present(command)
                                       },
                                       selectNotes: {
                                           showFolderOptions(nil)
                                           folderOptions.selectNotes()
                                       },
                                       dismiss: { showFolderOptions(nil) })
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.22, anchor: center).combined(with: .opacity))
                } else if let audioOptions {
                    let frame = geometry.frame(in: .global)
                    let button = audioOptions.anchor
                    let top = max(0, button.minY - frame.minY)
                    let trailing = max(0, frame.maxX - button.maxX)
                    let center = UnitPoint(x: (button.midX - frame.minX) / max(frame.width, 1),
                                           y: (button.midY - frame.minY) / max(frame.height, 1))
                    PhoneAudioOptions(arrangement: audioOptions.arrangement,
                                      topInset: top, trailingInset: trailing,
                                      newRecording: {
                                          showAudioOptions(nil)
                                          audioOptions.newRecording()
                                      },
                                      selectFiles: {
                                          showAudioOptions(nil)
                                          audioOptions.selectFiles()
                                      },
                                      transcribeMissing: {
                                          showAudioOptions(nil)
                                          audioOptions.transcribeMissing()
                                      },
                                      dismiss: { showAudioOptions(nil) })
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.22, anchor: center).combined(with: .opacity))
                }
            }
            .ignoresSafeArea(.container)
        }
        .sheet(item: $nameCommand) { command in
            switch command {
            case .add(let parentID):
                PhoneFolderNameEditor(title: command.title, saveLabel: "Add", name: "New Folder") { name in
                    try library.addFolder(named: name, in: parentID)
                }
            case .rename(let folder):
                PhoneFolderNameEditor(title: command.title, saveLabel: "Save", name: folder.name) { name in
                    try library.renameFolder(id: folder.id, to: name)
                }
            default:
                EmptyView()
            }
        }
        .confirmationDialog("Delete Folder", isPresented: Binding(get: { folderToDelete != nil }, set: {
            if !$0 { folderToDelete = nil }
        }), titleVisibility: .visible, presenting: folderToDelete) { folder in
            Button("Delete", role: .destructive) { perform { try library.deleteFolder(id: folder.id) } }
        } message: { folder in
            Text("Delete “\(folder.name)” and its subfolders? Notes inside will be kept in another folder.")
        }
        .sheet(item: $moveCommand) { command in
            PhoneMovePicker(library: library, command: command) { destinationID in
                perform {
                    switch command {
                    case .moveFolder(let folder):
                        try library.moveFolder(folder.id, into: destinationID)
                        if path.last == .folder(folder.id) {
                            path = library.folderIDs(through: folder.id).map { .folder($0) }
                        }
                    case .moveNotes(let ids):
                        if let destinationID { try library.moveNotes(ids, to: destinationID) }
                    default:
                        break
                    }
                }
            }
        }
        .alert("Couldn’t complete the change", isPresented: Binding(get: { operationError != nil }, set: {
            if !$0 { operationError = nil }
        })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(operationError ?? "")
        }
        .task { library.open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { library.retrySaves() }
        }
    }

    private func createNote(in folderID: String?) {
        perform {
            let note = try library.createNote(in: folderID)
            if path.isEmpty { path = library.folderIDs(through: note.folderID).map { .folder($0) } }
            path.append(.note(note.id, startsEditing: true))
        }
    }

    private func openNote(_ id: String) {
        path.append(.note(id))
    }

    private func openAudioNote(_ id: String) {
        guard let note = library.note(id: id) else {
            operationError = "That note is not in the library."
            return
        }
        path = library.folderIDs(through: note.folderID).map { .folder($0) }
        path.append(.note(note.id))
    }

    private func showAudioOptions(_ options: PhoneAudioOptionsPresentation?) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            audioOptions = options
        }
    }

    private func showFolderOptions(_ options: PhoneFolderOptionsPresentation?) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)) {
            folderOptions = options
        }
    }

    private func present(_ command: PhoneFolderCommand) {
        switch command {
        case .add, .rename:
            nameCommand = command
        case .delete(let folder):
            folderToDelete = folder
        case .moveFolder, .moveNotes:
            moveCommand = command
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        operationError = error.localizedDescription
    }
}

private struct PhoneRecentlyDeletedScreen: View {
    let library: PhoneLibrary
    let reportError: (Error) -> Void

    var body: some View {
        List {
            if library.deletedNotes.isEmpty && library.deletedRecordings.isEmpty && library.deletedFolders.isEmpty {
                ContentUnavailableView("Recently Deleted Is Empty", systemImage: "trash")
                    .listRowBackground(Color.clear)
            }
            if !library.deletedFolders.isEmpty {
                Section("Folders") {
                    ForEach(library.deletedFolders) { folder in
                        restoreRow(folder.name, symbol: "folder") { try library.restoreFolder(id: folder.id) }
                    }
                }
            }
            if !library.deletedNotes.isEmpty {
                Section("Notes") {
                    ForEach(library.deletedNotes, id: \.id) { note in
                        restoreRow(note.title.isEmpty ? "Untitled Note" : note.title, symbol: "note.text") {
                            try library.restoreNote(id: note.id)
                        }
                    }
                }
            }
            if !library.deletedRecordings.isEmpty {
                Section("Audio") {
                    ForEach(library.deletedRecordings) { recording in
                        restoreRow(recording.name, symbol: "waveform") {
                            try library.restoreRecording(at: recording.id)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(PhonePalette.canvas.ignoresSafeArea())
        .navigationTitle("Recently Deleted")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func restoreRow(_ title: String, symbol: String, restore: @escaping () throws -> Void) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Button("Restore") {
                do { try restore() } catch { reportError(error) }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Restore \(title)")
        }
        .listRowBackground(PhonePalette.surface)
    }
}

struct PhoneFolderNameEditor: View {
    let title: String
    var message: String? = nil
    let saveLabel: String
    let saveName: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var nameFieldHeight: CGFloat = 54
    @State private var name: String
    @State private var errorMessage: String?

    init(title: String, message: String? = nil, saveLabel: String, name: String,
         fieldLabel: String = "Folder name", saveName: @escaping (String) throws -> Void) {
        self.title = title
        self.message = message
        self.saveLabel = saveLabel
        self.fieldLabel = fieldLabel
        self.saveName = saveName
        _name = State(initialValue: name)
    }

    private let fieldLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                PhoneGlassButton(symbol: "xmark", title: "Cancel") { dismiss() }
                Spacer(minLength: 8)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                PhoneGlassButton(symbol: "checkmark", title: saveLabel, fill: PhonePalette.confirmation, action: save)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let message {
                Text(message)
                    .font(.body)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FolderNameField(name: $name, fieldLabel: fieldLabel, submit: save)
                .frame(height: nameFieldHeight)
                .padding(.leading, 17)
                .padding(.trailing, 7)
                .background(PhonePalette.field, in: Capsule())
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(PhonePalette.ink)
        .padding(PhoneBrowseLayout.inset)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .presentationBackground(PhonePalette.surface)
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try saveName(name)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct FolderNameField: UIViewRepresentable {
    @Binding var name: String
    var fieldLabel: String
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = InitiallySelectedTextField()
        field.text = name
        field.placeholder = "Name"
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = UIColor(PhonePalette.ink)
        field.tintColor = UIColor(PhonePalette.accent)
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.accessibilityIdentifier = "folder-name"
        field.accessibilityLabel = fieldLabel
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.nameChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.editor = self
        if field.text != name { field.text = name }
        field.accessibilityLabel = fieldLabel
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var editor: FolderNameField

        init(_ editor: FolderNameField) { self.editor = editor }

        @objc func nameChanged(_ field: UITextField) { editor.name = field.text ?? "" }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            editor.submit()
            return false
        }
    }

    private final class InitiallySelectedTextField: UITextField {
        private var hasReceivedInitialFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !hasReceivedInitialFocus else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, !self.hasReceivedInitialFocus,
                      self.becomeFirstResponder() else { return }
                self.hasReceivedInitialFocus = true
                self.selectedTextRange = self.textRange(from: self.beginningOfDocument, to: self.endOfDocument)
            }
        }
    }
}

private struct PhoneMovePicker: View {
    @Environment(\.dismiss) private var dismiss
    let library: PhoneLibrary
    let command: PhoneFolderCommand
    let move: (String?) -> Void

    var body: some View {
        NavigationStack {
            List {
                if case .moveFolder(let folder) = command {
                    destination("Folders", symbol: "folder", id: nil)
                        .disabled(folder.parentID == nil)
                }
                ForEach(library.folderRows()) { row in
                    destination(row.folder.name, symbol: "folder", id: row.id)
                        .padding(.leading, CGFloat(min(row.depth, 6)) * 18)
                        .disabled(!canChoose(row.folder))
                }
            }
            .navigationTitle(command.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func destination(_ name: String, symbol: String, id: String?) -> some View {
        Button {
            dismiss()
            move(id)
        } label: {
            Label(name, systemImage: symbol)
                .foregroundStyle(PhonePalette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    private func canChoose(_ destination: Folder) -> Bool {
        if case .moveFolder(let folder) = command {
            return destination.id != folder.parentID && library.canMoveFolder(folder.id, into: destination.id)
        }
        if case .moveNotes(let ids) = command {
            return ids.contains { library.note(id: $0)?.folderID != destination.id }
        }
        return false
    }
}
