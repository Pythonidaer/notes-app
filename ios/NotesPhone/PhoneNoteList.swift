import SwiftUI

struct PhoneNoteList: View {
    let library: PhoneLibrary
    let folderID: String?
    let createNote: () -> Void
    let openNote: (String) -> Void
    let onCommand: (PhoneFolderCommand) -> Void
    let showOptions: (PhoneFolderOptionsPresentation) -> Void

    @State private var arrangement = NoteListArrangement()
    @State private var optionsButtonFrame = CGRect.zero
    @State private var selectedNotes: Set<String>?
    @State private var isSearching = false

    var body: some View {
        let name = library.folderName(id: folderID)
        PhoneBrowseScreen(library: library, title: name, createNote: createNote, openNote: openNote,
                          searchEnabled: selectedNotes == nil, showsSearchControls: selectedNotes == nil,
                          isSearching: $isSearching) {
            folderContents
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarTrailing) { optionsButton }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarTrailing) { optionsButton }
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selectedNotes {
                selectionControls(selectedNotes)
            }
        }
        .onAppear { arrangement = library.arrangement(in: folderID) }
        .onChange(of: arrangement) { _, value in library.saveArrangement(value, in: folderID) }
    }

    private var optionsButton: some View {
        Group {
            if selectedNotes != nil {
                PhoneGlassButton(symbol: "checkmark", title: "Done Selecting", fill: PhonePalette.confirmation) {
                    selectedNotes = nil
                }
            } else {
                PhoneGlassButton(symbol: "ellipsis", title: "Folder Options", action: presentOptions)
                    .accessibilityIdentifier("folder-options")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        optionsButtonFrame = $0
                    }
            }
        }
    }

    @ViewBuilder
    private var folderContents: some View {
        let children = folderID.map { library.childFolders(in: $0) } ?? []
        let notes = library.notes(in: folderID)
        if !children.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PhoneSectionTitle(title: "Folders")
                PhoneGroup {
                    ForEach(Array(children.enumerated()), id: \.element.id) { index, folder in
                        if index > 0 { PhoneRowDivider(leading: PhoneBrowseLayout.folderLabelInset) }
                        PhoneFolderLink(folder: folder, library: library)
                            .disabled(selectedNotes != nil)
                    }
                }
            }
        }
        if notes.isEmpty, children.isEmpty {
            ContentUnavailableView("No Notes", systemImage: "note.text",
                                   description: Text("Tap New Note to start writing."))
        }
        ForEach(NoteCalendar.arrange(notes, arrangement: arrangement, recentSections: .yesterdayAndPreviousWeek)) { group in
            VStack(alignment: .leading, spacing: 8) {
                if !group.label.isEmpty { PhoneSectionTitle(title: group.label) }
                PhoneGroup {
                    ForEach(Array(group.notes.enumerated()), id: \.element.id) { index, note in
                        if index > 0 {
                            PhoneRowDivider(leading: PhoneBrowseLayout.noteRowInset, trailing: PhoneBrowseLayout.noteRowInset)
                        }
                        noteLink(note)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func noteLink(_ note: NoteSummary) -> some View {
        if let selectedNotes {
            let isSelected = selectedNotes.contains(note.id)
            Button {
                if isSelected { self.selectedNotes?.remove(note.id) }
                else { self.selectedNotes?.insert(note.id) }
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? PhonePalette.accent : PhonePalette.chevron)
                        .padding(.leading, 16)
                        .accessibilityHidden(true)
                    PhoneNoteRow(note: note)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("select-note-\(note.id)")
        } else {
            NavigationLink(value: PhoneRoute.note(note.id)) {
                PhoneNoteRow(note: note)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("note-\(note.id)")
        }
    }

    private func selectionControls(_ selection: Set<String>) -> some View {
        HStack {
            Button {
                onCommand(.moveNotes(selection))
                selectedNotes = nil
            } label: {
                Label("Move", systemImage: "folder")
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .phoneGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .disabled(selection.isEmpty)
            Spacer()
            Text("\(selection.count) Selected")
                .font(.subheadline)
                .foregroundStyle(PhonePalette.secondaryInk)
        }
        .padding(.horizontal, PhoneBrowseLayout.inset)
        .padding(.vertical, 7)
    }

    private func presentOptions() {
        showOptions(PhoneFolderOptionsPresentation(folder: library.folder(id: folderID), anchor: optionsButtonFrame,
                                                   arrangement: $arrangement, selectNotes: { selectedNotes = [] }))
    }
}
