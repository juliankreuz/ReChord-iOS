import Foundation

// MARK: - TTML XMLParser Delegate

final class TTMLXMLParserDelegate: NSObject, XMLParserDelegate {
    struct ParsedParagraph {
        let line: LyricLine
        let agent: String?
    }

    private enum Piece {
        case span(startMs: Int64, endMs: Int64, text: String)
        case space
    }

    private struct ActiveSpan {
        let startMs: Int64?
        let endMs: Int64?
        let isSkipped: Bool
        let isBackground: Bool
        var hasTimedChild: Bool = false
        var text: String = ""
    }

    var paragraphs: [ParsedParagraph] = []

    private var inParagraph = false
    private var paragraphBegin: Int64?
    private var paragraphEnd: Int64?
    private var paragraphAgent: String?
    private var paragraphIsBackground = false
    private var paragraphPlainText = ""
    private var bgPlainText = ""
    private var leadPieces: [Piece] = []
    private var bgPieces: [Piece] = []
    private var hasTimedLeadSpan = false
    private var hasTimedBgSpan = false
    private var spanStack: [ActiveSpan] = []

    private static let skippedRoles: Set<String> = ["x-translation", "x-roman"]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()

        if local == "p" {
            inParagraph = true
            paragraphBegin = LyricsParser.parseTTMLTime(attributeDict["begin"])
            paragraphEnd = LyricsParser.parseTTMLTime(attributeDict["end"])
            paragraphAgent = qualifiedAttr(attributeDict, name: "ttm:agent")
            paragraphIsBackground = qualifiedAttr(attributeDict, name: "ttm:role")?.lowercased() == "x-bg"
            paragraphPlainText = ""
            bgPlainText = ""
            leadPieces = []
            bgPieces = []
            hasTimedLeadSpan = false
            hasTimedBgSpan = false
            spanStack = []
            return
        }

        guard inParagraph, local == "span" else { return }

        let role = qualifiedAttr(attributeDict, name: "ttm:role")?.lowercased() ?? ""
        let parentSkipped = spanStack.last?.isSkipped ?? false
        let parentBg = spanStack.last?.isBackground ?? paragraphIsBackground
        let isSkipped = parentSkipped || Self.skippedRoles.contains(role)
        let isBg = parentBg || role == "x-bg"

        let start = LyricsParser.parseTTMLTime(attributeDict["begin"])
        let end = LyricsParser.parseTTMLTime(attributeDict["end"])
        if start != nil, !spanStack.isEmpty {
            spanStack[spanStack.count - 1].hasTimedChild = true
        }
        spanStack.append(ActiveSpan(startMs: start, endMs: end, isSkipped: isSkipped, isBackground: isBg))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }
        if let last = spanStack.last {
            if last.isSkipped { return }
            spanStack[spanStack.count - 1].text += string
            if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && string.contains(where: \.isWhitespace) {
                if last.hasTimedChild {
                    if last.isBackground { bgPieces.append(.space) } else { leadPieces.append(.space) }
                }
            }
        } else {
            if paragraphIsBackground {
                bgPlainText += string
                if string.contains(where: \.isWhitespace) {
                    bgPieces.append(.space)
                }
            } else {
                paragraphPlainText += string
                if string.contains(where: \.isWhitespace) {
                    leadPieces.append(.space)
                }
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()

        if local == "span", inParagraph, let finished = spanStack.popLast() {
            if !finished.isSkipped && !finished.hasTimedChild {
                let rawText = finished.text
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let start = finished.startMs {
                    if !trimmed.isEmpty {
                        let end = finished.endMs ?? (start + 350)
                        let hadLeadingSpace = rawText.first?.isWhitespace == true
                        let hadTrailingSpace = rawText.last?.isWhitespace == true
                        if finished.isBackground {
                            hasTimedBgSpan = true
                            if hadLeadingSpace { bgPieces.append(.space) }
                            bgPieces.append(.span(startMs: start, endMs: max(start, end), text: trimmed))
                            if hadTrailingSpace { bgPieces.append(.space) }
                        } else {
                            hasTimedLeadSpan = true
                            if hadLeadingSpace { leadPieces.append(.space) }
                            leadPieces.append(.span(startMs: start, endMs: max(start, end), text: trimmed))
                            if hadTrailingSpace { leadPieces.append(.space) }
                        }
                    }
                } else if !rawText.isEmpty {
                    // Preserve untimed <span> text in both plain and mixed timed paragraphs.
                    let hadLeadingSpace = rawText.first?.isWhitespace == true
                    let hadTrailingSpace = rawText.last?.isWhitespace == true
                    if finished.isBackground {
                        bgPlainText += rawText
                        if !trimmed.isEmpty {
                            let anchor = lastEndMs(in: bgPieces) ?? paragraphBegin ?? 0
                            if hadLeadingSpace { bgPieces.append(.space) }
                            bgPieces.append(.span(startMs: anchor, endMs: anchor, text: trimmed))
                            if hadTrailingSpace { bgPieces.append(.space) }
                        }
                    } else if !spanStack.isEmpty {
                        spanStack[spanStack.count - 1].text += rawText
                    } else {
                        paragraphPlainText += rawText
                        if !trimmed.isEmpty {
                            let anchor = lastEndMs(in: leadPieces) ?? paragraphBegin ?? 0
                            if hadLeadingSpace { leadPieces.append(.space) }
                            leadPieces.append(.span(startMs: anchor, endMs: anchor, text: trimmed))
                            if hadTrailingSpace { leadPieces.append(.space) }
                        }
                    }
                }
            }
            return
        }

        if local == "p", inParagraph {
            inParagraph = false
            let leadWords = hasTimedLeadSpan ? mergePieces(leadPieces) : []
            let bgWords = hasTimedBgSpan ? mergePieces(bgPieces) : []
            let bgTrimmed = bgPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
            let bgLine: LyricLine? = {
                if !bgWords.isEmpty {
                    return LyricLine(
                        timeMs: bgWords[0].startMs,
                        text: bgWords.map(\.text).joined(separator: " "),
                        words: bgWords
                    )
                }
                if !bgTrimmed.isEmpty, let begin = paragraphBegin {
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil }
                    return LyricLine(timeMs: begin, text: bgTrimmed, sungUntilMs: end)
                }
                return nil
            }()

            if leadWords.isEmpty {
                let trimmed = paragraphPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, let begin = paragraphBegin {
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil }
                    let line = LyricLine(timeMs: begin, text: trimmed, sungUntilMs: end, background: bgLine)
                    paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
                } else if let bgLine {
                    let begin = paragraphBegin ?? bgLine.timeMs
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil } ?? bgLine.sungUntilMs
                    let line = LyricLine(
                        timeMs: begin,
                        text: bgLine.text,
                        words: bgLine.words,
                        sungUntilMs: end
                    )
                    paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
                }
            } else {
                let begin = min(paragraphBegin ?? leadWords[0].startMs, leadWords[0].startMs)
                let line = LyricLine(
                    timeMs: begin,
                    text: leadWords.map(\.text).joined(separator: " "),
                    words: leadWords,
                    sungUntilMs: paragraphEnd,
                    background: bgLine
                )
                paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
            }
        }
    }

    private func lastEndMs(in pieces: [Piece]) -> Int64? {
        for piece in pieces.reversed() {
            if case .span(_, let endMs, _) = piece {
                return endMs
            }
        }
        return nil
    }

    private func qualifiedAttr(_ attrs: [String: String], name: String) -> String? {
        if let exact = attrs[name], !exact.isEmpty { return exact }
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if let localVal = attrs[local], !localVal.isEmpty { return localVal }
        for (k, v) in attrs where !v.isEmpty && (k.hasSuffix(":\(local)") || k == local) {
            return v
        }
        return nil
    }

    /// Adjacent spans with no whitespace between them become syllables of a single `LyricWord`.
    private func mergePieces(_ pieces: [Piece]) -> [LyricWord] {
        var words: [LyricWord] = []
        var run: [(startMs: Int64, endMs: Int64, text: String)] = []

        func flush() {
            guard !run.isEmpty else { return }
            var combined = ""
            var syllables: [LyricSyllable] = []
            for part in run {
                let startChar = combined.count
                combined += part.text
                let endChar = combined.count
                syllables.append(
                    LyricSyllable(startMs: part.startMs, endMs: part.endMs, startChar: startChar, endChar: endChar)
                )
            }
            let norm = LyricSyllable.normalized(syllables, length: combined.count)
            let startMs = run.first?.startMs ?? 0
            let endMs = run.last?.endMs ?? startMs
            words.append(LyricWord(startMs: startMs, endMs: max(startMs, endMs), text: combined, syllables: norm))
            run.removeAll(keepingCapacity: true)
        }

        for piece in pieces {
            switch piece {
            case .space:
                flush()
            case .span(let s, let e, let t):
                run.append((s, e, t))
            }
        }
        flush()
        return words
    }
}
