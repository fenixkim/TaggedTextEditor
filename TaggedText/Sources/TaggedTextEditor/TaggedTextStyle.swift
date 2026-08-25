import AppKit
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
    public var appearance: @Sendable (TaggedTextKind) -> TaggedTextKindAppearance

    public init(appearance: @escaping @Sendable (TaggedTextKind) -> TaggedTextKindAppearance) {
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

private struct TaggedTextForegroundKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

/// Customizes the typing-suggestions popover, the same way `ButtonStyle`
/// customizes a button.
///
/// ```swift
/// struct CompactSuggestions: TaggedTextSuggestionStyle {
///     func makeBody(configuration: Configuration) -> some View {
///         TaggedTextSuggestionListView(context: configuration)
///     }
/// }
///
/// extension TaggedTextSuggestionStyle where Self == CompactSuggestions {
///     static var compact: CompactSuggestions { CompactSuggestions() }
/// }
///
/// TaggedTextEditor(...)
///     .taggedTextSuggestionStyle(.compact)
/// ```
public protocol TaggedTextSuggestionStyle {
    associatedtype Body: View
    typealias Configuration = TaggedTextSuggestionContext
    @ViewBuilder func makeBody(configuration: Self.Configuration) -> Self.Body
}

/// Customizes the chip-detail popover.
public protocol TaggedTextDetailStyle {
    associatedtype Body: View
    typealias Configuration = TaggedTextToken
    @ViewBuilder func makeBody(configuration: Self.Configuration) -> Self.Body
}

/// Built-in suggestions list. Use `.taggedTextSuggestionStyle(.automatic)`.
public struct DefaultTaggedTextSuggestionStyle: TaggedTextSuggestionStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        TaggedTextSuggestionListView(context: configuration)
    }
}

/// Built-in chip detail. Use `.taggedTextDetailStyle(.automatic)`.
public struct DefaultTaggedTextDetailStyle: TaggedTextDetailStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        TaggedTextDetailView(token: configuration)
    }
}

public extension TaggedTextSuggestionStyle where Self == DefaultTaggedTextSuggestionStyle {
    static var automatic: DefaultTaggedTextSuggestionStyle { DefaultTaggedTextSuggestionStyle() }
}

public extension TaggedTextDetailStyle where Self == DefaultTaggedTextDetailStyle {
    static var automatic: DefaultTaggedTextDetailStyle { DefaultTaggedTextDetailStyle() }
}

/// Type-erased suggestion style stored in the environment.
public struct AnyTaggedTextSuggestionStyle: TaggedTextSuggestionStyle {
    private let _makeBody: (Configuration) -> AnyView

    public init<S: TaggedTextSuggestionStyle>(_ style: S) {
        _makeBody = { AnyView(style.makeBody(configuration: $0)) }
    }

    public func makeBody(configuration: Configuration) -> AnyView {
        _makeBody(configuration)
    }
}

/// Type-erased detail style stored in the environment.
public struct AnyTaggedTextDetailStyle: TaggedTextDetailStyle {
    private let _makeBody: (Configuration) -> AnyView

    public init<S: TaggedTextDetailStyle>(_ style: S) {
        _makeBody = { AnyView(style.makeBody(configuration: $0)) }
    }

    public func makeBody(configuration: Configuration) -> AnyView {
        _makeBody(configuration)
    }
}

struct ClosureTaggedTextSuggestionStyle<Content: View>: TaggedTextSuggestionStyle {
    let content: (Configuration) -> Content

    func makeBody(configuration: Configuration) -> Content {
        content(configuration)
    }
}

struct ClosureTaggedTextDetailStyle<Content: View>: TaggedTextDetailStyle {
    let content: (Configuration) -> Content

    func makeBody(configuration: Configuration) -> Content {
        content(configuration)
    }
}

private struct TaggedTextSuggestionStyleKey: EnvironmentKey {
    static let defaultValue = AnyTaggedTextSuggestionStyle(.automatic)
}

private struct TaggedTextDetailStyleKey: EnvironmentKey {
    static let defaultValue = AnyTaggedTextDetailStyle(.automatic)
}

public extension EnvironmentValues {
    var taggedTextStyle: TaggedTextStyle {
        get { self[TaggedTextStyleKey.self] }
        set { self[TaggedTextStyleKey.self] = newValue }
    }

    var taggedTextForeground: Color? {
        get { self[TaggedTextForegroundKey.self] }
        set { self[TaggedTextForegroundKey.self] = newValue }
    }

    var taggedTextSuggestionStyle: AnyTaggedTextSuggestionStyle {
        get { self[TaggedTextSuggestionStyleKey.self] }
        set { self[TaggedTextSuggestionStyleKey.self] = newValue }
    }

    var taggedTextDetailStyle: AnyTaggedTextDetailStyle {
        get { self[TaggedTextDetailStyleKey.self] }
        set { self[TaggedTextDetailStyleKey.self] = newValue }
    }
}

public extension View {
    /// Sets chip fill, stroke, and label colors by kind.
    func taggedTextStyle(_ style: TaggedTextStyle) -> some View {
        environment(\.taggedTextStyle, style)
    }

    /// Overrides the editor body color. Chips still use `taggedTextStyle`.
    func taggedTextForeground(_ color: Color) -> some View {
        environment(\.taggedTextForeground, color)
    }

    /// Replaces the typing-suggestions popover, like `buttonStyle(_:)`.
    func taggedTextSuggestionStyle<S: TaggedTextSuggestionStyle>(_ style: S) -> some View {
        environment(\.taggedTextSuggestionStyle, AnyTaggedTextSuggestionStyle(style))
    }

    /// Inline suggestion popover without declaring a style type.
    func taggedTextSuggestionStyle(
        @ViewBuilder content: @escaping (TaggedTextSuggestionContext) -> some View
    ) -> some View {
        taggedTextSuggestionStyle(ClosureTaggedTextSuggestionStyle(content: content))
    }

    /// Replaces the chip-detail popover.
    func taggedTextDetailStyle<S: TaggedTextDetailStyle>(_ style: S) -> some View {
        environment(\.taggedTextDetailStyle, AnyTaggedTextDetailStyle(style))
    }

    /// Inline chip-detail popover without declaring a style type.
    func taggedTextDetailStyle(
        @ViewBuilder content: @escaping (TaggedTextToken) -> some View
    ) -> some View {
        taggedTextDetailStyle(ClosureTaggedTextDetailStyle(content: content))
    }
}

enum TaggedTextAppKitBridge {
    static func font(
        _ font: Font?,
        controlSize: ControlSize,
        context: Font.Context,
        design: Font.Design? = nil,
        weight: Font.Weight? = nil,
        width: Font.Width? = nil
    ) -> NSFont {
        let controlPointSize = pointSize(for: controlSize)
        let native = (font ?? .body).resolve(in: context).ctFont as NSFont
        let scale = controlPointSize / NSFont.systemFontSize
        let sized: NSFont
        if abs(scale - 1) > 0.01 {
            sized = NSFont(descriptor: native.fontDescriptor, size: floor(native.pointSize * scale * 2) / 2) ?? native
        } else {
            sized = native
        }
        return applying(sized, design: design, weight: weight, width: width)
    }

    static func applying(
        _ font: NSFont,
        design: Font.Design?,
        weight: Font.Weight?,
        width: Font.Width?
    ) -> NSFont {
        var descriptor = font.fontDescriptor
        if let design, let designed = descriptor.withDesign(systemDesign(design)) {
            descriptor = designed
        }

        var traits: [NSFontDescriptor.TraitKey: Any] = [:]
        if let existing = descriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any] {
            traits = existing
        }
        if let weight {
            traits[.weight] = nsWeight(weight)
        }
        if let width {
            traits[.width] = nsWidth(width)
        }
        if !traits.isEmpty {
            descriptor = descriptor.addingAttributes([.traits: traits])
        }
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    static func emphasized(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
    }

    private static func systemDesign(_ design: Font.Design) -> NSFontDescriptor.SystemDesign {
        switch design {
        case .serif: return .serif
        case .rounded: return .rounded
        case .monospaced: return .monospaced
        default: return .default
        }
    }

    private static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }

    private static func nsWidth(_ width: Font.Width) -> CGFloat {
        switch width {
        case .compressed: return -0.3
        case .condensed: return -0.2
        case .expanded: return 0.2
        default: return 0
        }
    }

    static func foregroundColor(_ color: Color?) -> NSColor {
        if let color { return NSColor(color) }
        return .labelColor
    }

    static func writingDirection(for layoutDirection: LayoutDirection) -> NSWritingDirection {
        layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    static func inset(for controlSize: ControlSize) -> CGFloat {
        switch controlSize {
        case .mini: return 6
        case .small: return 8
        case .large: return 14
        case .extraLarge: return 16
        default: return 10
        }
    }

    /// AppKit maps `.large` to the same 13 pt as `.regular`. SwiftUI `TextField`
    /// still looks bigger, so the editor uses an explicit scale.
    static func pointSize(for controlSize: ControlSize) -> CGFloat {
        switch controlSize {
        case .mini:
            return NSFont.systemFontSize(for: .mini)
        case .small:
            return NSFont.systemFontSize(for: .small)
        case .large:
            return NSFont.systemFontSize + 3
        case .extraLarge:
            return NSFont.systemFontSize + 5
        default:
            return NSFont.systemFontSize
        }
    }
}
