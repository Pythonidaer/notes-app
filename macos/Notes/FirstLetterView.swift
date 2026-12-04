#if NOTES_DEV || NOTES_DEV_TESTS
import AppKit
import SwiftUI

struct FirstLetterView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedDifficulty: FirstLetterDifficulty = .easy
    @ObservedObject var model: FirstLetterModel

    private static let textSize: CGFloat = 18
    private static let lineHeight: CGFloat = 26
    private static let bodyFont = NSFont.systemFont(ofSize: textSize)
    private static let boldBodyFont = NSFont.systemFont(ofSize: textSize, weight: .bold)

    var body: some View {
        Group {
            if let attempt = model.attempt {
                if attempt.isComplete {
                    results(attempt)
                } else {
                    gameplay(attempt)
                }
            } else {
                setup
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.loadSetup() }
    }

    private var setup: some View {
        ViewThatFits(in: .vertical) {
            setupContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { setupContent.frame(maxWidth: .infinity) }
        }
    }

    private var setupContent: some View {
        VStack(spacing: 22) {
            VStack(spacing: 10) {
                Text("Aa")
                    .font(.system(size: 27, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 15))
                    .accessibilityHidden(true)
                Text("First Letter")
                    .font(.system(size: 27, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("Type the first letter of each word to commit a passage to memory.")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 365)
            }

            VStack(spacing: 13) {
                setupSettings
                VStack(spacing: 8) {
                    Text(difficultyDescription).foregroundStyle(.secondary)
                    if let error = model.bestError { Text("Saved best unavailable. \(error)").foregroundStyle(.secondary) }
                    if model.isEmpty { Text("This note has no words to practice.").foregroundStyle(.secondary) }
                    if let error = model.captureError { Text(error).foregroundStyle(.secondary) }
                }
            }

            Button {
                let difficulty = selectedDifficulty
                Task { await model.start(difficulty: difficulty) }
            } label: {
                Label("Start", systemImage: "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minWidth: 94, minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .help("Start practice")
            .keyboardShortcut(.defaultAction)
            .disabled(model.isCapturing)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 468)
    }

    private var setupSettings: some View {
        VStack(spacing: 0) {
            setupRow("Note Title") {
                Text(model.title.isEmpty ? "—" : model.title)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            setupRow("Difficulty") {
                Picker("Difficulty", selection: $selectedDifficulty) {
                    ForEach(FirstLetterDifficulty.allCases) { difficulty in
                        Text(difficulty.rawValue).tag(difficulty)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .disabled(model.isCapturing)
            }
            Divider()
            setupRow("Best score") {
                if let best = model.best {
                    Label {
                        Text("\(best.score.percentage)%").monospacedDigit().foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "checkmark.circle").foregroundStyle(Color(nsColor: .systemGreen))
                    }
                } else {
                    Text("—")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("No completed score")
                }
            }
        }
        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func setupRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(title).fixedSize()
            content().frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 46)
    }

    private var difficultyDescription: String {
        switch selectedDifficulty {
        case .easy: "All words are visible."
        case .medium: "Every other word is hidden."
        case .hard: "All unanswered words are hidden."
        }
    }

    private func gameplay(_ attempt: FirstLetterAttempt) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Capsule().fill(.secondary.opacity(0.22))
                .overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        Capsule().fill(Color.accentColor)
                            .frame(width: geometry.size.width * attempt.progress)
                    }
                }
                .frame(height: 3)
                .accessibilityRepresentation {
                    ProgressView(value: attempt.progress)
                        .accessibilityLabel("Practice progress")
                        .accessibilityValue("\(attempt.answers.count) of \(attempt.source.initials.count) answered")
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(attempt.source.paragraphs.indices, id: \.self) { index in
                        let parts = attempt.source.paragraphs[index]
                        PracticeWordLayout {
                            ForEach(parts) { part in
                                word(part, in: attempt)
                                    .layoutValue(key: PracticeWhitespace.self,
                                                 value: part.text.allSatisfy(\.isWhitespace))
                            }
                        }
                        .frame(minHeight: Self.lineHeight, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .background(alignment: .topLeading) {
                FirstLetterKeyboard(submit: model.submit)
                    .frame(width: 1, height: 1)
            }
        }
    }

    private func word(_ part: FirstLetterSource.Part, in attempt: FirstLetterAttempt) -> some View {
        let active = part.answerIndex == attempt.answers.count
        let state = attempt.wordState(for: part)
        let width = Self.reservedWidth(for: part)
        return Group {
            if let segments = part.wordSegments {
                let prefix = String(segments.prefix)
                let answer = segments.word
                let suffix = String(segments.suffix)
                switch state {
                case .masked:
                    maskedWord(answer, prefix: prefix, suffix: suffix, isActive: active)
                case .visible:
                    if active {
                        Text(verbatim: prefix)
                            + Text(verbatim: String(answer.prefix(1))).bold().foregroundColor(.accentColor)
                            + Text(verbatim: String(answer.dropFirst())) + Text(verbatim: suffix)
                    } else {
                        Text(verbatim: part.text)
                    }
                case .answered(let correct):
                    (Text(verbatim: prefix) + Text(verbatim: String(answer)).bold() + Text(verbatim: suffix))
                        .foregroundStyle(correct ? (colorScheme == .dark ? Color.white : .primary)
                                                : Color(nsColor: Self.incorrectColor))
                }
            } else {
                Text(verbatim: part.text)
            }
        }
        .font(.system(size: Self.textSize))
        .fixedSize()
        .frame(width: ceil(width), height: Self.lineHeight, alignment: .leading)
        .background {
            if active {
                PracticeActiveWordReveal()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if active, state == .visible { Rectangle().fill(Color.accentColor).frame(height: 3) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .masked ? "Hidden word" : part.text)
        .accessibilityValue(accessibilityValue(for: state, isActive: active))
        .accessibilityHidden(part.text.allSatisfy(\.isWhitespace))
    }

    private func maskedWord(_ answer: Substring, prefix: String, suffix: String,
                            isActive: Bool) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: prefix)
            Rectangle()
                .fill(isActive ? Color.accentColor : .secondary)
                .frame(width: Self.width(of: String(answer), using: Self.boldBodyFont),
                       height: isActive ? 3 : 1.5)
                .frame(height: Self.lineHeight, alignment: .bottom)
            Text(verbatim: suffix)
        }
    }

    /// Measures each visible form so changing the active or answered state keeps the same slot width.
    private static func reservedWidth(for part: FirstLetterSource.Part) -> CGFloat {
        let regularWidth = width(of: part.text, using: bodyFont)
        guard let segments = part.wordSegments else { return regularWidth }

        let prefix = String(segments.prefix)
        let answer = segments.word
        let suffix = String(segments.suffix)
        let punctuationWidth = width(of: prefix, using: bodyFont) + width(of: suffix, using: bodyFont)
        let answeredWidth = width(of: String(answer), using: boldBodyFont)
        let activeWidth = width(of: String(answer.prefix(1)), using: boldBodyFont)
            + width(of: String(answer.dropFirst()), using: bodyFont)
        return max(regularWidth, punctuationWidth + max(answeredWidth, activeWidth))
    }

    private static func width(of text: String, using font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func accessibilityValue(for state: FirstLetterAttempt.WordState, isActive: Bool) -> String {
        if isActive { return "Active word" }
        if case .answered(let correct) = state { return correct ? "Correct" : "Incorrect" }
        return ""
    }

    private func results(_ attempt: FirstLetterAttempt) -> some View {
        let score = attempt.score
        return VStack(spacing: 14) {
            Text(score.recallLabel).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ZStack {
                Circle().strokeBorder(.secondary.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: score.fraction)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(score.percentage)%").font(.title.monospacedDigit())
            }
            .frame(width: 88, height: 88)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recall accuracy")
            .accessibilityValue("\(score.percentage) percent")

            if model.saveState == .writing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Saving your progress…")
                }
            }
            if case .failed(let message) = model.saveState {
                Text("Couldn’t save your progress. \(message)").foregroundStyle(.secondary)
                Button("Retry Save", action: model.saveResult)
            }
            HStack {
                Button(action: model.playAgain) { Label("Play Again", systemImage: "arrow.clockwise") }
                    .disabled(model.saveState != .idle)
                if attempt.nextDifficulty != nil {
                    Button(action: model.playHarderLevel) { Label("Harder Level", systemImage: "arrow.up") }
                        .disabled(model.saveState != .idle)
                }
            }
        }
    }

    private static let incorrectColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.36, blue: 0.39, alpha: 1)
            : NSColor(srgbRed: 0.72, green: 0.10, blue: 0.15, alpha: 1)
    }
}

/// Uses the native clip view to reveal the active slot without moving a line that's already visible.
private struct PracticeActiveWordReveal: NSViewRepresentable {
    func makeNSView(context: Context) -> ActiveWordView { ActiveWordView() }
    func updateNSView(_ view: ActiveWordView, context: Context) {}

    final class ActiveWordView: NSView {
        private var revealScheduled = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window {
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResized),
                                                   name: NSWindow.didResizeNotification, object: window)
            revealAfterLayout()
        }

        @objc private func windowResized() {
            revealAfterLayout()
        }

        private func revealAfterLayout() {
            guard !revealScheduled else { return }
            revealScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                revealScheduled = false
                guard window != nil, let scrollView = enclosingScrollView else { return }
                let clipView = scrollView.contentView
                let word = convert(bounds, to: clipView)
                let viewport = clipView.bounds
                guard !viewport.isEmpty, word.height > 0 else { return }
                let topDelta = word.minY - viewport.minY
                let bottomDelta = word.maxY - viewport.maxY
                let adjustment = topDelta < 0 ? topDelta : max(0, bottomDelta)
                guard adjustment != 0 else { return }
                let target = NSPoint(x: viewport.minX, y: viewport.minY + adjustment)
                clipView.scroll(to: target)
                scrollView.reflectScrolledClipView(clipView)
            }
        }
    }
}

private struct PracticeWhitespace: LayoutValueKey {
    static let defaultValue = false
}

/// Breaks at whitespace using the same reserved widths for every answer state.
private struct PracticeWordLayout: Layout {
    struct Placement {
        let point: CGPoint
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let items = placements(in: width, subviews: subviews)
        return CGSize(width: proposal.width ?? items.map { $0.point.x + $0.size.width }.max() ?? 0,
                      height: items.last.map { $0.point.y + $0.size.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, item) in zip(subviews, placements(in: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + item.point.x, y: bounds.minY + item.point.y),
                       proposal: ProposedViewSize(item.size))
        }
    }

    private func placements(in width: CGFloat, subviews: Subviews) -> [Placement] {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var result: [Placement] = []
        var index = 0
        while index < subviews.count {
            let start = index
            let isSpace = subviews[index][PracticeWhitespace.self]
            index += 1
            if !isSpace {
                while index < subviews.count, !subviews[index][PracticeWhitespace.self] { index += 1 }
            }
            let groupWidth = sizes[start..<index].reduce(CGFloat.zero) { $0 + $1.width }
            if !isSpace, x > 0, x + groupWidth > width {
                x = 0
                y += rowHeight
                rowHeight = 0
            }
            for size in sizes[start..<index] {
                result.append(Placement(point: CGPoint(x: x, y: y), size: size))
                x += size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        return result
    }
}

private struct FirstLetterKeyboard: NSViewRepresentable {
    let submit: (String) -> Void

    func makeNSView(context: Context) -> FirstLetterInputView { FirstLetterInputView() }
    func updateNSView(_ view: FirstLetterInputView, context: Context) { view.submit = submit }
}

/// Receives committed text through AppKit's input context, including IME input.
final class FirstLetterInputView: NSView, NSTextInputClient {
    var submit: (String) -> Void = { _ in }
    private var marked = ""
    private var markedSelection = NSRange(location: 0, length: 0)
    private static let absent = NSRange(location: NSNotFound, length: 0)

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Task { @MainActor [weak self] in
            guard let self, let window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.isARepeat { return }
        if !modifiers.isDisjoint(with: [.command, .control]) {
            super.keyDown(with: event)
            return
        }
        interpretKeyEvents([event])
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let committed = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        unmarkText()
        submit(committed)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedSelection = selectedRange
    }

    func unmarkText() {
        marked = ""
        markedSelection = Self.absent
    }

    func selectedRange() -> NSRange { hasMarkedText() ? markedSelection : Self.absent }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: marked.utf16.count) : Self.absent }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let substring = Range(range, in: marked) else { return nil }
        actualRange?.pointee = range
        return NSAttributedString(string: String(marked[substring]))
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = markedRange()
        return window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertTab(_:)): window?.selectNextKeyView(self)
        case #selector(insertBacktab(_:)): window?.selectPreviousKeyView(self)
        default: break
        }
    }

    @objc func paste(_ sender: Any?) {}
}
#endif
