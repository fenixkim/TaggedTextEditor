import SwiftUI

/// Default detail popover. Replace it by passing `detail:` to `TaggedTextEditor`.
public struct TokenDetailView: View {
    public let token: TextToken

    public init(token: TextToken) {
        self.token = token
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(token.title, systemImage: token.kind.systemImage)
                .font(.headline)
            if !token.subtitle.isEmpty {
                Text(token.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !token.detail.isEmpty {
                Text(token.detail)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 260, alignment: .leading)
    }
}

/// Default suggestion popover. Replace it by passing `suggestions:` to `TaggedTextEditor`.
public struct TokenSuggestionListView: View {
    public let context: TokenSuggestionContext

    public init(context: TokenSuggestionContext) {
        self.context = context
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(context.kind.menuTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            if context.matches.isEmpty {
                Text(context.emptyText)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
            } else {
                ForEach(Array(context.matches.enumerated()), id: \.element.id) { index, match in
                    Button {
                        context.select(match)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: match.kind.systemImage)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(match.title)
                                    .fontWeight(.medium)
                                if !match.subtitle.isEmpty {
                                    Text(match.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            index == context.highlightedIndex
                                ? Color.accentColor.opacity(0.16)
                                : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8)
        .frame(width: 260)
    }
}

struct SuggestionPopoverRoot<Content: View>: View {
    @Bindable var state: TokenSuggestionState
    var emptyText: String
    var content: (TokenSuggestionContext) -> Content

    var body: some View {
        if let kind = state.kind {
            content(
                TokenSuggestionContext(
                    kind: kind,
                    query: state.query,
                    matches: state.matches,
                    highlightedIndex: state.highlightedIndex,
                    emptyText: emptyText,
                    select: { state.select($0) }
                )
            )
        }
    }
}

@MainActor
@Observable
final class TokenSuggestionState {
    var kind: TokenKind?
    var query = ""
    var highlightedIndex = 0
    var matches: [TextToken] = []
    var onSelect: ((TextToken) -> Void)?

    func update(kind: TokenKind, query: String, matches: [TextToken]) {
        if self.kind != kind || self.query != query {
            highlightedIndex = 0
        }
        self.kind = kind
        self.query = query
        self.matches = matches
    }

    func moveHighlight(_ step: Int) {
        guard !matches.isEmpty else { return }
        highlightedIndex = min(max(highlightedIndex + step, 0), matches.count - 1)
    }

    func selectHighlighted() -> Bool {
        guard matches.indices.contains(highlightedIndex) else { return false }
        select(matches[highlightedIndex])
        return true
    }

    func select(_ match: TextToken) {
        onSelect?(match)
    }
}
