import AppKit
import SwiftUI

/// Drop-in SwiftUI editor for free text plus inline tokens.
///
/// Reads `isEnabled`, `isFocused`, `font`, `fontDesign`, `controlSize`,
/// `layoutDirection`, `taggedTextStyle`, `taggedTextSuggestionStyle`, and
/// `taggedTextDetailStyle` from the environment the same way `TextField` does.
/// Inline chips inherit that typography. AppKit types stay internal.
///
/// Chips are TextKit 1 attachments (`NSTextAttachmentCell`). That is required
/// so each token occupies one character, backs up as a unit, and anchors
/// popovers to the real glyph. TextKit 2 + `NSTextAttachmentViewProvider`
/// is the long-term path once AppKit reliably hosts those views in
/// `NSTextView`; do not switch stacks without re-proving those three
/// behaviors.
public struct TaggedTextEditor<Provider: TaggedTextProviding>: View {
    @Binding private var document: TaggedTextDocument
    private var kinds: [TaggedTextKind]
    private var provider: Provider
    private var emptySuggestionsText: LocalizedStringResource

    @Environment(\.self) private var environment
    @Environment(\.isEnabled) private var isEnabled

    /// Creates an editor bound to `document`.
    ///
    /// - Parameters:
    ///   - document: Text runs and resolved tokens. The editor writes back
    ///     immediately when a chip is inserted, and after a short debounce
    ///     while a `@` / `#` draft is still open.
    ///   - kinds: Triggers the editor should recognize, typically
    ///     `TaggedTextKind.mention()` and `.hashtag()`.
    ///   - provider: Host-owned catalog and suggestion source.
    ///   - emptySuggestionsText: Copy shown when the popover has no matches.
    public init(
        document: Binding<TaggedTextDocument>,
        kinds: [TaggedTextKind],
        provider: Provider,
        emptySuggestionsText: LocalizedStringResource = TaggedTextStrings.noMatches
    ) {
        self._document = document
        self.kinds = kinds
        self.provider = provider
        self.emptySuggestionsText = emptySuggestionsText
    }

    public var body: some View {
        Representable(
            document: $document,
            kinds: kinds,
            provider: provider,
            emptySuggestionsText: emptySuggestionsText,
            suggestionContent: { environment.taggedTextSuggestionStyle.makeBody(configuration: $0) },
            detailContent: { environment.taggedTextDetailStyle.makeBody(configuration: $0) },
            font: environment.font,
            controlSize: environment.controlSize,
            fontResolutionContext: environment.fontResolutionContext,
            taggedTextStyle: environment.taggedTextStyle,
            foreground: environment.taggedTextForeground,
            layoutDirection: environment.layoutDirection
        )
        .focusable(isEnabled)
    }
}

private struct Representable<Provider: TaggedTextProviding>: NSViewRepresentable {
    @Binding var document: TaggedTextDocument
    var kinds: [TaggedTextKind]
    var provider: Provider
    var emptySuggestionsText: LocalizedStringResource
    var suggestionContent: (TaggedTextSuggestionContext) -> AnyView
    var detailContent: (TaggedTextToken) -> AnyView
    var font: Font?
    var controlSize: ControlSize
    var fontResolutionContext: Font.Context
    var taggedTextStyle: TaggedTextStyle
    var foreground: Color?
    var layoutDirection: LayoutDirection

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
        context.coordinator.refreshOpenSuggestionPopover()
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
        textView.tokenStyle = taggedTextStyle
        textView.applyTypography(
            font: TaggedTextAppKitBridge.font(
                font,
                controlSize: controlSize,
                context: fontResolutionContext
            ),
            color: TaggedTextAppKitBridge.foregroundColor(foreground),
            inset: TaggedTextAppKitBridge.inset(for: controlSize)
        )
        textView.applyWritingDirection(TaggedTextAppKitBridge.writingDirection(for: layoutDirection))
        coordinator.layoutDirection = layoutDirection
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
        var kinds: [TaggedTextKind]
        var provider: any TaggedTextProviding
        var emptySuggestionsText: LocalizedStringResource
        var suggestionContent: (TaggedTextSuggestionContext) -> AnyView
        var detailContent: (TaggedTextToken) -> AnyView
        var renderedDocument = TaggedTextDocument()
        var hadSwiftUIFocus = false
        var layoutDirection = LayoutDirection.leftToRight

        weak var textView: TokenTextView?
        let suggestionState = TokenSuggestionState()
        let suggestionPopover = NSPopover()
        let detailPopover = NSPopover()
        private var suggestionsController: NSHostingController<SuggestionPopoverRoot<AnyView>>?
        private var detailController: NSHostingController<AnyView>?
        private var currentDraft: TokenDraft?
        private var suggestionTask: Task<Void, Never>?
        private var publishTask: Task<Void, Never>?
        private var boundsObserver: NSObjectProtocol?

        init(
            document: Binding<TaggedTextDocument>,
            kinds: [TaggedTextKind],
            provider: any TaggedTextProviding,
            emptySuggestionsText: LocalizedStringResource,
            suggestionContent: @escaping (TaggedTextSuggestionContext) -> AnyView,
            detailContent: @escaping (TaggedTextToken) -> AnyView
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
            publishTask?.cancel()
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
                layoutDirection: layoutDirection,
                content: suggestionContent
            )
        }

        func refreshOpenSuggestionPopover() {
            guard suggestionPopover.isShown else { return }
            suggestionsController?.rootView = makeSuggestionRoot()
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
                let matches = await self.provider.suggestions(kind: draft.kind, query: draft.query)
                guard !Task.isCancelled else { return }
                guard self.currentDraft?.query == draft.query, self.currentDraft?.kind == draft.kind else { return }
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

        func showDetail(for token: TaggedTextToken, relativeTo rect: NSRect, of view: NSView) {
            closeSuggestions()
            let root = AnyView(detailContent(token).environment(\.layoutDirection, layoutDirection))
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

        func exactMatch(kind: TaggedTextKind, query: String) -> TaggedTextToken? {
            TokenResolver.resolve(kind: kind, query: query, provider: provider, strict: true)
        }

        func insert(_ token: TaggedTextToken) {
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
            schedulePublish(from: textView, immediate: textView.currentDraft() == nil)
        }

        private func schedulePublish(from textView: TokenTextView, immediate: Bool) {
            publishTask?.cancel()
            if immediate {
                publishDocument(from: textView)
                return
            }
            publishTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, !Task.isCancelled, let textView = self.textView else { return }
                self.publishDocument(from: textView)
            }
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
