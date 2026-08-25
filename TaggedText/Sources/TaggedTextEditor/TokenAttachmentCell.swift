import AppKit
import SwiftUI

/// Draws an inline token chip as a TextKit 1 attachment cell.
///
/// `NSTextAttachmentCell` is the reason the editor stays on TextKit 1: the
/// cell reports `cellSize()` into the glyph stream, so the chip is a real
/// character (U+FFFC) rather than an overlay. A TK2 `ViewProvider` would
/// replace this type, not sit beside it.
final class TokenAttachmentCell: NSTextAttachmentCell {
    let token: TaggedTextToken

    init(token: TaggedTextToken) {
        self.token = token
        super.init(textCell: token.displayLabel)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Face copied from the editor. `NSTextView.font` follows the caret and
    /// shrinks when the insertion point sits on an attachment.
    var typographyFont: NSFont?

    private var chipFont: NSFont {
        let base = typographyFont
            ?? (controlView as? TokenTextView)?.editorFont
            ?? NSFont.preferredFont(forTextStyle: .body)
        return TaggedTextAppKitBridge.emphasized(base)
    }

    private var appearance: TaggedTextKindAppearance {
        if let textView = controlView as? TokenTextView {
            return textView.tokenStyle.appearance(token.kind)
        }
        return TaggedTextStyle.automatic.appearance(token.kind)
    }

    private var label: NSAttributedString {
        NSAttributedString(
            string: token.displayLabel,
            attributes: [
                .font: chipFont,
                .foregroundColor: NSColor(appearance.foreground)
            ]
        )
    }

    override func cellSize() -> NSSize {
        let textSize = label.size()
        let horizontal = ceil(max(10, chipFont.pointSize * 0.9))
        let vertical = ceil(max(4, chipFont.pointSize * 0.35))
        return NSSize(
            width: ceil(textSize.width) + horizontal,
            height: ceil(max(textSize.height + vertical, chipFont.boundingRectForFont.height + vertical))
        )
    }

    override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: chipFont.descender - 3)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        if let appearance = controlView?.effectiveAppearance {
            appearance.performAsCurrentDrawingAppearance {
                drawChip(in: cellFrame)
            }
        } else {
            drawChip(in: cellFrame)
        }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {
        draw(withFrame: cellFrame, in: controlView)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) {
        draw(withFrame: cellFrame, in: controlView)
    }

    private func drawChip(in cellFrame: NSRect) {
        let capsule = NSBezierPath(
            roundedRect: cellFrame.insetBy(dx: 0.5, dy: 0.5),
            xRadius: cellFrame.height / 2,
            yRadius: cellFrame.height / 2
        )
        NSColor(appearance.fill).setFill()
        capsule.fill()
        NSColor(appearance.stroke).setStroke()
        capsule.lineWidth = 1
        capsule.stroke()

        let textSize = label.size()
        label.draw(at: NSPoint(
            x: cellFrame.midX - textSize.width / 2,
            y: cellFrame.midY - textSize.height / 2
        ))
    }

    override func wantsToTrackMouse() -> Bool { false }

    override func accessibilityLabel() -> String? {
        token.title
    }

    override func accessibilityRoleDescription() -> String? {
        token.kind.menuTitle
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: String(localized: TaggedTextStrings.showDetails)) { [weak self] in
                guard let self else { return false }
                (self.controlView as? TokenTextView)?.performTokenClick(from: self)
                return true
            }
        ]
    }
}

extension NSAttributedString {
    static func token(_ token: TaggedTextToken, font: NSFont? = nil) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let cell = TokenAttachmentCell(token: token)
        cell.typographyFont = font
        attachment.attachmentCell = cell
        return NSAttributedString(attachment: attachment)
    }
}
