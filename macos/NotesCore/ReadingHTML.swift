import Foundation
import libxml2

enum ReadingHTML {
    /// Plain text from the start of a note body, for the list preview.
    static func opening(in html: String) -> String {
        let plain = plainText(in: html)
        if plain.count <= 280 { return plain }
        return String(plain.prefix(280))
    }

    /// The note body as plain text, without the list preview's length limit.
    static func plainText(in html: String) -> String {
        let withoutScripts = replacing(
            #"<script\b[^>]*>[\s\S]*?</script>"#,
            in: html,
            options: [.caseInsensitive]
        )
        let withoutStyles = replacing(
            #"<style\b[^>]*>[\s\S]*?</style>"#,
            in: withoutScripts,
            options: [.caseInsensitive]
        )
        let withBreaks = replacing(#"<br\s*/?>"#, in: withoutStyles, with: " ", options: [.caseInsensitive])
        let withBlocks = replacing(
            #"</(?:p|div|li|h[1-6]|tr|blockquote|figcaption|pre)>"#,
            in: withBreaks,
            with: " ",
            options: [.caseInsensitive]
        )
        let withoutTags = replacing(#"<[^>]+>"#, in: withBlocks, with: " ")
        let decoded = decodedEntities(withoutTags)
        let collapsed = decoded.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let practiceExtractionVersion = 2

    /// Extracts visible prose from an inert HTML tree, without loading external resources.
    static func practiceBody(in html: String) throws -> String {
        let wrapped = "<html><body>" + html + "</body></html>"
        let options = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard let count = Int32(exactly: wrapped.utf8.count),
              let document = wrapped.withCString({ htmlReadMemory($0, count, nil, "UTF-8", Int32(options)) })
        else { throw LibraryError.message("The note body could not be read for practice.") }
        defer { xmlFreeDoc(document) }
        let blocks: Set<String> = ["p", "div", "li", "ul", "ol", "pre", "blockquote", "section",
                                   "article", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "table"]
        let excluded: Set<String> = ["head", "script", "style", "template", "noscript", "figure",
                                     "figcaption", "audio", "video", "picture", "img", "object",
                                     "embed", "iframe", "svg", "canvas", "input", "button"]
        var text = ""
        var pendingBoundary = false
        var hasTrailingCollapsibleSpace = false

        func trimCollapsibleSpace() {
            if hasTrailingCollapsibleSpace { text.removeLast() }
            hasTrailingCollapsibleSpace = false
        }

        func boundary() {
            pendingBoundary = !text.isEmpty && !text.hasSuffix("\n")
        }

        func append(_ value: String, preservingWhitespace: Bool = false) {
            if pendingBoundary || value.hasPrefix("\n") { trimCollapsibleSpace() }
            if pendingBoundary { text.append("\n") }
            pendingBoundary = false
            text.append(contentsOf: value)
            hasTrailingCollapsibleSpace = !preservingWhitespace && value.hasSuffix(" ")
        }

        func attribute(_ name: String, on node: xmlNodePtr) -> String? {
            let value = name.withCString { xmlGetProp(node, $0) }
            guard let value else { return nil }
            defer { xmlFree(value) }
            return String(cString: value)
        }

        func visit(_ node: xmlNodePtr, preservingWhitespace: Bool = false) {
            let element = node.pointee
            if element.type == XML_TEXT_NODE {
                let raw = element.content.map { String(cString: $0) } ?? ""
                let value = preservingWhitespace ? raw :
                    raw.replacingOccurrences(of: #"[\t\r\n ]+"#, with: " ", options: .regularExpression)
                if pendingBoundary && value.trimmingCharacters(in: .whitespaces).isEmpty { return }
                if text.isEmpty || text.hasSuffix("\n") || text.hasSuffix(" ") || pendingBoundary {
                    let trimmed = preservingWhitespace ? value : String(value.drop(while: { $0 == " " }))
                    if !trimmed.isEmpty { append(trimmed, preservingWhitespace: preservingWhitespace) }
                } else {
                    append(value, preservingWhitespace: preservingWhitespace)
                }
                return
            }
            guard element.type == XML_ELEMENT_NODE, let namePointer = element.name else { return }
            let name = String(cString: namePointer).lowercased()
            let style = attribute("style", on: node)?.lowercased() ?? ""
            let hiddenStyle = style.range(of: #"(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*(?:hidden|collapse))\s*(?:!important\s*)?(?:;|$)"#,
                                          options: .regularExpression) != nil
            let classes = Set((attribute("class", on: node) ?? "").split(whereSeparator: \.isWhitespace))
            guard !excluded.contains(name), attribute("hidden", on: node) == nil,
                  attribute("aria-hidden", on: node)?.lowercased() != "true",
                  attribute("data-nn-storage-path", on: node) == nil,
                  classes.isDisjoint(with: ["nn-audio-embed", "nn-attachment", "nn-file-embed"]),
                  !hiddenStyle else { return }
            if name == "br" {
                append("\n")
                return
            }
            if blocks.contains(name) { boundary() }
            let start = text.utf8.count
            var child = element.children
            while let current = child {
                visit(current, preservingWhitespace: preservingWhitespace || name == "pre")
                child = current.pointee.next
            }
            if name == "p", text.utf8.count == start { append("\n") }
            if blocks.contains(name) { boundary() }
            if ["td", "th"].contains(name), !text.hasSuffix(" ") { append(" ") }
        }

        if let root = xmlDocGetRootElement(document) { visit(root) }
        trimCollapsibleSpace()
        return text.trimmingCharacters(in: .newlines)
    }

    /// Text a search compares, including attachment file names and display names.
    static func searchText(in html: String, displayNames: [String: String]) -> String {
        let plain = plainText(in: html)
        let names = embeddedAudio(in: html).flatMap { clip -> [String] in
            var parts = [clip.fileName]
            if let display = displayNames[clip.storagePath], !display.isEmpty {
                parts.append(display)
            }
            let segment = clip.storagePath
                .split(whereSeparator: { $0 == "/" || $0 == "\\" })
                .last
                .map(String.init) ?? ""
            if !segment.isEmpty, segment != clip.fileName {
                parts.append(segment)
            }
            return parts
        }
        return ([plain] + names).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `html` contains a checklist.
    static func containsChecklist(in html: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive]
        if html.range(of: "data-type=\"taskList\"", options: options) != nil { return true }
        return html.range(of: "data-type=\"taskItem\"", options: options) != nil
    }

    /// Whether `html` contains an attachment.
    ///
    /// Audio embeds, images, videos, and file links count. A web link does not.
    static func containsAttachment(in html: String) -> Bool {
        if !embeddedAudio(in: html).isEmpty { return true }
        let options: String.CompareOptions = [.caseInsensitive]
        if html.range(of: "<img", options: options) != nil { return true }
        if html.range(of: "<video", options: options) != nil { return true }
        return html.range(of: "href=\"file:", options: options) != nil
    }

    #if os(macOS)
    static func document(
        body: String,
        colorScheme: String,
        title: String? = nil,
        dateHeading: String? = nil
    ) -> String {
        let scheme = colorScheme == "dark" ? "dark" : "light"
        let dateBlock = dateHeading.map { value in
            "<p id=\"note-date\" class=\"note-date\">\(escaped(value))</p>"
        } ?? ""
        let titleBlock = title.map { value in
            "<p data-note-title=\"\">\(escaped(value))</p>"
        } ?? ""
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
        html { visibility: hidden; }
        html.fonts-ready { visibility: visible; }
        :root { color-scheme: \(scheme); }
        \(ReadingStyle.rules)
        </style>
        <script>
        document.fonts.ready.then(() => document.documentElement.classList.add("fonts-ready"));
        </script>
        </head>
        <body><div class="noteText">\(dateBlock)\(titleBlock)\(injectAudio(body))</div></body>
        </html>
        """
    }
    #endif

    enum AudioEdit {
        case remove
        case rename(String)
        case replace(storagePath: String, mimeType: String?, sizeBytes: Int?)
        case insertTranscript([String])
    }

    enum ReadingBlock: Equatable {
        case text(String)
        case audio(storagePath: String, fileName: String, uploadedAt: String)
    }

    static func embeddedAudio(in html: String) -> [EmbeddedAudio] {
        figures(in: html).map { audio(in: $0.opening) }
    }

    /// Matches the saved figure path whether it came from WebKit or the native reader.
    static func containsAudio(at storagePath: String, in html: String) -> Bool {
        let path = decodedEntities(storagePath)
        return embeddedAudio(in: html).contains { decodedEntities($0.storagePath) == path }
    }

    /// Reads text and playable attachment metadata in document order without launching WebKit.
    static func readingBlocks(in html: String) -> [ReadingBlock] {
        let html = replacing(#"<(?:script|style)\b[^>]*>[\s\S]*?</(?:script|style)>"#,
                             in: html, options: [.caseInsensitive])
        var blocks: [ReadingBlock] = []
        var end = html.startIndex
        func appendText(_ markup: Substring) {
            let paragraphs = replacing(#"<br\s*/?>|</(?:p|div|li|h[1-6]|tr|blockquote|pre)>"#,
                                       in: String(markup), with: "\n", options: [.caseInsensitive])
            blocks += paragraphs.split(separator: "\n").compactMap {
                let text = plainText(in: String($0))
                return text.isEmpty ? nil : .text(text)
            }
        }
        if let figures = audioFigures(in: html) {
            for figure in figures {
                appendText(html[end..<figure.range.lowerBound])
                blocks.append(.audio(storagePath: figure.readerPath, fileName: figure.fileName, uploadedAt: figure.uploadedAt))
                end = figure.range.upperBound
            }
        } else {
            for figure in figures(in: html) {
                guard let range = Range(figure.range, in: html) else { continue }
                appendText(html[end..<range.lowerBound])
                let clip = audio(in: figure.opening)
                blocks.append(.audio(storagePath: clip.storagePath, fileName: decodedEntities(clip.fileName),
                                     uploadedAt: attribute("data-nn-uploaded-at", in: figure.opening) ?? ""))
                end = range.upperBound
            }
        }
        appendText(html[end...])
        return blocks
    }

    /// Audio figures used to build the library, without extracting the note's text.
    static func audioLibraryClips(in html: String) -> [(storagePath: String, fileName: String, uploadedAt: String)] {
        if let figures = audioFigures(in: html) {
            return figures.map { ($0.readerPath, $0.fileName, $0.uploadedAt) }
        }
        return figures(in: html).map { figure in
            let clip = audio(in: figure.opening)
            return (
                clip.storagePath,
                decodedEntities(clip.fileName),
                attribute("data-nn-uploaded-at", in: figure.opening) ?? ""
            )
        }
    }

    struct AudioFigure: Encodable {
        let path: String
        let readerPath: String
        let html: String
        let fileName: String
        let uploadedAt: String
        fileprivate let range: Range<String.Index>
        private enum CodingKeys: String, CodingKey { case path, html }
    }

    /// Scans complete tags, quoted attributes and comments before pairing figure boundaries.
    /// Rejects ambiguous or incomplete input rather than extracting a partial figure.
    static func audioFigures(in html: String) -> [AudioFigure]? {
        let pattern = #"<!--[\s\S]*?-->|<![^>]*>|</?[A-Za-z][A-Za-z0-9:-]*(?:[^<>"']|"[^"]*"|'[^']*')*>"#
        guard let lexer = try? NSRegularExpression(pattern: pattern),
              let attributes = try? NSRegularExpression(pattern: #"([^\s=/'"<>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#)
        else { return nil }
        var stack: [(start: String.Index, path: String?, readerPath: String, fileName: String, uploadedAt: String)] = []
        var figures: [AudioFigure] = []
        var end = html.startIndex
        var rawTextTag: String?
        for match in lexer.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { return nil }
            let tag = html[range]
            let closing = tag.hasPrefix("</")
            let name = tag.dropFirst(closing ? 2 : 1).prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ":") }.lowercased()
            if let raw = rawTextTag {
                if closing && name == raw { rawTextTag = nil }
                end = range.upperBound
                continue
            }
            // An unconsumed tag opener may be malformed markup or an unterminated comment.
            if html[end..<range.lowerBound].contains("<") { return nil }
            end = range.upperBound
            if tag.hasPrefix("<!--") {
                guard tag.hasSuffix("-->") else { return nil }
                continue
            }
            if tag.hasPrefix("<!") {
                guard tag.lowercased().hasPrefix("<!doctype") else { return nil }
                continue
            }
            if ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes"].contains(name), !closing {
                rawTextTag = name
            }
            guard name == "figure" else { continue }
            if closing {
                guard let figure = stack.popLast() else { return nil }
                if let path = figure.path {
                    let full = figure.start..<range.upperBound
                    figures.append(AudioFigure(path: path, readerPath: figure.readerPath, html: String(html[full]),
                                               fileName: figure.fileName, uploadedAt: figure.uploadedAt, range: full))
                }
            } else {
                let opening = String(tag.dropFirst(7))
                var values: [String: String] = [:]
                for attribute in attributes.matches(in: opening, range: NSRange(opening.startIndex..., in: opening)) {
                    guard let key = Range(attribute.range(at: 1), in: opening),
                          let value = (2...4).compactMap({ Range(attribute.range(at: $0), in: opening) }).first
                    else { return nil }
                    let name = opening[key].lowercased()
                    if values[name] == nil { values[name] = String(opening[value]) }
                }
                let isAudio = values["class"].map(decodedEntities)?.split(whereSeparator: \.isWhitespace).contains("nn-audio-embed") == true
                let readerPath = isAudio ? values["data-nn-storage-path"] : nil
                let path = readerPath.map(decodedEntities)
                if stack.contains(where: { $0.path != nil }) { return nil }
                let fileName = values["data-nn-file-name"].map(decodedEntities).flatMap { $0.isEmpty ? nil : $0 }
                    ?? path?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "Audio"
                stack.append((range.lowerBound, path.flatMap { $0.isEmpty ? nil : $0 },
                              readerPath ?? "", fileName, values["data-nn-uploaded-at"] ?? ""))
            }
        }
        guard stack.isEmpty, rawTextTag == nil, !html[end...].contains("<") else { return nil }
        return figures
    }

    /// Splits out one verified occurrence while preserving the original surrounding HTML.
    static func extractingAudio(at index: Int, matchingPaths paths: [String], in html: String)
        -> (remaining: String, figure: String)? {
        guard let matches = audioFigures(in: html), matches.indices.contains(index),
              matches.map(\.path) == paths else { return nil }
        let figure = matches[index]
        var remaining = html
        remaining.removeSubrange(figure.range)
        return (remaining, figure.html)
    }

    /// Updates only the matching audio figure or inserts text immediately after it.
    static func editingAudio(_ edit: AudioEdit, at storagePath: String, in html: String) -> String? {
        let matches = figures(in: html).filter {
            attribute("data-nn-storage-path", in: $0.opening).map(decodedEntities) == decodedEntities(storagePath)
        }
        guard !matches.isEmpty else { return nil }
        var result = html
        if case .insertTranscript(let paragraphs) = edit {
            guard let first = matches.first, let range = Range(first.range, in: result) else { return nil }
            let key = escaped(decodedEntities(storagePath))
            let markup = paragraphs.map { "<p data-nn-transcript-for=\"\(key)\">\(escaped($0))</p>" }.joined()
            result.insert(contentsOf: markup, at: range.upperBound)
            return result
        }
        for figure in matches.reversed() {
            guard let range = Range(figure.range, in: result) else { continue }
            switch edit {
            case .remove:
                result.removeSubrange(range)
            case .rename(let name):
                let opening = replacing(#"\s+data-nn-file-name="[^"]*""#, in: figure.opening, with: "")
                let label = escaped(name)
                let body = withoutCaption(String(result[range]))
                guard let start = body.firstIndex(of: ">"),
                      let end = body.range(of: "</figure>", options: [.backwards, .caseInsensitive]) else { continue }
                let contents = body[body.index(after: start)..<end.lowerBound]
                result.replaceSubrange(range, with: """
                <figure\(opening) data-nn-file-name="\(label)">\(contents)<figcaption class="nn-audio-caption">\(label)</figcaption></figure>
                """)
            case .replace(let nextPath, let mimeType, let sizeBytes):
                var opening = replacing(#"\s+data-nn-storage-path="[^"]*""#, in: figure.opening, with: "")
                opening += #" data-nn-storage-path="\#(escaped(nextPath))""#
                if let mimeType {
                    opening = replacing(#"\s+data-nn-mime-type="[^"]*""#, in: opening, with: "")
                    opening += #" data-nn-mime-type="\#(escaped(mimeType))""#
                }
                if let sizeBytes {
                    opening = replacing(#"\s+data-nn-size-bytes="[^"]*""#, in: opening, with: "")
                    opening += #" data-nn-size-bytes="\#(sizeBytes)""#
                }
                let body = String(result[range])
                guard let start = body.firstIndex(of: ">"),
                      let end = body.range(of: "</figure>", options: [.backwards, .caseInsensitive]) else { continue }
                let contents = body[body.index(after: start)..<end.lowerBound]
                result.replaceSubrange(range, with: "<figure\(opening)>\(contents)</figure>")
            case .insertTranscript:
                break
            }
        }
        if case .replace(let nextPath, _, _) = edit {
            result = replacingTranscriptKeys(from: storagePath, to: nextPath, in: result)
        }
        return result
    }

    /// Rewrites `data-nn-transcript-for` values that pointed at `from` so they follow a converted file.
    static func replacingTranscriptKeys(from oldPath: String, to newPath: String, in html: String) -> String {
        let old = escaped(decodedEntities(oldPath))
        let next = escaped(decodedEntities(newPath))
        guard old != next else { return html }
        return html.replacingOccurrences(
            of: #"data-nn-transcript-for="\#(old)""#,
            with: #"data-nn-transcript-for="\#(next)""#
        )
    }

    private static func audio(in opening: String) -> EmbeddedAudio {
        let storagePath = attribute("data-nn-storage-path", in: opening) ?? ""
        let named = attribute("data-nn-file-name", in: opening) ?? ""
        let fileName = named.isEmpty
            ? (storagePath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "Audio")
            : named
        return EmbeddedAudio(storagePath: storagePath, fileName: fileName)
    }

    static func injectAudio(_ html: String) -> String {
        var result = html
        for figure in figures(in: html).reversed() {
            guard let storagePath = attribute("data-nn-storage-path", in: figure.opening),
                  !storagePath.isEmpty,
                  let full = Range(figure.range, in: result)
            else {
                continue
            }
            var markup = withoutCaption(String(result[full]))
            if markup.range(of: "<audio", options: .caseInsensitive) == nil,
               let close = markup.range(of: "</figure>", options: [.backwards, .caseInsensitive]) {
                markup.insert(contentsOf: audioPlayer(storagePath: storagePath), at: close.lowerBound)
            }
            result.replaceSubrange(full, with: markup)
        }
        return result
    }

    static func audioPlayer(storagePath: String) -> String {
        let encoded = percentEncodedPath(storagePath)
        return #"<audio controls preload="metadata" src="notes-audio://clip?path=\#(encoded)"></audio>"#
    }

    static func percentEncodedPath(_ storagePath: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return storagePath.addingPercentEncoding(withAllowedCharacters: allowed) ?? storagePath
    }

    private static func withoutCaption(_ markup: String) -> String {
        guard let expression = try? NSRegularExpression(
            pattern: #"<figcaption\b[^>]*>[\s\S]*?</figcaption>"#,
            options: [.caseInsensitive]
        ) else {
            return markup
        }
        let range = NSRange(markup.startIndex..<markup.endIndex, in: markup)
        return expression.stringByReplacingMatches(in: markup, range: range, withTemplate: "")
    }

    private static func replacing(
        _ pattern: String,
        in text: String,
        with replacement: String = " ",
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }

    private static func decodedEntities(_ text: String) -> String {
        var result = decodedNumericEntities(text)
        let named = [
            ("&nbsp;", " "),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&")
        ]
        for (entity, value) in named {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }

    private static func decodedNumericEntities(_ text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]+);"#) else {
            return text
        }
        var result = text
        let range = NSRange(result.startIndex..<result.endIndex, in: result)
        for match in expression.matches(in: result, range: range).reversed() {
            guard let whole = Range(match.range, in: result),
                  let marker = Range(match.range(at: 1), in: result),
                  let digits = Range(match.range(at: 2), in: result)
            else {
                continue
            }
            let hex = !result[marker].isEmpty
            let number = String(result[digits])
            let scalar = hex ? UInt32(number, radix: 16) : UInt32(number)
            guard let scalar, let unicode = UnicodeScalar(scalar) else { continue }
            result.replaceSubrange(whole, with: String(Character(unicode)))
        }
        return result
    }

    private static func escaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct FigureMatch {
        var range: NSRange
        var opening: String
    }

    private static func figures(in html: String) -> [FigureMatch] {
        guard let expression = try? NSRegularExpression(
            pattern: #"<figure\b([^>]*)>([\s\S]*?)</figure>"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return expression.matches(in: html, range: range).compactMap { match in
            guard let openingRange = Range(match.range(at: 1), in: html) else {
                return nil
            }
            let opening = String(html[openingRange])
            guard opening.contains("nn-audio-embed"), opening.contains("data-nn-storage-path") else {
                return nil
            }
            return FigureMatch(range: match.range, opening: opening)
        }
    }

    private static func attribute(_ name: String, in opening: String) -> String? {
        let pattern = #"\b\#(NSRegularExpression.escapedPattern(for: name))="([^"]*)""#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: opening,
                range: NSRange(opening.startIndex..<opening.endIndex, in: opening)
              ),
              let valueRange = Range(match.range(at: 1), in: opening)
        else {
            return nil
        }
        return String(opening[valueRange])
    }
}

#if os(macOS)
private enum ReadingStyle {
    static let rules = """
    html, body {
      background: transparent;
      color: CanvasText;
      max-width: 100%;
      min-height: 100%;
      margin: 0;
      overflow-x: clip;
      overscroll-behavior-x: none;
      font-family: -apple-system, BlinkMacSystemFont, sans-serif;
    }
    body {
      display: flex;
      flex-direction: column;
    }
    .noteText p.note-date {
      margin: 11px 0 0;
      padding: 0;
      text-align: center;
      font-family: -apple-system, BlinkMacSystemFont, sans-serif;
      font-size: \(NoteTypography.editorDateSize)px;
      font-weight: \(NoteTypography.cssWeight(NoteTypography.editorDateWeight));
      line-height: \(NoteTypography.editorDateLineHeight)px;
      color: color-mix(in srgb, CanvasText 50%, transparent);
    }
    .noteText {
      flex: 1 0 auto;
      min-width: 0;
      max-width: 100%;
      font-family: -apple-system, BlinkMacSystemFont, sans-serif;
      font-size: \(NoteTypography.editorBodySize)px;
      font-weight: \(NoteTypography.cssWeight(NoteTypography.editorBodyWeight));
      line-height: \(NoteTypography.editorBodyLineHeight)px;
      font-variant-ligatures: none;
      white-space: pre-wrap;
      overflow-wrap: break-word;
      color: CanvasText;
    }
    .noteText p { margin: 0.45rem 0; }
    .noteText p[data-note-title] {
      font-size: \(NoteTypography.editorTitleSize)px;
      font-weight: \(NoteTypography.cssWeight(NoteTypography.editorTitleWeight));
      line-height: \(NoteTypography.editorTitleLineHeight)px;
      margin: 8px 0 12px;
    }
    .noteText h1, .noteText h2, .noteText h3 {
      line-height: \(NoteTypography.editorHeadingLineHeight)px;
      margin: 0.7rem 0 0.35rem;
    }
    .noteText h1, .noteText h2 {
      font-size: \(NoteTypography.editorHeadingSize)px;
      font-weight: \(NoteTypography.cssWeight(NoteTypography.editorHeadingWeight));
    }
    .noteText h3 {
      font-size: \(NoteTypography.editorSubheadingSize)px;
      font-weight: \(NoteTypography.cssWeight(NoteTypography.editorSubheadingWeight));
    }
    .noteText pre {
      max-width: 100%;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: \(NoteTypography.editorMonospacedSize)px;
      white-space: pre-wrap;
      overflow-wrap: anywhere;
    }
    .noteText img, .noteText video, .noteText figure, .noteText pre { max-width: 100%; }
    .noteText blockquote {
      margin: 0.6rem 0;
      padding-left: 0.75rem;
      border-left: 3px solid color-mix(in srgb, CanvasText 35%, transparent);
    }
    .noteText ul, .noteText ol { margin: 0.45rem 0; padding-left: 30px; }
    .noteText ul[data-list="dash"] { list-style-type: "–  "; }
    .noteText ul[data-type="taskList"] { list-style: none; padding-left: 0; }
    .noteText ul[data-type="taskList"] li {
      display: flex;
      gap: 0.4rem;
      align-items: flex-start;
    }
    .noteText figure { margin: 0.75rem 0; }
    .noteText .tableWrapper { max-width: 100%; margin: 0.75rem 0; }
    .noteText table {
      border-collapse: collapse;
      table-layout: fixed;
      width: 100%;
      margin: 0;
    }
    .noteText td, .noteText th {
      border: 1px solid color-mix(in srgb, CanvasText 25%, transparent);
      padding: 6px 8px;
      vertical-align: top;
      overflow-wrap: break-word;
    }
    .noteText td p, .noteText th p { margin: 0; }
    mark { color: inherit; background-color: transparent; border-radius: 3px; }
    mark[data-color="purple"] {
      color: light-dark(rgb(203, 48, 224), rgb(219, 52, 242)) !important;
      background-color: light-dark(rgb(203 48 224 / 15%), rgb(219 52 242 / 15%)) !important;
    }
    mark[data-color="pink"] {
      color: light-dark(rgb(255, 45, 85), rgb(255, 55, 95)) !important;
      background-color: light-dark(rgb(255 45 85 / 15%), rgb(255 55 95 / 15%)) !important;
    }
    mark[data-color="orange"] {
      color: light-dark(rgb(255, 141, 40), rgb(255, 146, 48)) !important;
      background-color: light-dark(rgb(255 141 40 / 15%), rgb(255 146 48 / 15%)) !important;
    }
    mark[data-color="mint"] {
      color: light-dark(rgb(0, 200, 179), rgb(0, 218, 195)) !important;
      background-color: light-dark(rgb(0 200 179 / 15%), rgb(0 218 195 / 15%)) !important;
    }
    mark[data-color="blue"] {
      color: light-dark(rgb(0, 136, 255), rgb(0, 145, 255)) !important;
      background-color: light-dark(rgb(0 136 255 / 15%), rgb(0 145 255 / 15%)) !important;
    }
    figure { margin: 0.75rem 0; }
    .nn-audio-caption { display: none; }
    audio { display: block; width: 100%; margin: 0.35rem 0; }
    """
}

#endif
