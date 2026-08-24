import Foundation

/// A trigger that starts a token, such as `@` or `#`.
///
/// Visual tint lives in `TaggedTextStyle`, not on the model, so documents
/// compare by identity and content rather than by presentation.
public struct TokenKind: Identifiable, Hashable, Sendable, Codable {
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

    public static func mention(menuTitle: String = String(localized: "People")) -> TokenKind {
        TokenKind(id: "mention", trigger: "@", systemImage: "at", menuTitle: menuTitle)
    }

    public static func hashtag(menuTitle: String = String(localized: "Topics")) -> TokenKind {
        TokenKind(id: "hashtag", trigger: "#", systemImage: "number", menuTitle: menuTitle)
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
public struct TextToken: Identifiable, Hashable, Sendable, Codable {
    /// Stable identity. Two people can share the same handle (`value`) if their `id` differs.
    public var id: String
    public var kind: TokenKind
    /// Visible handle, such as `alice.rivera`. Need not be unique.
    public var value: String
    public var title: String
    public var subtitle: String
    public var detail: String

    public var displayLabel: String { "\(kind.trigger)\(value)" }

    public init(
        id: String? = nil,
        kind: TokenKind,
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

/// Supplies suggestions for a trigger and query. The host app owns the data.
/// An empty query should return the full catalog so paste can restore chips.
public protocol TokenProviding: Sendable {
    func suggestions(kind: TokenKind, query: String) -> [TextToken]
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

    static func match(_ query: String, in tokens: [TextToken], strict: Bool) -> TextToken? {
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
        kind: TokenKind,
        query: String,
        provider: any TokenProviding,
        strict: Bool
    ) -> TextToken? {
        let needle = normalizedQuery(query)
        let pool = provider.suggestions(kind: kind, query: "")
        if let token = match(query, in: pool, strict: strict) { return token }
        return match(query, in: provider.suggestions(kind: kind, query: needle), strict: strict)
    }

    static func token(
        id: String,
        kinds: [TokenKind],
        provider: any TokenProviding
    ) -> TextToken? {
        for kind in kinds {
            if let token = provider.suggestions(kind: kind, query: "").first(where: { $0.id == id }) {
                return token
            }
        }
        return nil
    }

    private static func unique(_ tokens: [TextToken]) -> TextToken? {
        tokens.count == 1 ? tokens[0] : nil
    }

    private static func matchesLoosely(_ token: TextToken, needle: String) -> Bool {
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
public struct TokenSuggestionContext {
    public var kind: TokenKind
    public var query: String
    public var matches: [TextToken]
    public var highlightedIndex: Int
    public var emptyText: String
    public var select: (TextToken) -> Void

    public init(
        kind: TokenKind,
        query: String,
        matches: [TextToken],
        highlightedIndex: Int,
        emptyText: String,
        select: @escaping (TextToken) -> Void
    ) {
        self.kind = kind
        self.query = query
        self.matches = matches
        self.highlightedIndex = highlightedIndex
        self.emptyText = emptyText
        self.select = select
    }
}

/// Portable representation of editor contents: plain runs plus tokens.
public struct TaggedTextDocument: Equatable, Sendable, Codable {
    public enum Run: Equatable, Sendable, Codable {
        case text(String)
        case token(TextToken)
    }

    public var runs: [Run]

    public init(runs: [Run] = []) {
        self.runs = runs
    }

    public var tokens: [TextToken] {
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
}

struct TokenDraft: Equatable {
    let kind: TokenKind
    let query: String
    let range: NSRange
}
