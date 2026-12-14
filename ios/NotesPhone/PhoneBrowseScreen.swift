import SwiftUI

enum PhoneBrowseLayout {
    static let inset: CGFloat = 16
    static let cornerRadius: CGFloat = 24
    static let folderLabelInset: CGFloat = 60
    static let folderHandleInset: CGFloat = 52
    static let noteRowInset: CGFloat = 28
}

struct PhoneBrowseScreen<Content: View>: View {
    let library: PhoneLibrary
    let title: String
    let createNote: () -> Void
    let openNote: (String) -> Void
    var searchEnabled = true
    var showsSearchControls = true
    @Binding var isSearching: Bool
    @ViewBuilder let content: () -> Content

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isSearching, !NoteSearch.terms(in: query).isEmpty {
                    PhoneSearchResults(library: library, query: query) { id in
                        searchFocused = false
                        openNote(id)
                    }
                } else if !isSearching {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(PhonePalette.ink)
                        .accessibilityAddTraits(.isHeader)
                    content()
                }
            }
            .padding(.horizontal, PhoneBrowseLayout.inset)
            .padding(.top, isSearching ? 8 : 22)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PhonePalette.canvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if library.isReady, showsSearchControls {
                searchControls
                    .disabled(!searchEnabled)
                    .opacity(searchEnabled ? 1 : 0.4)
            }
        }
        .onChange(of: searchFocused) { _, focused in
            if focused { isSearching = true }
        }
        .onChange(of: searchEnabled) { _, enabled in
            if !enabled { dismissSearch() }
        }
        .onDisappear { searchFocused = false }
    }

    private var searchControls: some View {
        HStack(spacing: isSearching ? 10 : 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(PhonePalette.ink)
                    .accessibilityHidden(true)
                TextField("Search", text: $query, prompt: Text("Search")
                    .foregroundStyle(PhonePalette.secondaryInk))
                    .font(.title3)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .onSubmit { searchFocused = false }
                    .foregroundStyle(PhonePalette.ink)
                    .accessibilityIdentifier("phone-search")
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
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
            .foregroundStyle(PhonePalette.secondaryInk)
            .padding(.leading, isSearching ? 14 : 16)
            .padding(.trailing, query.isEmpty ? 16 : 2)
            .frame(minHeight: 48)
            .phoneGlass(in: Capsule())

            if isSearching {
                PhoneGlassButton(symbol: "xmark", title: "Dismiss Search", size: 48, action: dismissSearch)
            } else {
                PhoneComposeButton(action: createNote)
            }
        }
        .padding(.horizontal, isSearching ? 8 : PhoneBrowseLayout.inset + 4)
        .padding(.vertical, isSearching ? 6 : 7)
    }

    private func dismissSearch() {
        searchFocused = false
        isSearching = false
        query = ""
    }
}

struct PhoneComposeButton: View {
    let action: () -> Void

    var body: some View {
        PhoneGlassButton(symbol: "square.and.pencil", title: "New Note", size: 52, action: action)
            .accessibilityIdentifier("new-note")
    }
}

struct PhoneGlassButton: View {
    let symbol: String
    let title: String
    var size: CGFloat = 44
    var fill: Color? = nil
    var symbolSize: CGFloat = 21
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(fill == nil ? PhonePalette.ink : Color.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .phoneGlass(in: Circle(), tint: fill, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct PhoneGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0, content: content)
            .background(PhonePalette.surface, in: .rect(cornerRadius: PhoneBrowseLayout.cornerRadius))
    }
}

struct PhoneSectionTitle: View {
    let title: String
    var count: Int? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(PhonePalette.ink)
            if let count {
                Spacer()
                Text("\(count) Found")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(PhonePalette.secondaryInk)
            }
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("browse-section-\(title)")
    }
}

struct PhoneRowDivider: View {
    var leading: CGFloat = 16
    var trailing: CGFloat = 16

    var body: some View {
        Divider()
            .overlay(PhonePalette.divider)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .accessibilityHidden(true)
    }
}

struct PhoneFolderLink: View {
    let folder: Folder
    let library: PhoneLibrary

    var body: some View {
        NavigationLink(value: PhoneRoute.folder(folder.id)) {
            PhoneFolderLabel(name: folder.name, count: library.notes(in: folder.id).count)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folder-\(folder.id)")
    }
}

struct PhoneFolderLabel: View {
    let name: String
    var count: Int? = nil
    var depth = 0
    var muted = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(muted ? PhonePalette.chevron : PhonePalette.accent)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(name)
                .font(.body)
                .foregroundStyle(muted ? PhonePalette.chevron : PhonePalette.ink)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let count {
                HStack(spacing: 9) {
                    Text(count, format: .number)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(PhonePalette.secondaryInk)
                        .accessibilityLabel(count == 1 ? "1 note" : "\(count) notes")
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PhonePalette.chevron)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.leading, 20 + CGFloat(min(depth, 6)) * 16)
        .padding(.trailing, count == nil ? 0 : 20)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

struct PhoneNoteRow: View {
    let note: NoteSummary
    var folderPath: String? = nil
    var query = ""
    var showsDate = false

    var body: some View {
        let title = NoteCalendar.listTitle(note.title)
        let excerpt = NoteSearch.excerpt(in: note.searchText, query: query)
        VStack(alignment: .leading, spacing: 4) {
            Text(highlight(title, matching: query))
                .font(.headline)
                .foregroundStyle(PhonePalette.ink)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if showsDate, let date = NoteCalendar.effectiveDate(note) {
                    Text(date, format: Calendar.current.isDateInToday(date)
                         ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                    .font(.caption)
                    .fixedSize()
                }
                Text(highlight(excerpt.isEmpty ? NoteCalendar.listPreview(note.opening) : excerpt, matching: query))
                    .font(.subheadline)
                    .lineLimit(1)
            }
            if let folderPath {
                Label(folderPath, systemImage: "folder")
                    .font(.caption)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(PhonePalette.secondaryInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, showsDate ? 16 : PhoneBrowseLayout.noteRowInset)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

private struct PhoneSearchResults: View {
    let library: PhoneLibrary
    let query: String
    let openNote: (String) -> Void

    var body: some View {
        let notes = NoteCalendar.arrange(library.notes.filter { $0.matchesSearch(query) },
                                        arrangement: .init(grouping: .groupsOff)).flatMap(\.notes)
        let attachments = library.searchAttachments(matching: query)
        let topNote = notes.first { !NoteSearch.highlightRanges(in: $0.title, query: query).isEmpty }
        let count = notes.count + attachments.count

        if count == 0 {
            ContentUnavailableView.search(text: query)
        } else {
            if let topNote {
                VStack(alignment: .leading, spacing: 8) {
                    PhoneSectionTitle(title: "Top Hits", count: 1)
                    PhoneGroup { noteLink(topNote, isTopHit: true) }
                }
            }
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    PhoneSectionTitle(title: "Notes", count: notes.count)
                    PhoneGroup {
                        ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                            if index > 0 { PhoneRowDivider() }
                            noteLink(note)
                        }
                    }
                }
            }
            if !attachments.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    PhoneSectionTitle(title: "Attachments", count: attachments.count)
                    PhoneGroup {
                        ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
                            if index > 0 { PhoneRowDivider(leading: 54) }
                            attachmentLink(attachment)
                        }
                    }
                }
            }
        }
    }

    private func noteLink(_ note: NoteSummary, isTopHit: Bool = false) -> some View {
        Button { openNote(note.id) } label: {
            PhoneNoteRow(note: note, folderPath: library.folderPath(id: note.folderID), query: query, showsDate: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(isTopHit ? "top-hit-\(note.id)" : "search-note-\(note.id)")
    }

    private func attachmentLink(_ attachment: PhoneSearchAttachment) -> some View {
        Button { openNote(attachment.noteID) } label: {
            HStack(spacing: 12) {
                Image(systemName: attachment.symbol)
                    .font(.title3)
                    .foregroundStyle(PhonePalette.accent)
                    .frame(width: 27)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(highlight(attachment.fileName, matching: query))
                        .font(.headline)
                        .foregroundStyle(PhonePalette.ink)
                        .lineLimit(1)
                    Text(attachment.metadata)
                        .font(.subheadline)
                        .foregroundStyle(PhonePalette.secondaryInk)
                        .lineLimit(1)
                    Text(library.folderPath(id: library.note(id: attachment.noteID)?.folderID))
                        .font(.caption)
                        .foregroundStyle(PhonePalette.secondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the note containing this attachment")
        .accessibilityIdentifier("search-attachment-\(attachment.id)")
    }
}

private func highlight(_ text: String, matching query: String) -> AttributedString {
    var attributed = AttributedString(text)
    for range in NoteSearch.highlightRanges(in: text, query: query) {
        if let start = AttributedString.Index(range.lowerBound, within: attributed),
           let end = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[start..<end].foregroundColor = PhonePalette.accent
        }
    }
    return attributed
}
