import AppKit
import SwiftUI

/// Drop-in SwiftUI editor for free text plus inline tokens.
///
/// The editor owns typing, chips, and popover placement. The host owns data
/// (`TokenProviding`) and can replace both popover UIs with SwiftUI views.
public struct TaggedTextEditor<SuggestionContent: View, DetailContent: View>: NSViewRepresentable {
    @Binding var document: TaggedTextDocument
    var kinds: [TokenKind]
    var provider: any TokenProviding
    var emptySuggestionsText: String
    var suggestionPopoverSize: CGSize
    var detailPopoverSize: CGSize
    var suggestionContent: (TokenSuggestionContext) -> SuggestionContent
    var detailContent: (TextToken) -> DetailContent

    public init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: any TokenProviding,
        emptySuggestionsText: String = "No matches",
        suggestionPopoverSize: CGSize = CGSize(width: 260, height: 220),
        detailPopoverSize: CGSize = CGSize(width: 260, height: 140),
        @ViewBuilder suggestions: @escaping (TokenSuggestionContext) -> SuggestionContent,
        @ViewBuilder detail: @escaping (TextToken) -> DetailContent
    ) {
        self._document = document
        self.kinds = kinds
        self.provider = provider
        self.emptySuggestionsText = emptySuggestionsText
        self.suggestionPopoverSize = suggestionPopoverSize
        self.detailPopoverSize = detailPopoverSize
        self.suggestionContent = suggestions
        self.detailContent = detail
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            document: $document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionPopoverSize: suggestionPopoverSize,
            detailPopoverSize: detailPopoverSize,
            suggestionContent: suggestionContent,
            detailContent: detailContent
        )
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.borderType = .bezelBorder
        scrollView.focusRingType = .exterior

        let textView = TokenTextView.makeTextKit1View()
        textView.kinds = kinds
        textView.delegate = context.coordinator
        textView.onDraftChange = { [weak coordinator = context.coordinator] draft in
            coordinator?.handleDraft(draft, in: textView)
        }
        textView.onTokenClick = { [weak coordinator = context.coordinator] token, rect, view in
            coordinator?.showDetail(for: token, relativeTo: rect, of: view)
        }
        textView.tokenProvider = provider
        textView.exactMatch = { [weak coordinator = context.coordinator] kind, query in
            coordinator?.exactMatch(kind: kind, query: query)
        }
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = NSView.AutoresizingMask.width
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.replaceDocument(document)

        context.coordinator.textView = textView
        context.coordinator.renderedDocument = document
        context.coordinator.installSuggestions()

        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.document = $document
        context.coordinator.kinds = kinds
        context.coordinator.provider = provider
        context.coordinator.emptySuggestionsText = emptySuggestionsText
        context.coordinator.suggestionPopoverSize = suggestionPopoverSize
        context.coordinator.detailPopoverSize = detailPopoverSize
        context.coordinator.suggestionContent = suggestionContent
        context.coordinator.detailContent = detailContent
        context.coordinator.textView?.kinds = kinds
        context.coordinator.textView?.tokenProvider = provider
        context.coordinator.refreshSuggestionRoot()

        if let textView = nsView.documentView as? NSTextView {
            textView.textContainer?.containerSize = NSSize(
                width: nsView.contentSize.width,
                height: .greatestFiniteMagnitude
            )
        }

        if context.coordinator.renderedDocument != document,
           let textView = context.coordinator.textView {
            textView.replaceDocument(document)
            context.coordinator.renderedDocument = document
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate, SuggestionKeyHandling {
        var document: Binding<TaggedTextDocument>
        var kinds: [TokenKind]
        var provider: any TokenProviding
        var emptySuggestionsText: String
        var suggestionPopoverSize: CGSize
        var detailPopoverSize: CGSize
        var suggestionContent: (TokenSuggestionContext) -> SuggestionContent
        var detailContent: (TextToken) -> DetailContent
        var renderedDocument = TaggedTextDocument()

        weak var textView: TokenTextView?
        let suggestionState = TokenSuggestionState()
        let suggestionPopover = NSPopover()
        let detailPopover = NSPopover()
        private var suggestionsController: NSHostingController<SuggestionPopoverRoot<SuggestionContent>>?
        private var currentDraft: TokenDraft?

        init(
            document: Binding<TaggedTextDocument>,
            kinds: [TokenKind],
            provider: any TokenProviding,
            emptySuggestionsText: String,
            suggestionPopoverSize: CGSize,
            detailPopoverSize: CGSize,
            suggestionContent: @escaping (TokenSuggestionContext) -> SuggestionContent,
            detailContent: @escaping (TextToken) -> DetailContent
        ) {
            self.document = document
            self.kinds = kinds
            self.provider = provider
            self.emptySuggestionsText = emptySuggestionsText
            self.suggestionPopoverSize = suggestionPopoverSize
            self.detailPopoverSize = detailPopoverSize
            self.suggestionContent = suggestionContent
            self.detailContent = detailContent
        }

        func installSuggestions() {
            suggestionState.onSelect = { [weak self] token in
                self?.insert(token)
            }

            let controller = NSHostingController(rootView: makeSuggestionRoot())
            suggestionsController = controller
            suggestionPopover.contentViewController = controller
            suggestionPopover.behavior = .transient
            suggestionPopover.animates = false
            suggestionPopover.contentSize = suggestionPopoverSize

            detailPopover.behavior = .transient
            detailPopover.animates = true
        }

        func refreshSuggestionRoot() {
            suggestionsController?.rootView = makeSuggestionRoot()
            suggestionPopover.contentSize = suggestionPopoverSize
        }

        private func makeSuggestionRoot() -> SuggestionPopoverRoot<SuggestionContent> {
            SuggestionPopoverRoot(
                state: suggestionState,
                emptyText: emptySuggestionsText,
                content: suggestionContent
            )
        }

        func handleDraft(_ draft: TokenDraft?, in textView: TokenTextView) {
            currentDraft = draft
            publishDocument(from: textView)

            guard let draft else {
                closeSuggestions()
                return
            }

            suggestionState.update(
                kind: draft.kind,
                query: draft.query,
                matches: provider.suggestions(kind: draft.kind, query: draft.query)
            )

            guard let rect = textView.rectInView(forCharacterRange: draft.range) else { return }
            suggestionPopover.showAbove(rect, of: textView)
        }

        func publishDocument(from textView: TokenTextView) {
            let next = textView.makeDocument()
            renderedDocument = next
            if document.wrappedValue != next {
                document.wrappedValue = next
            }
        }

        func closeSuggestions() {
            if suggestionPopover.isShown {
                suggestionPopover.performClose(nil)
            }
        }

        func showDetail(for token: TextToken, relativeTo rect: NSRect, of view: NSView) {
            closeSuggestions()
            detailPopover.contentViewController = NSHostingController(rootView: detailContent(token))
            detailPopover.contentSize = detailPopoverSize
            detailPopover.showAbove(rect, of: view)
        }

        func exactMatch(kind: TokenKind, query: String) -> TextToken? {
            TokenResolver.resolve(kind: kind, query: query, provider: provider, strict: true)
        }

        func insert(_ token: TextToken) {
            guard let textView, let draft = currentDraft ?? textView.currentDraft() else { return }
            textView.insertToken(token, replacing: draft.range)
            currentDraft = nil
            closeSuggestions()
        }

        func handleSuggestionKey(_ event: NSEvent) -> Bool {
            guard suggestionPopover.isShown else { return false }
            switch event.specialKey {
            case .upArrow:
                suggestionState.moveHighlight(-1)
                return true
            case .downArrow:
                suggestionState.moveHighlight(1)
                return true
            case .carriageReturn, .enter:
                return suggestionState.selectHighlighted()
            default:
                if event.charactersIgnoringModifiers == "\u{1B}" {
                    closeSuggestions()
                    currentDraft = nil
                    return true
                }
                return false
            }
        }
    }
}

public extension TaggedTextEditor where SuggestionContent == TokenSuggestionListView, DetailContent == TokenDetailView {
    init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: any TokenProviding,
        emptySuggestionsText: String = "No matches",
        suggestionPopoverSize: CGSize = CGSize(width: 260, height: 220),
        detailPopoverSize: CGSize = CGSize(width: 260, height: 140)
    ) {
        self.init(
            document: document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionPopoverSize: suggestionPopoverSize,
            detailPopoverSize: detailPopoverSize,
            suggestions: { TokenSuggestionListView(context: $0) },
            detail: { TokenDetailView(token: $0) }
        )
    }
}

public extension TaggedTextEditor where SuggestionContent == TokenSuggestionListView {
    init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: any TokenProviding,
        emptySuggestionsText: String = "No matches",
        suggestionPopoverSize: CGSize = CGSize(width: 260, height: 220),
        detailPopoverSize: CGSize = CGSize(width: 260, height: 140),
        @ViewBuilder detail: @escaping (TextToken) -> DetailContent
    ) {
        self.init(
            document: document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionPopoverSize: suggestionPopoverSize,
            detailPopoverSize: detailPopoverSize,
            suggestions: { TokenSuggestionListView(context: $0) },
            detail: detail
        )
    }
}

public extension TaggedTextEditor where DetailContent == TokenDetailView {
    init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: any TokenProviding,
        emptySuggestionsText: String = "No matches",
        suggestionPopoverSize: CGSize = CGSize(width: 260, height: 220),
        detailPopoverSize: CGSize = CGSize(width: 260, height: 140),
        @ViewBuilder suggestions: @escaping (TokenSuggestionContext) -> SuggestionContent
    ) {
        self.init(
            document: document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionPopoverSize: suggestionPopoverSize,
            detailPopoverSize: detailPopoverSize,
            suggestions: suggestions,
            detail: { TokenDetailView(token: $0) }
        )
    }
}
