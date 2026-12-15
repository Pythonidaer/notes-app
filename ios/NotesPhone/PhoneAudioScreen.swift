import SwiftUI

struct PhoneAudioScreen: View {
    let library: PhoneLibrary
    let openReferencedNote: (String) -> Void
    let showOptions: (PhoneAudioOptionsPresentation?) -> Void

    @State private var query = ""
    @State private var arrangement = PhoneAudioArrangement()
    @State private var optionsButtonFrame = CGRect.zero
    @State private var selectedFiles: Set<String>?
    @State private var libraryRecording: PhoneNoteRecording?
    @State private var renameItem: AudioLibraryItem?
    @State private var deleteItem: AudioLibraryItem?
    @ObservedObject private var transcription = PhoneTranscription.shared

    private var visibleItems: [AudioLibraryItem] {
        AudioLibraryInventory.matching(library.audioItems, query: query, sort: AudioLibrarySort())
    }

    private var groups: [PhoneAudioGroup] {
        arrangement.groups(from: visibleItems, editedAt: library.audioEditedAt)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Audio")
                        .font(.largeTitle.bold())
                        .foregroundStyle(PhonePalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(visibleItems.count) recordings")
                        .font(.subheadline)
                        .foregroundStyle(PhonePalette.secondaryInk)
                        .accessibilityIdentifier("audio-count")
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        if !group.label.isEmpty {
                            PhoneSectionTitle(title: group.label)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { PhoneRowDivider(leading: 68, trailing: 0) }
                                if selectedFiles != nil {
                                    selectionRow(item)
                                } else {
                                    audioRow(item)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, PhoneBrowseLayout.inset)
            .padding(.top, 22)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PhonePalette.canvas.ignoresSafeArea())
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
            if let selectedFiles {
                selectionControls(selectedFiles)
            } else {
                HStack(spacing: 12) {
                    searchField
                    PhoneGlassButton(symbol: "waveform", title: "New Recording", size: 52, action: openLibraryRecorder)
                        .accessibilityIdentifier("record-library-audio")
                }
                .padding(.horizontal, PhoneBrowseLayout.inset + 4)
                .padding(.vertical, 7)
            }
        }
        .onAppear(perform: transcribeUnattached)
        .onChange(of: library.audioItems.map(\.id)) { _, _ in transcribeUnattached() }
        .onDisappear {
            showOptions(nil)
            library.pauseAudio()
        }
        .sheet(item: $libraryRecording) { recording in
            PhoneAudioRecorderScreen(recording: recording) {
                libraryRecording = nil
            }
        }
        .sheet(item: $renameItem) { item in
            PhoneFolderNameEditor(
                title: "Rename",
                message: "Choose a name for this recording.",
                saveLabel: "Save",
                name: item.displayName,
                fieldLabel: "Recording name"
            ) { name in
                try library.renameAudio(item, to: name)
            }
        }
        .confirmationDialog(
            "Delete recording",
            isPresented: Binding(get: { deleteItem != nil }, set: { if !$0 { deleteItem = nil } }),
            titleVisibility: .visible,
            presenting: deleteItem
        ) { item in
            Button("Delete", role: .destructive) {
                let recording = item
                deleteItem = nil
                DispatchQueue.main.async { library.deleteAudio(recording) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(PhoneLibrary.deleteAudioConfirmation(for: item))
        }
        .alert(
            "Couldn’t complete the change",
            isPresented: Binding(get: { library.audioAlert != nil }, set: { if !$0 { library.clearAudioAlert() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.audioAlert ?? "")
        }
    }

    private func transcribeUnattached() {
        for item in library.audioItems where item.referencedNotes.isEmpty {
            PhoneTranscription.shared.prepare(storagePath: item.storagePath, url: item.fileURL)
        }
    }

    private var optionsButton: some View {
        Group {
            if selectedFiles != nil {
                PhoneGlassButton(symbol: "checkmark", title: "Done Selecting", fill: PhonePalette.confirmation) {
                    selectedFiles = nil
                }
            } else {
                PhoneGlassButton(symbol: "ellipsis", title: "Audio Options", action: presentOptions)
                    .accessibilityIdentifier("audio-options")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        optionsButtonFrame = $0
                    }
            }
        }
    }

    private func selectionRow(_ item: AudioLibraryItem) -> some View {
        let isSelected = selectedFiles?.contains(item.id) == true
        return Button {
            if isSelected { selectedFiles?.remove(item.id) }
            else { selectedFiles?.insert(item.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? PhonePalette.accent : PhonePalette.chevron)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.body)
                        .foregroundStyle(PhonePalette.ink)
                        .lineLimit(1)
                    Text(detailText(for: item))
                        .font(.subheadline)
                        .foregroundStyle(PhonePalette.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("select-audio-\(item.displayName)")
    }

    private func selectionControls(_ selection: Set<String>) -> some View {
        HStack {
            Spacer()
            Text("\(selection.count) Selected")
                .font(.subheadline)
                .foregroundStyle(PhonePalette.secondaryInk)
            Spacer()
        }
        .padding(.horizontal, PhoneBrowseLayout.inset)
        .padding(.vertical, 7)
    }

    private func openLibraryRecorder() {
        library.pauseAudio()
        guard libraryRecording == nil || libraryRecording?.isFinished == true else { return }
        libraryRecording = PhoneNoteRecording(library: library)
    }

    private func presentOptions() {
        showOptions(PhoneAudioOptionsPresentation(
            anchor: optionsButtonFrame,
            arrangement: $arrangement,
            newRecording: openLibraryRecorder,
            selectFiles: { selectedFiles = [] },
            transcribeMissing: { transcription.transcribeMissing(library.audioItems) }
        ))
    }

    private func audioRow(_ item: AudioLibraryItem) -> some View {
        let playing = library.isPlayingAudio(item)
        return HStack(alignment: .center, spacing: 8) {
            Button {
                library.toggleAudio(item)
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(playing ? Color.white : PhonePalette.ink)
                    .frame(width: 32, height: 32)
                    .background {
                        if playing {
                            Circle().fill(PhonePalette.accent)
                        } else {
                            Circle().stroke(PhonePalette.secondaryInk, lineWidth: 1.5)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(playing ? "Pause" : "Play") \(item.displayName)")
            .accessibilityIdentifier("audio-play-\(item.displayName)")

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.body)
                    .foregroundStyle(PhonePalette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detailText(for: item))
                    .font(.subheadline)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .lineLimit(1)
                    .accessibilityIdentifier("audio-detail-\(item.displayName)")
            }
            Spacer(minLength: 4)
            Image(systemName: "checkmark.circle.fill")
                .font(.body)
                .foregroundStyle(PhonePalette.accent)
                .opacity(item.isInNote ? 1 : 0)
                .accessibilityLabel(item.isInNote ? "In a note" : "Not in a note")
                .accessibilityIdentifier("audio-in-note-\(item.displayName)")
            actionsMenu(item)
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            if playing {
                Rectangle()
                    .fill(PhonePalette.accent)
                    .frame(height: 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("audio-row-\(item.displayName)")
    }

    private func actionsMenu(_ item: AudioLibraryItem) -> some View {
        Menu {
            Menu {
                ForEach(Self.phoneConversionChoices(for: item.fileURL), id: \.action) { choice in
                    Button(choice.action.conversionTitle) {
                        chooseConversion(choice.action, for: item)
                    }
                    .disabled(!choice.isEnabled)
                }
            } label: {
                Label("Convert", systemImage: "arrow.triangle.2.circlepath")
            }
            Button {
                renameItem = item
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            PhoneAudioMoveMenu(library: library, excludingNoteIDs: Set(item.referencedNotes.map(\.id))) { destination in
                move(item, to: destination)
            }
            Button {
                if transcription.hasTranscript(for: item.storagePath) {
                    transcription.transcribeAgain(storagePath: item.storagePath, url: item.fileURL)
                } else {
                    transcription.prepare(storagePath: item.storagePath, url: item.fileURL, promoted: true)
                }
            } label: {
                Label(
                    transcription.hasTranscript(for: item.storagePath) ? "Transcribe Again…" : "Transcribe",
                    systemImage: transcription.hasTranscript(for: item.storagePath) ? "arrow.clockwise" : "quote.bubble"
                )
            }
            .disabled(transcription.isWorking(on: item.storagePath))
            Menu {
                if item.referencedNotes.isEmpty {
                    Button("Not in any note") {}
                        .disabled(true)
                } else {
                    ForEach(item.referencedNotes) { note in
                        Button(NoteCalendar.listTitle(note.title)) {
                            openReferencedNote(note.id)
                        }
                    }
                }
            } label: {
                Label("In Notes", systemImage: "note.text")
            }
            Divider()
            Button(role: .destructive) {
                deleteItem = item
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(PhonePalette.secondaryInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .tint(PhonePalette.ink)
        .accessibilityLabel("Actions for \(item.displayName)")
        .accessibilityIdentifier("audio-actions-\(item.displayName)")
    }

    private func move(_ item: AudioLibraryItem, to destination: PhoneAudioMoveDestination) {
        do {
            try library.moveAudio(item, to: destination)
        } catch {
            library.showAudioFailure(error)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(PhonePalette.ink)
                .accessibilityHidden(true)
            TextField("Search", text: $query, prompt: Text("Search").foregroundStyle(PhonePalette.secondaryInk))
                .font(.title3)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(PhonePalette.ink)
                .accessibilityIdentifier("audio-search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PhonePalette.ink)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, query.isEmpty ? 16 : 2)
        .frame(minHeight: 48)
        .frame(maxWidth: .infinity)
        .phoneGlass(in: Capsule())
    }

    private func detailText(for item: AudioLibraryItem) -> String {
        let length = item.duration.map(AudioTimeFormat.short) ?? "—"
        let format = item.fileType.isEmpty ? "—" : item.fileType
        return "\(length) · \(format) · \(PhoneAudioCreatedDate.text(for: item.createdAt))"
    }

    /// WAV and M4A only. The iPhone can play an MP3, and it cannot encode one.
    private static func phoneConversionChoices(for fileURL: URL) -> [AudioLibraryConversionChoice] {
        AudioLibraryMenuAction.conversionChoices(for: fileURL).filter { $0.action != .convertToMP3 }
    }

    private func chooseConversion(_ action: AudioLibraryMenuAction, for item: AudioLibraryItem) {
        guard let format = AudioLibraryFormat(menuAction: action), format != .mp3 else { return }
        library.convertAudio(item, to: format)
    }
}

struct PhoneAudioMoveFolder: Identifiable {
    var folderID: String?
    var name: String
    var depth: Int
    var id: String { folderID ?? "unfiled" }
}

/// The desktop Move to menu: each folder lists the other notes, and New Note lists the folders.
struct PhoneAudioMoveMenu: View {
    let library: PhoneLibrary
    var excludingNoteIDs: Set<String>
    var move: (PhoneAudioMoveDestination) -> Void

    var body: some View {
        let folders = audioMoveFolderEntries(library.folders).map {
            PhoneAudioMoveFolder(folderID: $0.id, name: $0.name, depth: $0.depth)
        }
        Menu {
            ForEach(folders) { folder in
                Menu {
                    noteButtons(in: folder)
                } label: {
                    Text(indented(folder.name, depth: folder.depth))
                }
                .accessibilityIdentifier("move-folder-\(folder.id)")
            }
            Divider()
            Menu("New Note") {
                ForEach(folders) { folder in
                    Button(indented(folder.name, depth: folder.depth)) {
                        move(.newNote(folderID: folder.folderID))
                    }
                    .accessibilityIdentifier("move-new-folder-\(folder.id)")
                }
            }
            .accessibilityIdentifier("move-new-note")
        } label: {
            Label("Move to", systemImage: "folder")
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("move-audio")
    }

    @ViewBuilder
    private func noteButtons(in folder: PhoneAudioMoveFolder) -> some View {
        let notes = audioMoveNoteEntries(library.notes, folderID: folder.folderID, excluding: excludingNoteIDs)
        if notes.isEmpty {
            Button("No other notes") {}
                .disabled(true)
                .accessibilityIdentifier("move-empty")
        }
        ForEach(notes, id: \.id) { note in
            Button(note.label) { move(.existing(note.id)) }
                .accessibilityIdentifier("move-note-\(note.id)")
        }
    }

    private func indented(_ name: String, depth: Int) -> String {
        String(repeating: "  ", count: depth) + name
    }
}

private extension AudioLibraryMenuAction {
    var conversionTitle: String {
        switch self {
        case .convertToMP3: "Convert to MP3"
        case .convertToWAV: "Convert to WAV"
        case .convertToM4A: "Convert to M4A"
        case .rename: "Rename"
        case .delete: "Delete"
        }
    }
}
