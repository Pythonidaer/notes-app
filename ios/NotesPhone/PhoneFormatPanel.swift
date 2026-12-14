import SwiftUI

struct PhoneFormatState: Decodable {
    var block = "body"
    var highlight = ""
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var bullet = false
    var dash = false
    var ordered = false
    var quote = false
    var canIndent = false
    var canOutdent = false
}

struct PhoneFormatPanel: View {
    let state: PhoneFormatState
    let highlightColor: PhoneHighlightColor
    let apply: (String) -> Void
    let showHighlightColors: (CGRect) -> Void
    let dismiss: () -> Void

    @State private var highlightButtonFrame = CGRect.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Format")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PhoneGlassButton(symbol: "xmark", title: "Close Format", action: dismiss)
            }
            blockStyles
            HStack(spacing: 10) {
                segment {
                    formatButton("Bold", symbol: "bold", command: "bold", selected: state.bold)
                    formatButton("Italic", symbol: "italic", command: "italic", selected: state.italic)
                    formatButton("Underline", symbol: "underline", command: "underline", selected: state.underline)
                    formatButton("Strikethrough", symbol: "strikethrough", command: "strike", selected: state.strike,
                                 divider: false)
                }
                segment {
                    formatButton("Highlight", symbol: "highlighter", command: "toggle-highlight:\(highlightColor.rawValue)",
                                 selected: !state.highlight.isEmpty)
                    highlightPicker
                }
                .frame(maxWidth: 106)
            }
            HStack(spacing: 10) {
                segment {
                    formatButton("Bulleted List", symbol: "list.bullet", command: "bullet", selected: state.bullet)
                    formatButton("Dashed List", symbol: "list.dash", command: "dash", selected: state.dash)
                    formatButton("Numbered List", symbol: "list.number", command: "ordered", selected: state.ordered,
                                 divider: false)
                }
                segment {
                    formatButton("Decrease Indent", symbol: "decrease.indent", command: "outdent", enabled: state.canOutdent)
                    formatButton("Increase Indent", symbol: "increase.indent", command: "indent",
                                 enabled: state.canIndent, divider: false)
                }
                .frame(maxWidth: 106)

                segment {
                    formatButton("Quote", symbol: "rectangle.leadingthird.inset.filled", command: "quote",
                                 selected: state.quote, divider: false)
                }
                .frame(width: 44)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 38)
        .foregroundStyle(PhonePalette.ink)
        .background(PhonePalette.surface, in: RoundedRectangle(cornerRadius: 34))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .accessibilityIdentifier("format-panel")
        .accessibilityAction(.escape, dismiss)
    }

    private var blockStyles: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 1) {
                blockStyle("Title", command: "title", font: .headline)
                blockStyle("Heading", command: "heading", font: .subheadline.weight(.semibold))
                blockStyle("Subheading", command: "subheading", font: .footnote.weight(.semibold))
                blockStyle("Body", command: "body", font: .footnote)
                blockStyle("Monostyled", command: "monostyled", font: .system(.footnote, design: .monospaced))
            }
            .padding(3)
        }
        .scrollIndicators(.hidden)
        .background(PhonePalette.field, in: Capsule())
        .clipShape(Capsule())
    }

    private func blockStyle(_ title: String, command: String, font: Font) -> some View {
        let selected = state.block == command
        return Button { apply(command) } label: {
            Text(title)
                .font(font)
                .fixedSize()
                .padding(.horizontal, 13)
                .frame(minHeight: 38)
                .foregroundStyle(selected ? Color.white : PhonePalette.ink)
                .background(selected ? PhonePalette.confirmation : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var highlightPicker: some View {
        Button { showHighlightColors(highlightButtonFrame) } label: {
            Circle()
                .fill(highlightColor.swatch)
                .frame(width: 14, height: 14)
        }
        .buttonStyle(FormatSegmentStyle(divider: false))
        .accessibilityLabel("Highlight Color")
        .accessibilityValue(highlightColor.title)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            highlightButtonFrame = $0
        }
    }

    private func segment<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0, content: content)
            .background(PhonePalette.field, in: Capsule())
            .clipShape(Capsule())
    }

    private func formatButton(_ title: String, symbol: String, command: String,
                              selected: Bool = false, enabled: Bool = true, divider: Bool = true) -> some View {
        Button { apply(command) } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
        }
        .buttonStyle(FormatSegmentStyle(selected: selected, divider: divider))
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FormatSegmentStyle: ButtonStyle {
    var selected = false
    var divider = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let filled = selected || configuration.isPressed
        configuration.label
            .frame(minWidth: 36, maxWidth: .infinity)
            .frame(height: 44)
            .foregroundStyle(filled ? Color.white : isEnabled ? PhonePalette.ink : PhonePalette.chevron)
            .background {
                Rectangle().fill(filled ? PhonePalette.confirmation : Color.clear)
            }
            .overlay(alignment: .trailing) {
                if divider {
                    Rectangle()
                        .fill(PhonePalette.surface)
                        .frame(width: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
    }
}

enum PhoneHighlightColor: String, CaseIterable, Identifiable {
    case blue, mint, orange, pink, purple

    var id: Self { self }
    var title: String { rawValue.capitalized }

    /// sRGB picker colors sampled from the iPhone reference and matched to the editor's palette.
    var swatch: Color {
        switch self {
        case .blue: Color(red: 0, green: 136 / 255, blue: 1)
        case .mint: Color(red: 0, green: 200 / 255, blue: 179 / 255)
        case .orange: Color(red: 1, green: 141 / 255, blue: 40 / 255)
        case .pink: Color(red: 1, green: 45 / 255, blue: 85 / 255)
        case .purple: Color(red: 203 / 255, green: 48 / 255, blue: 224 / 255)
        }
    }
}

struct PhoneHighlightPalette: View {
    let selectedColor: PhoneHighlightColor
    let choose: (PhoneHighlightColor) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(PhoneHighlightColor.allCases) { color in
                Button { choose(color) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 1)
                            .frame(width: 13)
                            .opacity(selectedColor == color ? 1 : 0)
                            .accessibilityHidden(true)
                        Circle()
                            .fill(color.swatch)
                            .frame(width: 17, height: 17)
                            .accessibilityHidden(true)
                        Text(color.title)
                            .font(.body)
                            .foregroundStyle(PhonePalette.ink)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 4)
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedColor == color ? .isSelected : [])
            }
        }
        .padding(.vertical, 7)
        .phoneGlass(in: RoundedRectangle(cornerRadius: 29))
        .accessibilityAction(.escape, dismiss)
    }
}
