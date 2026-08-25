import AppKit

/// Converts between `TaggedTextDocument`, TextKit attachments, and pasteboard
/// payloads. The private type `com.taggedtext.document` carries token `id`s;
/// `UTType.taggedText` is the public Transferable JSON and is a different UTI.
enum TaggedTextCodec {
    static let pasteboardType = NSPasteboard.PasteboardType("com.taggedtext.document")
    static let maximumPayloadBytes = 256 * 1024

    static func defaultAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.preferredFont(forTextStyle: .body),
            .foregroundColor: NSColor.labelColor
        ]
    }

    static func attributedString(
        from document: TaggedTextDocument,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSAttributedString {
        let attrs = attributes ?? defaultAttributes()
        let content = NSMutableAttributedString()
        for run in document.runs {
            switch run {
            case .text(let string):
                content.append(NSAttributedString(string: string, attributes: attrs))
            case .token(let token):
                content.append(.token(token, font: attrs[.font] as? NSFont))
            }
        }
        return content
    }

    static func document(from string: NSAttributedString) -> TaggedTextDocument {
        var runs: [TaggedTextDocument.Run] = []
        var buffer = ""
        let nsString = string.string as NSString
        var index = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(.text(buffer))
            buffer = ""
        }

        while index < nsString.length {
            var effective = NSRange()
            let attachment = string.attribute(.attachment, at: index, effectiveRange: &effective) as? NSTextAttachment

            if let cell = attachment?.attachmentCell as? TokenAttachmentCell {
                flush()
                runs.append(.token(cell.token))
                index = max(NSMaxRange(effective), index + 1)
                continue
            }

            if attachment != nil || nsString.character(at: index) == unichar(NSTextAttachment.character) {
                index = attachment == nil ? index + 1 : max(NSMaxRange(effective), index + 1)
                continue
            }

            let composed = nsString.rangeOfComposedCharacterSequence(at: index)
            buffer.append(nsString.substring(with: composed))
            index = NSMaxRange(composed)
        }
        flush()
        return TaggedTextDocument(runs: runs)
    }

    static func plainString(from string: NSAttributedString) -> String {
        plainString(from: document(from: string))
    }

    static func plainString(from document: TaggedTextDocument) -> String {
        document.plainText
    }

    static func pasteboardItem(
        from document: TaggedTextDocument,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = pasteboardData(from: document) {
            item.setData(data, forType: pasteboardType)
        }
        item.setString(plainString(from: document), forType: .string)
        let flattened = NSAttributedString(
            string: plainString(from: document),
            attributes: attributes ?? defaultAttributes()
        )
        if let rtf = flattened.rtf(
            from: NSRange(location: 0, length: flattened.length),
            documentAttributes: [:]
        ) {
            item.setData(rtf, forType: .rtf)
        }
        if let html = htmlString(from: document).data(using: .utf8), html.count <= maximumPayloadBytes {
            item.setData(html, forType: .html)
        }
        return item
    }

    static func htmlString(from document: TaggedTextDocument) -> String {
        var html = "<meta charset=\"utf-8\"><span data-tagged-text=\"1\" style=\"white-space:pre-wrap\">"
        for run in document.runs {
            switch run {
            case .text(let string):
                html += escapeHTML(string)
            case .token(let token):
                html += "<span data-tagged-token=\"\(escapeHTMLAttribute(token.id))\">\(escapeHTML(token.displayLabel))</span>"
            }
        }
        html += "</span>"
        return html
    }

    static func attributedString(
        fromPasteboard pboard: NSPasteboard,
        kinds: [TaggedTextKind],
        provider: (any TaggedTextProviding)?,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSAttributedString? {
        if let data = data(fromPasteboard: pboard),
           let document = document(fromPasteboardData: data, kinds: kinds, provider: provider) {
            return attributedString(from: document, attributes: attributes)
        }

        var candidates: [NSAttributedString] = []
        func add(_ value: NSAttributedString?) {
            guard let value, value.length > 0 else { return }
            candidates.append(value)
        }

        add(pboard.string(forType: .string).map { NSAttributedString(string: $0) })
        if let data = pboard.data(forType: .html), data.count <= maximumPayloadBytes {
            if let html = decodeHTMLString(data),
               html.contains("data-tagged-text=\"1\""),
               html.contains("data-tagged-token"),
               let marked = document(fromMarkedHTML: html, kinds: kinds, provider: provider) {
                add(attributedString(from: marked, attributes: attributes))
            } else {
                add(attributedString(fromHTML: data))
            }
        }
        if let data = pboard.data(forType: .rtf), data.count <= maximumPayloadBytes {
            add(NSAttributedString(rtf: data, documentAttributes: nil))
        }
        if let data = pboard.data(forType: .rtfd), data.count <= maximumPayloadBytes {
            add(NSAttributedString(rtfd: data, documentAttributes: nil))
        }

        guard !candidates.isEmpty else { return nil }

        let resolved = candidates.map { incoming in
            attributedString(resolving: incoming, kinds: kinds, provider: provider, attributes: attributes)
        }
        return bestResolved(resolved, preferredPlain: pboard.string(forType: .string))
    }

    private static func data(fromPasteboard pboard: NSPasteboard) -> Data? {
        if let data = pboard.data(forType: pasteboardType), !data.isEmpty, data.count <= maximumPayloadBytes {
            return data
        }
        return pboard.pasteboardItems?
            .compactMap { $0.data(forType: pasteboardType) }
            .first(where: { $0.count <= maximumPayloadBytes && !$0.isEmpty })
    }

    static func attributedString(
        resolving incoming: NSAttributedString,
        kinds: [TaggedTextKind],
        provider: (any TaggedTextProviding)?,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSAttributedString {
        let sanitized = incoming.strippingLinks()
        var document = document(from: sanitized)
        if let provider {
            document = resolvingTokens(in: document, kinds: kinds, provider: provider)
            document = resolvingTitles(in: document, kinds: kinds, provider: provider)
        }
        return attributedString(from: document, attributes: attributes)
    }

    static func resolvingTokens(
        in document: TaggedTextDocument,
        kinds: [TaggedTextKind],
        provider: any TaggedTextProviding
    ) -> TaggedTextDocument {
        guard !kinds.isEmpty else { return document }

        var runs: [TaggedTextDocument.Run] = []
        for run in document.runs {
            switch run {
            case .token:
                runs.append(run)
            case .text(let string):
                runs.append(contentsOf: tokenRuns(in: string, kinds: kinds, provider: provider))
            }
        }
        return TaggedTextDocument(runs: runs)
    }

    private static func attributedString(fromHTML data: Data?) -> NSAttributedString? {
        guard let data, !data.isEmpty, data.count <= maximumPayloadBytes else { return nil }
        return try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html],
            documentAttributes: nil
        )
    }

    private static func decodeHTMLString(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    private static func document(
        fromMarkedHTML html: String,
        kinds: [TaggedTextKind],
        provider: (any TaggedTextProviding)?
    ) -> TaggedTextDocument? {
        guard html.utf8.count <= maximumPayloadBytes,
              let regex = try? NSRegularExpression(
                pattern: #"<span[^>]*data-tagged-token="([^"]+)"[^>]*>(.*?)</span>"#,
                options: [.caseInsensitive, .dotMatchesLineSeparators]
              )
        else {
            return nil
        }

        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return nil }

        var runs: [TaggedTextDocument.Run] = []
        var cursor = 0

        func appendText(_ raw: String) {
            let text = visibleHTMLText(raw)
            guard !text.isEmpty else { return }
            runs.append(.text(text))
        }

        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            appendText(nsHTML.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))

            let payload = nsHTML.substring(with: match.range(at: 1))
            let visible = visibleHTMLText(nsHTML.substring(with: match.range(at: 2)))
            if let token = token(fromHTMLPayload: payload, kinds: kinds, provider: provider) {
                runs.append(.token(token))
            } else if !visible.isEmpty {
                runs.append(.text(visible))
            }

            cursor = NSMaxRange(match.range)
        }

        appendText(nsHTML.substring(from: cursor))
        return TaggedTextDocument(runs: runs)
    }

    private static func token(
        fromHTMLPayload payload: String,
        kinds: [TaggedTextKind],
        provider: (any TaggedTextProviding)?
    ) -> TaggedTextToken? {
        let marker = unescapeHTML(payload)
        if let provider, let token = TokenResolver.token(id: marker, kinds: kinds, provider: provider) {
            return token
        }

        guard let separator = marker.firstIndex(of: ":") else { return nil }
        let kindId = String(marker[..<separator])
        let value = String(marker[marker.index(after: separator)...])
        guard let kind = kinds.first(where: { $0.id == kindId }) else { return nil }
        if let provider, let resolved = TokenResolver.resolve(kind: kind, query: value, provider: provider, strict: false) {
            return resolved
        }
        return TaggedTextToken(kind: kind, value: value, title: value)
    }

    private static func visibleHTMLText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</p>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return unescapeHTML(text)
    }

    private static func escapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeHTMLAttribute(_ string: String) -> String {
        escapeHTML(string).replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func bestResolved(
        _ items: [NSAttributedString],
        preferredPlain: String?
    ) -> NSAttributedString {
        let scored = items.map { item in
            (item, document(from: item).tokens.count, item.length)
        }
        let maxTokens = scored.map(\.1).max() ?? 0
        let top = scored.filter { $0.1 == maxTokens }

        if let preferredPlain {
            let normalized = preferredPlain.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = top.first(where: {
                plainString(from: $0.0).trimmingCharacters(in: .whitespacesAndNewlines) == normalized
            }) {
                return match.0
            }
        }

        return top.max(by: { $0.2 < $1.2 })?.0 ?? items[0]
    }

    private static let handleCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "._-")
        return set
    }()

    private static func tokenRuns(
        in string: String,
        kinds: [TaggedTextKind],
        provider: any TaggedTextProviding
    ) -> [TaggedTextDocument.Run] {
        let nsString = string as NSString
        var runs: [TaggedTextDocument.Run] = []
        var buffer = ""
        var index = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(.text(buffer))
            buffer = ""
        }

        while index < nsString.length {
            if canStartToken(at: index, in: nsString) {
                let start = index
                let cursor = skipIgnorable(from: index, in: nsString)
                var matchedToken: TaggedTextToken?
                var matchedEnd = cursor

                for kind in kinds {
                    guard let triggerLength = matchTrigger(kind, at: cursor, in: nsString) else { continue }
                    var handleIndex = skipIgnorable(from: cursor + triggerLength, in: nsString)
                    let handleStart = handleIndex
                    while handleIndex < nsString.length {
                        guard let (composed, scalar) = scalar(at: handleIndex, in: nsString) else { break }
                        if CharacterSet.controlCharacters.contains(scalar) {
                            handleIndex = NSMaxRange(composed)
                            continue
                        }
                        if handleCharacters.contains(scalar) {
                            handleIndex = NSMaxRange(composed)
                            continue
                        }
                        break
                    }

                    let query = queryString(in: nsString, from: handleStart, to: handleIndex)
                    if let token = TokenResolver.resolve(kind: kind, query: query, provider: provider, strict: false) {
                        matchedToken = token
                        matchedEnd = handleIndex
                        break
                    }
                }

                if let matchedToken, matchedEnd > start {
                    flush()
                    runs.append(.token(matchedToken))
                    index = matchedEnd
                    continue
                }
            }

            let composed = nsString.rangeOfComposedCharacterSequence(at: index)
            buffer.append(nsString.substring(with: composed))
            index = NSMaxRange(composed)
        }

        flush()
        return runs
    }

    private static func resolvingTitles(
        in document: TaggedTextDocument,
        kinds: [TaggedTextKind],
        provider: any TaggedTextProviding
    ) -> TaggedTextDocument {
        var phrases: [(token: TaggedTextToken, title: String)] = []
        for kind in kinds {
            for token in provider.catalog(kind: kind) {
                let title = token.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard title.contains(" ") else { continue }
                phrases.append((token, title))
            }
        }
        phrases.sort { $0.title.count > $1.title.count }
        let uniqueTitles = Dictionary(grouping: phrases, by: { $0.title.lowercased() })
        phrases = uniqueTitles.values.compactMap { $0.count == 1 ? $0[0] : nil }
        phrases.sort { $0.title.count > $1.title.count }
        guard !phrases.isEmpty else { return document }

        var runs: [TaggedTextDocument.Run] = []
        for run in document.runs {
            switch run {
            case .token:
                runs.append(run)
            case .text(let string):
                runs.append(contentsOf: titleRuns(in: string, phrases: phrases))
            }
        }
        return TaggedTextDocument(runs: runs)
    }

    private static func titleRuns(
        in string: String,
        phrases: [(token: TaggedTextToken, title: String)]
    ) -> [TaggedTextDocument.Run] {
        let nsString = string as NSString
        var runs: [TaggedTextDocument.Run] = []
        var buffer = ""
        var index = 0

        func flush() {
            guard !buffer.isEmpty else { return }
            runs.append(.text(buffer))
            buffer = ""
        }

        while index < nsString.length {
            if canStartToken(at: index, in: nsString) {
                var matched = false
                for phrase in phrases {
                    let title = phrase.title as NSString
                    let length = title.length
                    guard index + length <= nsString.length else { continue }
                    let slice = nsString.substring(with: NSRange(location: index, length: length))
                    guard slice.caseInsensitiveCompare(phrase.title) == .orderedSame else { continue }
                    let end = index + length
                    guard end == nsString.length || isStop(at: end, in: nsString) else { continue }
                    flush()
                    runs.append(.token(phrase.token))
                    index = end
                    matched = true
                    break
                }
                if matched { continue }
            }

            let composed = nsString.rangeOfComposedCharacterSequence(at: index)
            buffer.append(nsString.substring(with: composed))
            index = NSMaxRange(composed)
        }

        flush()
        return runs
    }

    private static func canStartToken(at index: Int, in nsString: NSString) -> Bool {
        guard index > 0 else { return true }
        guard let (_, previous) = scalar(at: index - 1, in: nsString) else { return false }
        if previous.value == UInt32(NSTextAttachment.character) { return true }
        return CharacterSet.whitespacesAndNewlines.contains(previous)
            || CharacterSet.punctuationCharacters.contains(previous)
    }

    private static func isStop(at index: Int, in nsString: NSString) -> Bool {
        guard let (_, scalar) = scalar(at: index, in: nsString) else { return true }
        if scalar.value == UInt32(NSTextAttachment.character) { return true }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
            || CharacterSet.punctuationCharacters.contains(scalar)
    }

    private static func skipIgnorable(from index: Int, in nsString: NSString) -> Int {
        var cursor = index
        while cursor < nsString.length {
            guard let (composed, scalar) = scalar(at: cursor, in: nsString) else { break }
            if CharacterSet.controlCharacters.contains(scalar) {
                cursor = NSMaxRange(composed)
                continue
            }
            break
        }
        return cursor
    }

    private static func matchTrigger(_ kind: TaggedTextKind, at index: Int, in nsString: NSString) -> Int? {
        for trigger in kind.pasteTriggers {
            let triggerString = trigger as NSString
            let length = triggerString.length
            guard index + length <= nsString.length else { continue }
            let slice = nsString.substring(with: NSRange(location: index, length: length))
            if slice == trigger {
                return length
            }
        }
        return nil
    }

    private static func queryString(in nsString: NSString, from start: Int, to end: Int) -> String {
        guard end > start else { return "" }
        let raw = nsString.substring(with: NSRange(location: start, length: end - start))
        return String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    /// First scalar of the composed character sequence that contains `index`.
    private static func scalar(at index: Int, in nsString: NSString) -> (NSRange, UnicodeScalar)? {
        guard index >= 0, index < nsString.length else { return nil }
        let range = nsString.rangeOfComposedCharacterSequence(at: index)
        let substring = nsString.substring(with: range)
        guard let scalar = substring.unicodeScalars.first else { return nil }
        return (range, scalar)
    }

    static func pasteboardData(from document: TaggedTextDocument) -> Data? {
        let payload = PasteboardDocument(
            runs: document.runs.map { run in
                switch run {
                case .text(let string):
                    return PasteboardRun(type: .text, text: string, token: nil)
                case .token(let token):
                    return PasteboardRun(type: .token, text: nil, token: .init(token))
                }
            }
        )
        guard let data = try? JSONEncoder().encode(payload), data.count <= maximumPayloadBytes else {
            return nil
        }
        return data
    }

    static func document(fromPasteboardData data: Data, kinds: [TaggedTextKind], provider: (any TaggedTextProviding)? = nil) -> TaggedTextDocument? {
        guard data.count <= maximumPayloadBytes,
              let payload = try? JSONDecoder().decode(PasteboardDocument.self, from: data)
        else { return nil }
        let runs: [TaggedTextDocument.Run] = payload.runs.compactMap { run in
            switch run.type {
            case .text:
                guard let text = run.text else { return nil }
                return .text(text)
            case .token:
                guard let token = run.token else { return nil }
                return .token(token.makeToken(kinds: kinds, provider: provider))
            }
        }
        return TaggedTextDocument(runs: runs)
    }
}

private struct PasteboardDocument: Codable {
    var runs: [PasteboardRun]
}

private struct PasteboardRun: Codable {
    enum RunType: String, Codable {
        case text
        case token
    }

    var type: RunType
    var text: String?
    var token: PasteboardToken?
}

private struct PasteboardToken: Codable {
    var id: String?
    var kindId: String
    var trigger: String
    var systemImage: String
    var menuTitle: String
    var value: String
    var title: String
    var subtitle: String
    var detail: String

    init(_ token: TaggedTextToken) {
        id = token.id
        kindId = token.kind.id
        trigger = String(token.kind.trigger)
        systemImage = token.kind.systemImage
        menuTitle = token.kind.menuTitle
        value = token.value
        title = token.title
        subtitle = token.subtitle
        detail = token.detail
    }

    func makeToken(kinds: [TaggedTextKind], provider: (any TaggedTextProviding)?) -> TaggedTextToken {
        let kind = kinds.first(where: { $0.id == kindId }) ?? TaggedTextKind(
            id: kindId,
            trigger: trigger.first ?? "@",
            systemImage: systemImage,
            menuTitle: menuTitle
        )
        let resolvedID = id ?? "\(kindId):\(value.lowercased())"
        if let provider, let catalog = TokenResolver.token(id: resolvedID, kinds: kinds, provider: provider) {
            return catalog
        }
        return TaggedTextToken(id: resolvedID, kind: kind, value: value, title: title, subtitle: subtitle, detail: detail)
    }
}

private extension NSAttributedString {
    func strippingLinks() -> NSAttributedString {
        guard length > 0 else { return self }
        let mutable = NSMutableAttributedString(attributedString: self)
        let range = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(.link, range: range)
        mutable.removeAttribute(.underlineStyle, range: range)
        mutable.removeAttribute(.underlineColor, range: range)
        return mutable
    }
}
