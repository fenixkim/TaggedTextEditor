import AppKit
import SwiftUI

/// Drop-in SwiftUI editor for free text plus inline tokens.
///
/// Reads `isEnabled`, `isFocused`, and `controlSize` from the environment the
/// same way `TextField` does. AppKit types stay internal to the representable.
public struct TaggedTextEditor<Provider: TokenProviding>: View {
    @Binding private var document: TaggedTextDocument
    private var kinds: [TokenKind]
    private var provider: Provider
    private var emptySuggestionsText: String
    private var suggestionContent: (TokenSuggestionContext) -> AnyView
    private var detailContent: (TextToken) -> AnyView

    @Environment(\.isEnabled) private var isEnabled

    /// Default suggestion and detail popovers.
    public init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: Provider,
        emptySuggestionsText: String = String(localized: "No Matches")
    ) {
        self.init(
            document: document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestions: { TokenSuggestionListView(context: $0) },
            detail: { TokenDetailView(token: $0) }
        )
    }

    public init(
        document: Binding<TaggedTextDocument>,
        kinds: [TokenKind],
        provider: Provider,
        emptySuggestionsText: String = String(localized: "No Matches"),
        @ViewBuilder suggestions: @escaping (TokenSuggestionContext) -> some View,
        @ViewBuilder detail: @escaping (TextToken) -> some View
    ) {
        self._document = document
        self.kinds = kinds
        self.provider = provider
        self.emptySuggestionsText = emptySuggestionsText
        self.suggestionContent = { AnyView(suggestions($0)) }
        self.detailContent = { AnyView(detail($0)) }
    }

    public var body: some View {
        Representable(
            document: $document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionContent: suggestionContent,
            detailContent: detailContent
        )
        .focusable(isEnabled)
    }
}

private struct Representable<Provider: TokenProviding>: NSViewRepresentable {
    @Binding var document: TaggedTextDocument
    var kinds: [TokenKind]
    var provider: Provider
    var emptySuggestionsText: String
    var suggestionContent: (TokenSuggestionContext) -> AnyView
    var detailContent: (TextToken) -> AnyView

    func makeCoordinator() -> Coordinator {
        Coordinator(
            document: $document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionContent: suggestionContent,
            detailContent: detailContent
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .default
        scrollView.autohidesScrollers = true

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
        applyEnvironment(context.environment, to: textView, coordinator: context.coordinator)
        textView.replaceDocument(document, registerUndo: false)

        context.coordinator.textView = textView
        context.coordinator.renderedDocument = document
        context.coordinator.installSuggestions()
        context.coordinator.observeScrolling(in: scrollView)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.document = $document
        context.coordinator.kinds = kinds
        context.coordinator.provider = provider
        context.coordinator.emptySuggestionsText = emptySuggestionsText
        context.coordinator.suggestionContent = suggestionContent
        context.coordinator.detailContent = detailContent
        context.coordinator.textView?.kinds = kinds
        context.coordinator.textView?.tokenProvider = provider

        if let textView = nsView.documentView as? TokenTextView {
            applyEnvironment(context.environment, to: textView, coordinator: context.coordinator)
            textView.textContainer?.containerSize = NSSize(
                width: nsView.contentSize.width,
                height: .greatestFiniteMagnitude
            )
        }

        if context.coordinator.renderedDocument != document,
           let textView = context.coordinator.textView {
            textView.replaceDocument(document, registerUndo: false)
            context.coordinator.renderedDocument = document
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.tearDown()
        nsView.documentView = nil
    }

    private func applyEnvironment(_ environment: EnvironmentValues, to textView: TokenTextView, coordinator: Coordinator) {
        let enabled = environment.isEnabled
        let focused = environment.isFocused
        textView.tokenStyle = environment.taggedTextStyle
        textView.applyMetrics(environment.controlSize)
        textView.isEditable = enabled
        textView.isSelectable = true

        if !enabled {
            coordinator.closeSuggestions()
            coordinator.closeDetail()
        }

        guard let window = textView.window else {
            coordinator.hadSwiftUIFocus = focused
            return
        }

        if !enabled, window.firstResponder === textView {
            window.makeFirstResponder(window)
        } else if focused, enabled, window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        } else if !focused, coordinator.hadSwiftUIFocus, window.firstResponder === textView {
            window.makeFirstResponder(window)
        }
        coordinator.hadSwiftUIFocus = focused
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, SuggestionKeyHandling {
        var document: Binding<TaggedTextDocument>
        var kinds: [TokenKind]
        var provider: any TokenProviding
        var emptySuggestionsText: String
        var suggestionContent: (TokenSuggestionContext) -> AnyView
        var detailContent: (TextToken) -> AnyView
        var renderedDocument = TaggedTextDocument()
        var hadSwiftUIFocus = false

        weak var textView: TokenTextView?
        let suggestionState = TokenSuggestionState()
        let suggestionPopover = NSPopover()
        let detailPopover = NSPopover()
        private var suggestionsController: NSHostingController<SuggestionPopoverRoot<AnyView>>?
        private var detailController: NSHostingController<AnyView>?
        private var currentDraft: TokenDraft?
        private var suggestionTask: Task<Void, Never>?
        private var boundsObserver: NSObjectProtocol?

        init(
            document: Binding<TaggedTextDocument>,
            kinds: [TokenKind],
            provider: any TokenProviding,
            emptySuggestionsText: String,
            suggestionContent: @escaping (TokenSuggestionContext) -> AnyView,
            detailContent: @escaping (TextToken) -> AnyView
        ) {
            self.document = document
            self.kinds = kinds
            self.provider = provider
            self.emptySuggestionsText = emptySuggestionsText
            self.suggestionContent = suggestionContent
            self.detailContent = detailContent
        }

        func installSuggestions() {
            suggestionState.onSelect = { [weak self] token in
                self?.insert(token)
            }

            let controller = NSHostingController(rootView: makeSuggestionRoot())
            controller.sizingOptions = .preferredContentSize
            suggestionsController = controller
            suggestionPopover.contentViewController = controller
            suggestionPopover.behavior = .transient
            suggestionPopover.animates = false

            let detail = NSHostingController(rootView: AnyView(EmptyView()))
            detail.sizingOptions = .preferredContentSize
            detailController = detail
            detailPopover.contentViewController = detail
            detailPopover.behavior = .transient
            detailPopover.animates = true
        }

        func observeScrolling(in scrollView: NSScrollView) {
            let clip = scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reanchorPopovers()
                }
            }
        }

        func tearDown() {
            suggestionTask?.cancel()
            closeSuggestions()
            closeDetail()
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            textView?.undoManager?.removeAllActions()
            textView?.delegate = nil
            textView = nil
        }

        private func makeSuggestionRoot() -> SuggestionPopoverRoot<AnyView> {
            SuggestionPopoverRoot(
                state: suggestionState,
                emptyText: emptySuggestionsText,
                content: suggestionContent
            )
        }

        func handleDraft(_ draft: TokenDraft?, in textView: TokenTextView) {
            currentDraft = draft
            suggestionTask?.cancel()
            guard textView.isEditable, !textView.hasMarkedText() else {
                closeSuggestions()
                return
            }
            guard let draft else {
                closeSuggestions()
                return
            }

            suggestionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, !Task.isCancelled else { return }
                guard self.currentDraft?.query == draft.query, self.currentDraft?.kind == draft.kind else { return }
                let matches = self.provider.suggestions(kind: draft.kind, query: draft.query)
                self.suggestionState.update(kind: draft.kind, query: draft.query, matches: matches)
                self.suggestionsController?.rootView = self.makeSuggestionRoot()
                guard let rect = textView.rectInView(forCharacterRange: draft.range) else { return }
                self.suggestionPopover.showAbove(rect, of: textView)
            }
        }

        func publishDocument(from textView: TokenTextView) {
            guard !textView.isApplyingProgrammaticChange else { return }
            let next = textView.makeDocument()
            renderedDocument = next
            if document.wrappedValue != next {
                document.wrappedValue = next
            }
        }

        func closeSuggestions() {
            suggestionTask?.cancel()
            if suggestionPopover.isShown {
                suggestionPopover.performClose(nil)
            }
        }

        func closeDetail() {
            if detailPopover.isShown {
                detailPopover.performClose(nil)
            }
        }

        func showDetail(for token: TextToken, relativeTo rect: NSRect, of view: NSView) {
            closeSuggestions()
            let root = detailContent(token)
            if let detailController {
                detailController.rootView = root
            } else {
                let controller = NSHostingController(rootView: root)
                controller.sizingOptions = .preferredContentSize
                detailController = controller
                detailPopover.contentViewController = controller
            }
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
            if event.charactersIgnoringModifiers == "\t" {
                return suggestionState.selectHighlighted()
            }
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

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            publishDocument(from: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            reanchorPopovers()
        }

        private func reanchorPopovers() {
            guard let textView else { return }
            if suggestionPopover.isShown, let draft = currentDraft,
               let rect = textView.rectInView(forCharacterRange: draft.range) {
                suggestionPopover.showAbove(rect, of: textView)
            }
        }
    }
}
