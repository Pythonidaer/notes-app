import SwiftUI
import UIKit

struct PhoneFirstLetterScreen: View {
    @StateObject private var model: FirstLetterModel
    @State private var difficulty = FirstLetterDifficulty.easy
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 20

    private let document: FirstLetterDocument

    init(note: NoteDetail?, noteID: String, document: FirstLetterDocument) {
        self.document = document
        let note = note ?? NoteDetail(
            id: noteID, title: document.title, bodyHTML: document.html,
            createdAtSource: "", modifiedAtSource: "", folderID: nil)
        let results = FirstLetterResults(
            practiceDirectory: { PhoneLibrary.practiceResultsDirectory },
            root: .phoneContainer)
        _model = StateObject(wrappedValue: FirstLetterModel(note: note, results: results) { document })
    }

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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PhonePalette.editorCanvas.ignoresSafeArea())
        .navigationTitle(NoteCalendar.listTitle(model.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { await model.loadSetup() }
    }

    private var setup: some View {
        GeometryReader { geometry in
            ScrollView {
                setupCard
                    .padding(.horizontal, 22)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .accessibilityIdentifier("first-letter-setup")
    }

    private var setupCard: some View {
        VStack(spacing: 18) {
            Text("Aa")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(PhonePalette.confirmation, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            Text("First Letter")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(PhonePalette.ink)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 8) {
                ForEach(FirstLetterDifficulty.allCases) { option in
                    difficultyButton(option)
                }
            }

            difficultyExplanation
                .font(.system(size: 16))
                .foregroundStyle(PhonePalette.ink)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(14)
                .background(PhonePalette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityIdentifier("first-letter-explanation")

            bestScore
            if let error = model.bestError {
                Text("Saved best unavailable. \(error)")
                    .font(.footnote)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.isEmpty {
                Text("This note has no words to practice.")
                    .font(.footnote)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.captureError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(PhonePalette.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                model.start(using: document, difficulty: difficulty)
            } label: {
                ZStack {
                    Text("Start").opacity(model.isCapturing ? 0 : 1)
                    if model.isCapturing { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity)
            }
            .modifier(PhonePracticeButtonChrome(prominent: true))
            .disabled(model.isCapturing)
            .accessibilityIdentifier("first-letter-start")
            .accessibilityLabel("Start")
        }
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(PhonePalette.divider, lineWidth: 1)
        }
    }

    private func difficultyButton(_ option: FirstLetterDifficulty) -> some View {
        let selected = option == difficulty
        return Button {
            difficulty = option
        } label: {
            HStack(spacing: 6) {
                Text(option.rawValue)
                if selected { Image(systemName: "checkmark") }
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(selected ? Color.accentColor : PhonePalette.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : PhonePalette.divider, lineWidth: selected ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(model.isCapturing)
        .accessibilityIdentifier("first-letter-\(option.rawValue.lowercased())")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityRemoveTraits(selected ? [] : .isSelected)
    }

    private var difficultyExplanation: Text {
        switch difficulty {
        case .easy:
            Text("Type the first letter of each word in order with ") + Text("full hints").bold() + Text(".")
        case .medium:
            Text("Type the first letter of each word in order. ") + Text("Every other word").bold() + Text(" is hidden.")
        case .hard:
            Text("Type the first letter of each word in order. ") + Text("All unanswered words").bold() + Text(" are hidden.")
        }
    }

    private var bestScore: some View {
        HStack(spacing: 8) {
            Text("Best score")
            Spacer(minLength: 8)
            if let best = model.best {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(Color(uiColor: .systemGreen))
                Text("\(best.score.percentage)%")
                    .monospacedDigit()
            } else {
                Text("—")
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(PhonePalette.secondaryInk)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("first-letter-best")
        .accessibilityLabel(model.best.map { "Best score, \($0.score.percentage) percent" } ?? "No completed score")
    }

    private func gameplay(_ attempt: FirstLetterAttempt) -> some View {
        VStack(spacing: 0) {
            progress(attempt)
                .padding(.horizontal, 20)
                .padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(attempt.source.paragraphs.indices, id: \.self) { index in
                        let parts = attempt.source.paragraphs[index]
                        PhonePracticeWordLayout {
                            ForEach(parts) { part in
                                word(part, in: attempt)
                                    .layoutValue(key: PhonePracticeWhitespace.self, value: part.text.allSatisfy(\.isWhitespace))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.never)
        }
        .overlay(alignment: .bottomTrailing) {
            PhoneFirstLetterInput(isActive: true, clearText: attempt.answers.isEmpty, submit: model.submit)
                .frame(width: 44, height: 44)
                .accessibilityElement(children: .contain)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("first-letter-attempt")
    }

    private func progress(_ attempt: FirstLetterAttempt) -> some View {
        Capsule()
            .fill(PhonePalette.secondaryInk.opacity(0.35))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width * attempt.progress)
                }
            }
            .frame(height: 3)
            .accessibilityIdentifier("first-letter-progress")
            .accessibilityRepresentation {
                ProgressView(value: attempt.progress)
                    .accessibilityLabel("Practice progress")
                    .accessibilityValue("\(attempt.answers.count) of \(attempt.source.initials.count) answered")
            }
    }

    private var lineHeight: CGFloat { textSize * 26 / 18 }

    private func word(_ part: FirstLetterSource.Part, in attempt: FirstLetterAttempt) -> some View {
        let active = part.answerIndex == attempt.answers.count
        let state = attempt.wordState(for: part)
        let width = reservedWidth(for: part)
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
                            + Text(verbatim: String(answer.prefix(1))).bold().foregroundStyle(Color.accentColor)
                            + Text(verbatim: String(answer.dropFirst())) + Text(verbatim: suffix)
                    } else {
                        Text(verbatim: part.text)
                    }
                case .answered(let correct):
                    (Text(verbatim: prefix) + Text(verbatim: String(answer)).bold() + Text(verbatim: suffix))
                        .foregroundStyle(correct ? PhonePalette.ink : incorrectColor)
                }
            } else {
                Text(verbatim: part.text)
            }
        }
        .font(.system(size: textSize))
        .fixedSize()
        .frame(width: ceil(width), height: lineHeight, alignment: .leading)
        .background {
            if active {
                PhonePracticeActiveWordReveal()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if active, state == .visible {
                Rectangle().fill(Color.accentColor).frame(height: 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .masked ? "Hidden word" : part.text)
        .accessibilityValue(accessibilityValue(for: state, isActive: active))
        .accessibilityHidden(part.text.allSatisfy(\.isWhitespace))
    }

    private func maskedWord(_ answer: Substring, prefix: String, suffix: String, isActive: Bool) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: prefix)
            Rectangle()
                .fill(isActive ? Color.accentColor : Color.secondary)
                .frame(width: textWidth(String(answer), bold: true), height: isActive ? 3 : 1.5)
                .frame(height: lineHeight, alignment: .bottom)
            Text(verbatim: suffix)
        }
    }

    private var incorrectColor: Color {
        colorScheme == .dark
            ? Color(red: 1, green: 0.36, blue: 0.39)
            : Color(red: 0.72, green: 0.10, blue: 0.15)
    }

    private func reservedWidth(for part: FirstLetterSource.Part) -> CGFloat {
        let regularWidth = textWidth(part.text, bold: false)
        guard let segments = part.wordSegments else { return regularWidth }
        let prefix = String(segments.prefix)
        let answer = segments.word
        let suffix = String(segments.suffix)
        let punctuationWidth = textWidth(prefix, bold: false) + textWidth(suffix, bold: false)
        let answeredWidth = textWidth(String(answer), bold: true)
        let activeWidth = textWidth(String(answer.prefix(1)), bold: true)
            + textWidth(String(answer.dropFirst()), bold: false)
        return max(regularWidth, punctuationWidth + max(answeredWidth, activeWidth))
    }

    private func textWidth(_ text: String, bold: Bool) -> CGFloat {
        let font = bold ? UIFont.systemFont(ofSize: textSize, weight: .bold) : UIFont.systemFont(ofSize: textSize)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func accessibilityValue(for state: FirstLetterAttempt.WordState, isActive: Bool) -> String {
        if isActive { return "Active word" }
        if case .answered(let correct) = state { return correct ? "Correct" : "Incorrect" }
        return ""
    }

    private func results(_ attempt: FirstLetterAttempt) -> some View {
        let score = attempt.score
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    Text(score.recallLabel)
                        .font(.title2.bold())
                        .foregroundStyle(PhonePalette.ink)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("first-letter-recall")
                    ZStack {
                        Circle().strokeBorder(PhonePalette.secondaryInk.opacity(0.35), lineWidth: 6)
                        Circle()
                            .trim(from: 0, to: score.fraction)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(score.percentage)%")
                            .font(.title.monospacedDigit())
                            .foregroundStyle(PhonePalette.ink)
                    }
                    .frame(width: 120, height: 120)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Recall accuracy")
                    .accessibilityValue("\(score.percentage) percent")

                    if model.saveState == .writing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Saving your progress…")
                        }
                        .foregroundStyle(PhonePalette.secondaryInk)
                    }
                    if case .failed(let message) = model.saveState {
                        Text("Couldn’t save your progress. \(message)")
                            .font(.footnote)
                            .foregroundStyle(PhonePalette.secondaryInk)
                            .multilineTextAlignment(.center)
                        Button("Retry Save", action: model.saveResult)
                            .modifier(PhonePracticeButtonChrome(prominent: false))
                    }

                    VStack(spacing: 12) {
                        Button(action: model.playAgain) {
                            Label("Play Again", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .modifier(PhonePracticeButtonChrome(prominent: true))
                        .accessibilityIdentifier("first-letter-play-again")
                        .disabled(model.saveState != .idle)
                        if attempt.nextDifficulty != nil {
                            Button(action: model.playHarderLevel) {
                                Label("Harder Level", systemImage: "arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .modifier(PhonePracticeButtonChrome(prominent: false))
                            .accessibilityIdentifier("first-letter-harder")
                            .disabled(model.saveState != .idle)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .center)
            }
        }
        .accessibilityIdentifier("first-letter-results")
    }
}

/// A system capsule. The confirmation pink is dark enough for a white label.
/// The gray style is the neutral secondary button.
private struct PhonePracticeButtonChrome: ViewModifier {
    var prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if prominent {
            content
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(PhonePalette.confirmation)
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(.gray)
        }
    }
}

/// Moves the active word only when it would leave the scroll view's visible area.
private struct PhonePracticeActiveWordReveal: UIViewRepresentable {
    func makeUIView(context: Context) -> ActiveWordView {
        let view = ActiveWordView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: ActiveWordView, context: Context) {
        view.scheduleReveal()
    }

    final class ActiveWordView: UIView {
        private var revealScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleReveal()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            scheduleReveal()
        }

        func scheduleReveal() {
            guard !revealScheduled else { return }
            revealScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                revealScheduled = false
                guard window != nil else { return }
                reveal()
            }
        }

        private func reveal() {
            guard let scrollView = enclosingScrollView, scrollView.contentSize.height > 0 else { return }
            let word = convert(bounds, to: scrollView)
            let visible = scrollView.bounds
            guard !visible.isEmpty, word.height > 0 else { return }
            let topDelta = word.minY - visible.minY
            let bottomDelta = word.maxY - visible.maxY
            let adjustment = topDelta < 0 ? topDelta : max(0, bottomDelta)
            guard abs(adjustment) >= 1 else { return }
            var offset = scrollView.contentOffset
            offset.y += adjustment
            let inset = scrollView.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
            offset.y = min(max(offset.y, minY), maxY)
            guard offset != scrollView.contentOffset else { return }
            scrollView.setContentOffset(offset, animated: false)
        }

        private var enclosingScrollView: UIScrollView? {
            var current = superview
            while let view = current {
                if let scrollView = view as? UIScrollView { return scrollView }
                current = view.superview
            }
            return nil
        }
    }
}

private struct PhonePracticeWhitespace: LayoutValueKey {
    static let defaultValue = false
}

/// Breaks at whitespace and keeps each word's reserved width while answers change.
private struct PhonePracticeWordLayout: Layout {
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
            let isSpace = subviews[index][PhonePracticeWhitespace.self]
            index += 1
            if !isSpace {
                while index < subviews.count, !subviews[index][PhonePracticeWhitespace.self] { index += 1 }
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

private struct PhoneFirstLetterInput: UIViewRepresentable {
    var isActive: Bool
    var clearText: Bool
    let submit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(submit: submit) }

    func makeUIView(context: Context) -> PracticeAnswerField {
        let field = PracticeAnswerField()
        field.isAccessibilityElement = true
        field.accessibilityIdentifier = "first-letter-input"
        field.accessibilityLabel = "Practice answer"
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        field.tintColor = .clear
        field.textColor = .clear
        field.backgroundColor = .clear
        field.delegate = context.coordinator
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        return field
    }

    func updateUIView(_ field: PracticeAnswerField, context: Context) {
        context.coordinator.submit = submit
        if clearText { field.text = "" }
        guard isActive else {
            if field.isFirstResponder { field.resignFirstResponder() }
            return
        }
        guard !field.isFirstResponder, !context.coordinator.focusScheduled else { return }
        context.coordinator.focusScheduled = true
        context.coordinator.focus(field)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var submit: (String) -> Void
        var focusScheduled = false

        init(submit: @escaping (String) -> Void) { self.submit = submit }

        func focus(_ field: UITextField?, attempt: Int = 0) {
            guard let field else {
                focusScheduled = false
                return
            }
            if field.window != nil, field.becomeFirstResponder() {
                focusScheduled = false
                return
            }
            guard attempt < 8 else {
                focusScheduled = false
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak field] in
                self?.focus(field, attempt: attempt + 1)
            }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            guard string.count == 1, let character = string.first, FirstLetterSource.isAnswer(character) else { return false }
            submit(string)
            return true
        }
    }
}

private final class PracticeAnswerField: UITextField {}
