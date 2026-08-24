import AppKit
import SwiftUI

final class TokenAttachmentCell: NSTextAttachmentCell {
    let token: TextToken

    init(token: TextToken) {
        self.token = token
        super.init(textCell: token.displayLabel)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var chipFont: NSFont {
        let base = (controlView as? NSTextView)?.font ?? NSFont.preferredFont(forTextStyle: .body)
        return NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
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
        let minimumHeight = chipFont.boundingRectForFont.height + 6
        return NSSize(width: ceil(textSize.width) + 18, height: ceil(max(textSize.height + 6, minimumHeight)))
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
            NSAccessibilityCustomAction(name: String(localized: "Show Details")) { [weak self] in
                guard let self else { return false }
                (self.controlView as? TokenTextView)?.performTokenClick(from: self)
                return true
            }
        ]
    }
}

extension NSAttributedString {
    static func token(_ token: TextToken) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = TokenAttachmentCell(token: token)
        return NSAttributedString(attachment: attachment)
    }
}
