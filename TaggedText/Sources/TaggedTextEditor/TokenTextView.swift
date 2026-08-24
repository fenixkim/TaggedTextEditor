import AppKit

@MainActor
protocol SuggestionKeyHandling: AnyObject {
    func handleSuggestionKey(_ event: NSEvent) -> Bool
}

final class TokenTextView: NSTextView {
    var kinds: [TokenKind] = []
    var tokenProvider: (any TokenProviding)?
    var onDraftChange: ((TokenDraft?) -> Void)?
    var onTokenClick: ((TextToken, NSRect, NSView) -> Void)?
    var exactMatch: ((TokenKind, String) -> TextToken?)?

    static var plainAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.preferredFont(forTextStyle: .body),
            .foregroundColor: NSColor.labelColor
        ]
    }

    static func makeTextKit1View() -> TokenTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(containerSize: .zero)
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        return TokenTextView(frame: .zero, textContainer: container)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        allowsUndo = true
        isRichText = true
        usesFontPanel = false
        usesRuler = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = false
        font = NSFont.preferredFont(forTextStyle: .body)
        textColor = .labelColor
        insertionPointColor = .labelColor
        backgroundColor = .textBackgroundColor
        drawsBackground = true
        textContainerInset = NSSize(width: 10, height: 10)
        typingAttributes = Self.plainAttributes
    }

    override func didChangeText() {
        super.didChangeText()
        typingAttributes = Self.plainAttributes
        onDraftChange?(currentDraft())
    }

    override func keyDown(with event: NSEvent) {
        if let coordinator = delegate as? any SuggestionKeyHandling, coordinator.handleSuggestionKey(event) {
            return
        }

        if let draft = currentDraft(),
           event.characters == " ",
           let token = exactMatch?(draft.kind, draft.query) {
            insertToken(token, replacing: draft.range)
            return
        }

        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let (token, rect) = token(at: point) {
            onTokenClick?(token, rect, self)
            return
        }
        super.mouseDown(with: event)
    }

    func currentDraft() -> TokenDraft? {
        let selected = selectedRange()
        guard selected.length == 0 else { return nil }

        let nsString = string as NSString
        let location = selected.location
        guard location <= nsString.length else { return nil }

        var start = location
        while start > 0 {
            let character = nsString.character(at: start - 1)
            if character == unichar(NSTextAttachment.character) { break }
            if let scalar = UnicodeScalar(UInt32(character)), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                break
            }
            start -= 1
        }

        guard start < location else { return nil }
        let range = NSRange(location: start, length: location - start)
        let token = nsString.substring(with: range)
        for kind in kinds where token.hasPrefix(kind.prefix) {
            return TokenDraft(kind: kind, query: String(token.dropFirst()), range: range)
        }
        return nil
    }

    func insertToken(_ token: TextToken, replacing range: NSRange) {
        let replacement = NSMutableAttributedString(attributedString: .token(token))
        replacement.append(NSAttributedString(string: " ", attributes: Self.plainAttributes))

        if shouldChangeText(in: range, replacementString: token.displayLabel) {
            textStorage?.replaceCharacters(in: range, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: range.location + 2, length: 0))
        }
        onDraftChange?(nil)
    }

    func replaceDocument(_ document: TaggedTextDocument) {
        textStorage?.setAttributedString(TaggedTextCodec.attributedString(from: document))
        typingAttributes = Self.plainAttributes
    }

    func makeDocument() -> TaggedTextDocument {
        TaggedTextCodec.document(from: textStorage ?? NSTextStorage())
    }

    private func token(at point: NSPoint) -> (TextToken, NSRect)? {
        guard let layoutManager, let textContainer else { return nil }

        let containerPoint = NSPoint(
            x: point.x - textContainerOrigin.x,
            y: point.y - textContainerOrigin.y
        )
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard characterIndex < (textStorage?.length ?? 0) else { return nil }

        var effective = NSRange()
        guard let attachment = textStorage?.attribute(.attachment, at: characterIndex, effectiveRange: &effective) as? NSTextAttachment,
              let cell = attachment.attachmentCell as? TokenAttachmentCell,
              let rect = rectInView(forCharacterRange: NSRange(location: characterIndex, length: 1)),
              rect.insetBy(dx: -2, dy: -2).contains(point)
        else {
            return nil
        }
        return (cell.token, rect)
    }

    func rectInView(forCharacterRange range: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer, range.length > 0 else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    override func copy(_ sender: Any?) {
        _ = writeDocumentToPasteboard(.general)
    }

    override func cut(_ sender: Any?) {
        let range = selectedRange()
        copy(sender)
        guard range.length > 0, shouldChangeText(in: range, replacementString: "") else { return }
        textStorage?.deleteCharacters(in: range)
        didChangeText()
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: .general)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard let string = NSPasteboard.general.string(forType: .string) else {
            super.pasteAsPlainText(sender)
            return
        }
        let attributed = TaggedTextCodec.attributedString(
            resolving: NSAttributedString(string: string),
            kinds: kinds,
            provider: tokenProvider
        )
        _ = insertAttributedContent(attributed)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [TaggedTextCodec.pasteboardType, .string, .rtf, .html]
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [TaggedTextCodec.pasteboardType, .html, .rtf, .rtfd, .string]
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var types = super.acceptableDragTypes
        if !types.contains(TaggedTextCodec.pasteboardType) {
            types.insert(TaggedTextCodec.pasteboardType, at: 0)
        }
        return types
    }

    override func preferredPasteboardType(
        from availableTypes: [NSPasteboard.PasteboardType],
        restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?
    ) -> NSPasteboard.PasteboardType? {
        let allowed = allowedTypes.map(Set.init)
        func isAllowed(_ type: NSPasteboard.PasteboardType) -> Bool {
            availableTypes.contains(type) && (allowed?.contains(type) ?? true)
        }

        if isAllowed(TaggedTextCodec.pasteboardType) { return TaggedTextCodec.pasteboardType }
        if isAllowed(.html) { return .html }
        if isAllowed(.string) { return .string }
        if isAllowed(.rtf) { return .rtf }
        if isAllowed(.rtfd) { return .rtfd }
        return super.preferredPasteboardType(from: availableTypes, restrictedToTypesFrom: allowedTypes)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        writeDocumentToPasteboard(pboard)
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        writeDocumentToPasteboard(pboard)
    }

    private func writeDocumentToPasteboard(_ pboard: NSPasteboard) -> Bool {
        let selection = selectedContent
        guard selection.length > 0 else { return false }
        let document = TaggedTextCodec.document(from: selection)
        pboard.clearContents()
        return pboard.writeObjects([TaggedTextCodec.pasteboardItem(from: document)])
    }

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        guard let attributed = TaggedTextCodec.attributedString(
            fromPasteboard: pboard,
            kinds: kinds,
            provider: tokenProvider
        ) else {
            return false
        }
        return insertAttributedContent(attributed)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        readSelection(from: pboard)
    }

    private var selectedContent: NSAttributedString {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else {
            return NSAttributedString()
        }
        return storage.attributedSubstring(from: range)
    }

    private func insertAttributedContent(_ attributed: NSAttributedString) -> Bool {
        let range = selectedRange()
        let replacement = TaggedTextCodec.plainString(from: attributed)
        guard shouldChangeText(in: range, replacementString: replacement) else { return false }
        textStorage?.replaceCharacters(in: range, with: attributed)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + attributed.length, length: 0))
        return true
    }
}

extension NSPopover {
    /// NSPopover edge math assumes an unflipped ancestor. NSTextView is flipped,
    /// so positioning against the text view itself shifts the popover vertically.
    func showAbove(_ rect: NSRect, of view: NSView) {
        guard let contentView = view.window?.contentView else {
            show(relativeTo: rect, of: view, preferredEdge: view.isFlipped ? .minY : .maxY)
            return
        }
        let windowRect = view.convert(rect, to: contentView)
        show(relativeTo: windowRect, of: contentView, preferredEdge: .maxY)
    }
}
