import SwiftUI

/// Presentation for one kind of chip. Kept off the document model so equality
/// of `TaggedTextDocument` does not depend on tint.
public struct TaggedTextKindAppearance: Equatable, Sendable {
    public var fill: Color
    public var stroke: Color
    public var foreground: Color

    public init(tint: Color) {
        fill = tint.opacity(0.16)
        stroke = tint.opacity(0.4)
        foreground = tint
    }

    public init(fill: Color, stroke: Color, foreground: Color) {
        self.fill = fill
        self.stroke = stroke
        self.foreground = foreground
    }
}

/// Resolves chip colors from a kind identifier.
public struct TaggedTextStyle: Sendable {
    public var appearance: @Sendable (TokenKind) -> TaggedTextKindAppearance

    public init(appearance: @escaping @Sendable (TokenKind) -> TaggedTextKindAppearance) {
        self.appearance = appearance
    }

    public static let automatic = TaggedTextStyle { kind in
        switch kind.id {
        case "hashtag":
            return TaggedTextKindAppearance(tint: .indigo)
        default:
            return TaggedTextKindAppearance(tint: .accentColor)
        }
    }
}

private struct TaggedTextStyleKey: EnvironmentKey {
    static let defaultValue = TaggedTextStyle.automatic
}

public extension EnvironmentValues {
    var taggedTextStyle: TaggedTextStyle {
        get { self[TaggedTextStyleKey.self] }
        set { self[TaggedTextStyleKey.self] = newValue }
    }
}

public extension View {
    func taggedTextStyle(_ style: TaggedTextStyle) -> some View {
        environment(\.taggedTextStyle, style)
    }
}
