import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Localized copy that ships with the editor. Host apps can pass their own
/// `LocalizedStringResource` when they want different wording.
public enum TaggedTextStrings {
    public static let people = LocalizedStringResource("People", bundle: .taggedText)
    public static let topics = LocalizedStringResource("Topics", bundle: .taggedText)
    public static let noMatches = LocalizedStringResource("No Matches", bundle: .taggedText)
    public static let showDetails = LocalizedStringResource("Show Details", bundle: .taggedText)
    public static let textEditor = LocalizedStringResource("Text Editor", bundle: .taggedText)
}

extension Bundle {
    /// Package catalog when built via SPM; app catalog when sources are compiled in.
    static var taggedText: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }
}

extension LocalizedStringResource.BundleDescription {
    static var taggedText: Self {
        .atURL(Bundle.taggedText.bundleURL)
    }
}

/// A trigger that starts a token, such as `@` or `#`.
///
/// Visual tint lives in `TaggedTextStyle`, not on the model, so documents
/// compare by identity and content rather than by presentation.
public struct TaggedTextKind: Identifiable, Hashable, Sendable, Codable {
    public var id: String
    public var trigger: Character
    public var systemImage: String
    public var menuTitle: String

    public var prefix: String { String(trigger) }

    /// Characters that other apps may substitute for `trigger` when copying text.
    var pasteTriggers: [String] {
        switch trigger {
        case "@": return ["@", "＠", "﹫"]
        case "#": return ["#", "＃"]
        default: return [prefix]
        }
    }

    public init(
        id: String,
        trigger: Character,
        systemImage: String,
        menuTitle: String
    ) {
        self.id = id
        self.trigger = trigger
        self.systemImage = systemImage
        self.menuTitle = menuTitle
    }

    /// `@` people tokens. Pass `menuTitle` to override the localized default.
    public static func mention(menuTitle: LocalizedStringResource = TaggedTextStrings.people) -> TaggedTextKind {
        TaggedTextKind(id: "mention", trigger: "@", systemImage: "at", menuTitle: String(localized: menuTitle))
    }

    /// `#` topic tokens. Pass `menuTitle` to override the localized default.
    public static func hashtag(menuTitle: LocalizedStringResource = TaggedTextStrings.topics) -> TaggedTextKind {
        TaggedTextKind(id: "hashtag", trigger: "#", systemImage: "number", menuTitle: String(localized: menuTitle))
    }

    private enum CodingKeys: String, CodingKey {
        case id, trigger, systemImage, menuTitle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let triggerString = try container.decode(String.self, forKey: .trigger)
        guard let character = triggerString.first else {
            throw DecodingError.dataCorruptedError(
                forKey: .trigger,
                in: container,
                debugDescription: "Trigger must contain a character."
            )
        }
        trigger = character
        systemImage = try container.decode(String.self, forKey: .systemImage)
        menuTitle = try container.decode(String.self, forKey: .menuTitle)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(String(trigger), forKey: .trigger)
        try container.encode(systemImage, forKey: .systemImage)
        try container.encode(menuTitle, forKey: .menuTitle)
    }
}

/// A resolved token that can live inside the editor.
public struct TaggedTextToken: Identifiable, Hashable, Sendable, Codable {
    /// Stable identity. Two people can share the same handle (`value`) if their `id` differs.
    public var id: String
    public var kind: TaggedTextKind
    /// Visible handle, such as `alice.rivera`. Need not be unique.
    public var value: String
    public var title: String
    public var subtitle: String
    public var detail: String

    public var displayLabel: String { "\(kind.trigger)\(value)" }

    public init(
        id: String? = nil,
        kind: TaggedTextKind,
        value: String,
        title: String,
        subtitle: String = "",
        detail: String = ""
    ) {
        self.kind = kind
        self.value = value
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.id = id ?? "\(kind.id):\(value.lowercased())"
    }
}

/// Supplies tokens for a trigger. The host app owns the data.
///
/// `catalog` is the source of truth for paste and Space-to-chip matching.
/// `suggestions` feeds the typing popover and is cancelled when the query changes.
/// Homonyms that share a handle must have distinct `id` values; the editor
/// never auto-converts ambiguous plain text into a chip.
public protocol TaggedTextProviding: Sendable {
    /// Every token the host is willing to resolve for `kind`.
    func catalog(kind: TaggedTextKind) -> [TaggedTextToken]
    /// Matches for the current draft. Return quickly; a newer query cancels
    /// the in-flight task.
    func suggestions(kind: TaggedTextKind, query: String) async -> [TaggedTextToken]
}

public extension TaggedTextProviding {
    func suggestions(kind: TaggedTextKind, query: String) async -> [TaggedTextToken] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = catalog(kind: kind)
        guard !needle.isEmpty else { return pool }
        return pool.filter {
            $0.value.localizedStandardContains(needle) || $0.title.localizedStandardContains(needle)
        }
    }
}

enum TokenResolver {
    static func normalizedQuery(_ query: String) -> String {
        let withoutFormat = String.UnicodeScalarView(query.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        var text = String(withoutFormat)
        if text.hasPrefix("@") || text.hasPrefix("#") {
            text.removeFirst()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    static func match(_ query: String, in tokens: [TaggedTextToken], strict: Bool) -> TaggedTextToken? {
        let needle = normalizedQuery(query)
        guard !needle.isEmpty else { return nil }

        if let token = unique(tokens.filter { $0.value.caseInsensitiveCompare(needle) == .orderedSame }) {
            return token
        }

        if let token = unique(tokens.filter { $0.displayLabel.caseInsensitiveCompare(needle) == .orderedSame }) {
            return token
        }

        guard !strict else { return nil }

        if let token = unique(tokens.filter { $0.title.caseInsensitiveCompare(needle) == .orderedSame }) {
            return token
        }

        guard needle.count >= 2 else { return nil }
        return unique(tokens.filter { matchesLoosely($0, needle: needle) })
    }

    static func resolve(
        kind: TaggedTextKind,
        query: String,
        provider: any TaggedTextProviding,
        strict: Bool
    ) -> TaggedTextToken? {
        let pool = provider.catalog(kind: kind)
        return match(query, in: pool, strict: strict)
    }

    static func token(
        id: String,
        kinds: [TaggedTextKind],
        provider: any TaggedTextProviding
    ) -> TaggedTextToken? {
        for kind in kinds {
            if let token = provider.catalog(kind: kind).first(where: { $0.id == id }) {
                return token
            }
        }
        return nil
    }

    private static func unique(_ tokens: [TaggedTextToken]) -> TaggedTextToken? {
        tokens.count == 1 ? tokens[0] : nil
    }

    private static func matchesLoosely(_ token: TaggedTextToken, needle: String) -> Bool {
        if token.value.localizedStandardContains(needle) { return true }
        if token.title.localizedStandardContains(needle) { return true }

        let compactTitle = compactHandle(token.title)
        let compactNeedle = compactHandle(needle)
        return !compactNeedle.isEmpty
            && compactTitle.caseInsensitiveCompare(compactNeedle) == .orderedSame
    }

    private static func compactHandle(_ string: String) -> String {
        string.filter { !$0.isWhitespace && $0 != "." && $0 != "_" && $0 != "-" }
    }
}

/// Snapshot passed to a custom suggestion popover.
public struct TaggedTextSuggestionContext {
    public var kind: TaggedTextKind
    public var query: String
    public var matches: [TaggedTextToken]
    public var highlightedIndex: Int
    public var emptyText: LocalizedStringResource
    public var select: (TaggedTextToken) -> Void

    public init(
        kind: TaggedTextKind,
        query: String,
        matches: [TaggedTextToken],
        highlightedIndex: Int,
        emptyText: LocalizedStringResource,
        select: @escaping (TaggedTextToken) -> Void
    ) {
        self.kind = kind
        self.query = query
        self.matches = matches
        self.highlightedIndex = highlightedIndex
        self.emptyText = emptyText
        self.select = select
    }
}

public extension UTType {
    /// JSON of `TaggedTextDocument` for SwiftUI drag, drop, and Share.
    static let taggedText = UTType(exportedAs: "com.taggedtext.taggedtext", conformingTo: .json)
}

/// Portable representation of editor contents: plain runs plus tokens.
///
/// Use this type with `ShareLink`, `.draggable`, and `.dropDestination`.
/// That transfer uses `UTType.taggedText` (`com.taggedtext.taggedtext`).
/// Internal copy/paste uses a different pasteboard type,
/// `com.taggedtext.document`, so chips keep their `id` across homonyms.
public struct TaggedTextDocument: Equatable, Sendable, Codable, Transferable {
    public enum Run: Equatable, Sendable, Codable {
        case text(String)
        case token(TaggedTextToken)
    }

    public var runs: [Run]

    public init(runs: [Run] = []) {
        self.runs = runs
    }

    public var tokens: [TaggedTextToken] {
        runs.compactMap { run in
            if case .token(let token) = run { return token }
            return nil
        }
    }

    public var plainText: String {
        runs.map { run in
            switch run {
            case .text(let string):
                return string
            case .token(let token):
                return token.displayLabel
            }
        }.joined()
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .taggedText)
        ProxyRepresentation(exporting: \.plainText) { plainText in
            TaggedTextDocument(runs: [.text(plainText)])
        }
    }
}

struct TokenDraft: Equatable {
    let kind: TaggedTextKind
    let query: String
    let range: NSRange
}
