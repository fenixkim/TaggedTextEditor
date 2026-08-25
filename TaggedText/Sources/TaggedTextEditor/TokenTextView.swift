import AppKit
import SwiftUI

@MainActor
protocol SuggestionKeyHandling: AnyObject {
    func handleSuggestionKey(_ event: NSEvent) -> Bool
}

/// TextKit 1 editor that owns chips, drafts, and internal copy/paste.
///
/// Create instances with `makeTextKit1View()`. A stock `NSTextView` on
/// macOS 26 is TextKit 2 and will not size `NSTextAttachmentCell` chips.
final class TokenTextView: NSTextView {
    var kinds: [TaggedTextKind] = []
    var tokenProvider: (any TaggedTextProviding)?
    var onDraftChange: ((TokenDraft?) -> Void)?
    var onTokenClick: ((TaggedTextToken, NSRect, NSView) -> Void)?
    var exactMatch: ((TaggedTextKind, String) -> TaggedTextToken?)?
    var tokenStyle = TaggedTextStyle.automatic
    private(set) var isApplyingProgrammaticChange = false
    /// Resolved editor face. `NSTextView.font` tracks the caret and shrinks
    /// back to the attachment's implicit size, so chips must not read that.
    private(set) var editorFont: NSFont = NSFont.preferredFont(forTextStyle: .body)

    private var appliedFontName: String?
    private var appliedFontSize: CGFloat?
    private var appliedColor: NSColor?
    private var appliedInset: CGFloat?
    private var appliedWritingDirection: NSWritingDirection = .natural
    private(set) var writingDirection: NSWritingDirection = .natural
    private var pendingTokenClick: (token: TaggedTextToken, rect: NSRect, start: NSPoint)?
    private let tokenClickSlop: CGFloat = 4

    var plainAttributes: [NSAttributedString.Key: Any] {
        [
            .font: editorFont,
            .foregroundColor: textColor ?? NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
    }

    private var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = writingDirection
        style.alignment = .natural
        return style
    }

    /// Builds an `NSTextView` on the TextKit 1 stack (storage + layout manager
    /// + container). `NSTextAttachmentCell` only lays out and draws on TK1;
    /// a default `NSTextView` on macOS 26 is TextKit 2 and leaves chips with
    /// empty bounds. When migrating to `NSTextAttachmentViewProvider`, keep
    /// this factory as the explicit TK1 opt-in until glyph occupancy, delete,
    /// and popover anchors match today's behavior.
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
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = false
        font = NSFont.preferredFont(forTextStyle: .body)
        editorFont = font ?? editorFont
        textColor = .labelColor
        insertionPointColor = .labelColor
        backgroundColor = .clear
        drawsBackground = false
        textContainerInset = NSSize(width: 10, height: 10)
        typingAttributes = plainAttributes
        focusRingType = .default
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: TaggedTextStrings.textEditor))
    }

    /// Applies the SwiftUI-resolved face to typing attributes and existing chips.
    func applyTypography(font: NSFont, color: NSColor, inset: CGFloat) {
        if appliedFontName == font.fontName,
           appliedFontSize == font.pointSize,
           appliedColor == color,
           appliedInset == inset {
            return
        }
        appliedFontName = font.fontName
        appliedFontSize = font.pointSize
        appliedColor = color
        appliedInset = inset
        editorFont = font
        self.font = font
        textColor = color
        insertionPointColor = color
        textContainerInset = NSSize(width: inset, height: inset)
        typingAttributes = plainAttributes
        reapplyPlainAttributesKeepingTokens()
        refreshAttachmentMetrics()
        needsDisplay = true
    }

    /// Mirrors SwiftUI `layoutDirection` onto paragraph style and UI direction.
    func applyWritingDirection(_ direction: NSWritingDirection) {
        if appliedWritingDirection == direction { return }
        appliedWritingDirection = direction
        writingDirection = direction
        baseWritingDirection = direction
        userInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        typingAttributes = plainAttributes
        reapplyPlainAttributesKeepingTokens()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func didChangeText() {
        super.didChangeText()
        typingAttributes = plainAttributes
        guard !isApplyingProgrammaticChange else { return }
        onDraftChange?(currentDraft())
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        if let coordinator = delegate as? any SuggestionKeyHandling, coordinator.handleSuggestionKey(event) {
            return
        }

        if event.characters == " ",
           let draft = currentDraft(),
           let token = exactMatch?(draft.kind, draft.query) {
            insertToken(token, replacing: draft.range)
            return
        }

        super.keyDown(with: event)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        var range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        range = rangeCoveringAttachments(in: range)
        super.insertText(insertString, replacementRange: range)
    }

    override func deleteBackward(_ sender: Any?) {
        expandSelectionForBackwardDelete()
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        expandSelectionForForwardDelete()
        super.deleteForward(sender)
    }

    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let hit = token(at: start) {
            pendingTokenClick = (hit.0, hit.1, start)
        } else {
            pendingTokenClick = nil
        }
        super.mouseDown(with: event)
        // NSTextView tracks until mouseUp inside super.mouseDown, so the
        // subclass never receives mouseUp for that gesture. Finish the click here.
        if finishPendingTokenClick(clickCount: event.clickCount) {
            pendingTokenClick = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        _ = finishPendingTokenClick(clickCount: event.clickCount)
        pendingTokenClick = nil
        super.mouseUp(with: event)
    }

    /// Opens the token popover only for a click that did not turn into a drag.
    /// Returns true when the pending gesture was consumed (click or drag).
    @discardableResult
    private func finishPendingTokenClick(clickCount: Int) -> Bool {
        guard clickCount == 1, let pending = pendingTokenClick else { return false }
        guard NSEvent.pressedMouseButtons & (1 << 0) == 0 else { return false }
        let end = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        pendingTokenClick = nil
        if hypot(end.x - pending.start.x, end.y - pending.start.y) > tokenClickSlop {
            return true
        }
        onTokenClick?(pending.token, pending.rect, self)
        return true
    }

    /// Open `@` / `#` query ending at the caret, scanning backward in logical order.
    func currentDraft() -> TokenDraft? {
        guard !hasMarkedText() else { return nil }
        let selected = selectedRange()
        guard selected.length == 0 else { return nil }

        let full = string
        let utf16 = full.utf16
        guard selected.location <= utf16.count,
              let caret = utf16.index(utf16.startIndex, offsetBy: selected.location, limitedBy: utf16.endIndex),
              let caretIndex = String.Index(caret, within: full)
        else { return nil }

        // Triggers are prefixes in logical order (`@alice`). Typing always
        // inserts before the caret, including in an RTL paragraph.
        var start = caretIndex
        while start > full.startIndex {
            let previous = full.index(before: start)
            if full[previous].isTokenDraftBoundary { break }
            start = previous
        }

        guard start < caretIndex else { return nil }
        let token = String(full[start..<caretIndex])
        let range = NSRange(start..<caretIndex, in: full)
        for kind in kinds where token.hasPrefix(kind.prefix) {
            return TokenDraft(kind: kind, query: String(token.dropFirst()), range: range)
        }
        return nil
    }

    func insertToken(_ token: TaggedTextToken, replacing range: NSRange) {
        let replacement = NSMutableAttributedString(attributedString: .token(token, font: editorFont))
        replacement.append(NSAttributedString(string: " ", attributes: plainAttributes))
        _ = replaceContent(in: range, with: replacement, plain: token.displayLabel + " ")
    }

    func replaceDocument(_ document: TaggedTextDocument, registerUndo: Bool) {
        let attributed = TaggedTextCodec.attributedString(from: document, attributes: plainAttributes)
        let selected = selectedRange()
        isApplyingProgrammaticChange = true
        defer { isApplyingProgrammaticChange = false }

        if registerUndo {
            let fullRange = NSRange(location: 0, length: textStorage?.length ?? 0)
            guard shouldChangeText(in: fullRange, replacementString: document.plainText) else { return }
            textStorage?.setAttributedString(attributed)
            didChangeText()
        } else {
            undoManager?.disableUndoRegistration()
            textStorage?.setAttributedString(attributed)
            undoManager?.enableUndoRegistration()
            typingAttributes = plainAttributes
        }

        let maxLength = attributed.length
        let location = min(selected.location, maxLength)
        let length = min(selected.length, max(0, maxLength - location))
        setSelectedRange(NSRange(location: location, length: length))
        refreshAttachmentMetrics()
    }

    func makeDocument() -> TaggedTextDocument {
        TaggedTextCodec.document(from: textStorage ?? NSTextStorage())
    }

    @discardableResult
    func replaceContent(in range: NSRange, with attributed: NSAttributedString, plain: String) -> Bool {
        let covering = rangeCoveringAttachments(in: range)
        guard shouldChangeText(in: covering, replacementString: plain) else { return false }
        textStorage?.replaceCharacters(in: covering, with: attributed)
        didChangeText()
        setSelectedRange(NSRange(location: covering.location + attributed.length, length: 0))
        return true
    }

    func rangeCoveringAttachments(in range: NSRange) -> NSRange {
        guard let storage = textStorage, storage.length > 0 else { return range }
        let nsString = string as NSString
        var start = max(0, min(range.location, storage.length))
        var end = max(start, min(NSMaxRange(range), storage.length))

        func attachmentRange(at index: Int) -> NSRange? {
            guard index >= 0, index < storage.length else { return nil }
            var effective = NSRange()
            guard storage.attribute(.attachment, at: index, effectiveRange: &effective) != nil else { return nil }
            return effective
        }

        if let attached = attachmentRange(at: start) {
            start = attached.location
        } else if start < nsString.length {
            start = nsString.rangeOfComposedCharacterSequence(at: start).location
        }

        if end > 0 {
            let probe = min(end, storage.length) - 1
            if let attached = attachmentRange(at: probe) {
                end = max(end, NSMaxRange(attached))
            } else {
                let composed = nsString.rangeOfComposedCharacterSequence(at: probe)
                end = max(end, NSMaxRange(composed))
            }
        }

        if end < storage.length, let attached = attachmentRange(at: end), attached.location < end {
            end = NSMaxRange(attached)
        }

        return NSRange(location: start, length: max(0, end - start))
    }

    func performTokenClick(from cell: TokenAttachmentCell) {
        guard let storage = textStorage else { return }
        var index = 0
        while index < storage.length {
            var effective = NSRange()
            if let attachment = storage.attribute(.attachment, at: index, effectiveRange: &effective) as? NSTextAttachment,
               attachment.attachmentCell === cell,
               let rect = rectInView(forCharacterRange: NSRange(location: index, length: max(1, effective.length))) {
                onTokenClick?(cell.token, rect, self)
                return
            }
            index = max(NSMaxRange(effective), index + 1)
        }
    }

    private func token(at point: NSPoint) -> (TaggedTextToken, NSRect)? {
        guard let storage = textStorage else { return nil }
        var index = 0
        while index < storage.length {
            var effective = NSRange()
            if let attachment = storage.attribute(.attachment, at: index, effectiveRange: &effective) as? NSTextAttachment,
               let cell = attachment.attachmentCell as? TokenAttachmentCell,
               let rect = rectInView(forCharacterRange: NSRange(location: index, length: max(1, effective.length))),
               rect.insetBy(dx: -2, dy: -2).contains(point) {
                return (cell.token, rect)
            }
            index = max(NSMaxRange(effective), index + 1)
        }
        return nil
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
        guard range.length > 0 else { return }
        _ = replaceContent(in: range, with: NSAttributedString(string: "", attributes: plainAttributes), plain: "")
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
            provider: tokenProvider,
            attributes: plainAttributes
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
        return pboard.writeObjects([TaggedTextCodec.pasteboardItem(from: document, attributes: plainAttributes)])
    }

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        guard let attributed = TaggedTextCodec.attributedString(
            fromPasteboard: pboard,
            kinds: kinds,
            provider: tokenProvider,
            attributes: plainAttributes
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
        replaceContent(in: selectedRange(), with: attributed, plain: TaggedTextCodec.plainString(from: attributed))
    }

    private func expandSelectionForBackwardDelete() {
        var range = selectedRange()
        if range.length == 0, range.location > 0 {
            let nsString = string as NSString
            let composed = nsString.rangeOfComposedCharacterSequence(at: range.location - 1)
            range = rangeCoveringAttachments(in: composed)
        } else {
            range = rangeCoveringAttachments(in: range)
        }
        setSelectedRange(range)
    }

    private func expandSelectionForForwardDelete() {
        var range = selectedRange()
        if range.length == 0, range.location < (textStorage?.length ?? 0) {
            let nsString = string as NSString
            let composed = nsString.rangeOfComposedCharacterSequence(at: range.location)
            range = rangeCoveringAttachments(in: composed)
        } else {
            range = rangeCoveringAttachments(in: range)
        }
        setSelectedRange(range)
    }

    private func reapplyPlainAttributesKeepingTokens() {
        guard let storage = textStorage, storage.length > 0 else { return }
        undoManager?.disableUndoRegistration()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length), options: []) { attributes, range, _ in
            if attributes[.attachment] == nil {
                storage.addAttributes(plainAttributes, range: range)
            }
        }
        layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        undoManager?.enableUndoRegistration()
    }

    /// TextKit caches `cellSize()` for attachments. Push the resolved face onto
    /// each chip and drop that cache so `.title` and control-size changes land.
    func refreshAttachmentMetrics() {
        guard let storage = textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        guard full.length > 0 else { return }

        storage.beginEditing()
        var index = 0
        while index < storage.length {
            var effective = NSRange()
            if let attachment = storage.attribute(.attachment, at: index, effectiveRange: &effective) as? NSTextAttachment,
               let cell = attachment.attachmentCell as? TokenAttachmentCell {
                cell.controlView = self
                cell.typographyFont = editorFont
                attachment.attachmentCell = cell
                storage.addAttribute(.attachment, value: attachment, range: effective)
            }
            index = max(NSMaxRange(effective), index + 1)
        }
        storage.endEditing()

        layoutManager?.invalidateGlyphs(forCharacterRange: full, changeInLength: 0, actualCharacterRange: nil)
        layoutManager?.invalidateLayout(forCharacterRange: full, actualCharacterRange: nil)
    }
}

extension Character {
    /// Whitespace, chips, and explicit BiDi marks end a `@` / `#` draft.
    var isTokenDraftBoundary: Bool {
        if self == "\u{FFFC}" { return true }
        if isWhitespace || isNewline { return true }
        return unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
                return true
            default:
                return false
            }
        }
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
