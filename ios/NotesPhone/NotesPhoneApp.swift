import SwiftUI

@main
struct NotesPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            PhoneLibraryView()
                .tint(PhonePalette.accent)
        }
    }
}

private enum PhoneRoute: Hashable {
    case folder(String?)
    case note(String, startsEditing: Bool = false)
}

private struct PhoneLibraryView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var library = PhoneLibrary()
    @State private var path: [PhoneRoute] = []
    @State private var showCreateError = false

    var body: some View {
        NavigationStack(path: $path) {
            folderList
                .navigationTitle("Folders")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: PhoneRoute.self) { route in
                    switch route {
                    case .folder(let folderID):
                        PhoneNoteList(library: library, folderID: folderID) { createNote(in: folderID) }
                    case .note(let noteID, let startsEditing):
                        PhoneNoteScreen(library: library, noteID: noteID, startsEditing: startsEditing)
                    }
                }
        }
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
        .alert("Couldn’t create a note", isPresented: $showCreateError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again from the note list.")
        }
        .task { library.open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { library.retrySaves() }
        }
    }

    private var folderList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PhoneHeading(title: "Folders", subtitle: "On this iPhone")
                if let error = library.loadError {
                    ContentUnavailableView {
                        Label("Sample library unavailable", systemImage: "folder.badge.questionmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again", action: library.open).buttonStyle(.bordered)
                    }
                } else if !library.folders.isEmpty {
                    NavigationLink(value: PhoneRoute.folder(nil)) {
                        PhoneFolderRow(name: "All Notes", count: library.notes.count, symbol: "square.stack")
                    }
                    .buttonStyle(.plain)
                    .background(PhonePalette.accentSurface, in: .rect(cornerRadius: 17))
                    .accessibilityIdentifier("folder-all")

                    VStack(spacing: 0) {
                        ForEach(Array(library.folders.filter { $0.parentID == nil }.enumerated()), id: \.element.id) { index, folder in
                            if index > 0 { PhoneRowDivider() }
                            PhoneFolderLink(folder: folder, library: library)
                        }
                    }
                    .background(PhonePalette.surface, in: .rect(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(PhonePalette.divider))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 16)
        }
        .background(PhonePalette.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !library.folders.isEmpty {
                HStack {
                    Spacer()
                    Button { createNote(in: nil) } label: {
                        Label("New Note", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .frame(minHeight: 48)
                            .foregroundStyle(PhonePalette.onAccent)
                            .background(PhonePalette.accent, in: .rect(cornerRadius: 15))
                    }
                    .accessibilityIdentifier("new-note")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(PhonePalette.canvas)
            }
        }
    }

    private func createNote(in folderID: String?) {
        do {
            let note = try library.createNote(in: folderID)
            if path.isEmpty { path.append(.folder(note.folderID)) }
            path.append(.note(note.id, startsEditing: true))
        } catch {
            showCreateError = true
        }
    }
}

private struct PhoneNoteList: View {
    let library: PhoneLibrary
    let folderID: String?
    let createNote: () -> Void
    @State private var search = ""

    var body: some View {
        let folderName = library.folderName(id: folderID)
        let notes = library.notes(in: folderID)
        let matchingNotes = notes.filter { $0.matchesSearch(search) }
        let childFolders = folderID.map { id in library.folders.filter { $0.parentID == id } } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PhoneHeading(title: folderName, subtitle: notes.count == 1 ? "1 note" : "\(notes.count) notes")
                if search.isEmpty, !childFolders.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(childFolders.enumerated()), id: \.element.id) { index, folder in
                            if index > 0 { PhoneRowDivider() }
                            PhoneFolderLink(folder: folder, library: library)
                        }
                    }
                    .background(PhonePalette.surface, in: .rect(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(PhonePalette.divider))
                }
                if matchingNotes.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("No Notes", systemImage: "note.text",
                                               description: Text("Tap New Note to start writing."))
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
                ForEach(NoteCalendar.group(matchingNotes)) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PhonePalette.secondaryInk)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(Array(group.notes.enumerated()), id: \.element.id) { index, note in
                                if index > 0 { PhoneRowDivider() }
                                NavigationLink(value: PhoneRoute.note(note.id)) {
                                    PhoneNoteRow(note: note)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("note-\(note.id)")
                            }
                        }
                        .background(PhonePalette.surface, in: .rect(cornerRadius: 17))
                        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(PhonePalette.divider))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PhonePalette.canvas.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(PhonePalette.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Search Notes", text: $search)
                        .foregroundStyle(PhonePalette.ink)
                        .submitLabel(.search)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Clear Search")
                    }
                }
                .foregroundStyle(PhonePalette.secondaryInk)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(PhonePalette.surface, in: .rect(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(PhonePalette.divider))

                Button(action: createNote) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 50, height: 48)
                        .foregroundStyle(PhonePalette.onAccent)
                        .background(PhonePalette.accent, in: .rect(cornerRadius: 15))
                }
                .accessibilityLabel("New Note")
                .accessibilityIdentifier("new-note")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(PhonePalette.canvas)
        }
    }
}

private struct PhoneHeading: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(.largeTitle, weight: .bold))
                .foregroundStyle(PhonePalette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(PhonePalette.secondaryInk)
        }
    }
}

private struct PhoneFolderLink: View {
    let folder: Folder
    let library: PhoneLibrary

    var body: some View {
        NavigationLink(value: PhoneRoute.folder(folder.id)) {
            PhoneFolderRow(name: folder.name, count: library.notes(in: folder.id).count, symbol: "folder")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folder-\(folder.id)")
    }
}

private struct PhoneFolderRow: View {
    let name: String
    let count: Int
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(PhonePalette.accent)
                .frame(width: 33, height: 33)
                .background(PhonePalette.accent.opacity(0.09), in: .rect(cornerRadius: 9))
                .accessibilityHidden(true)
            Text(name)
                .font(.body)
                .foregroundStyle(PhonePalette.ink)
            Spacer()
            Text(count, format: .number)
                .font(.subheadline.monospacedDigit())
                .accessibilityLabel(count == 1 ? "1 note" : "\(count) notes")
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(PhonePalette.secondaryInk)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

private struct PhoneNoteRow: View {
    let note: NoteSummary

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NoteCalendar.listTitle(note.title))
                    .font(.headline)
                    .foregroundStyle(PhonePalette.ink)
                    .lineLimit(2)
                Text(NoteCalendar.listPreview(note.opening))
                    .font(.subheadline)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let date = NoteCalendar.effectiveDate(note) {
                Text(date, format: Calendar.current.isDateInToday(date)
                     ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                    .font(.caption.monospacedDigit())
                    .fixedSize()
            }
        }
        .foregroundStyle(PhonePalette.secondaryInk)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

private struct PhoneRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(PhonePalette.divider)
            .frame(height: 1)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
    }
}
