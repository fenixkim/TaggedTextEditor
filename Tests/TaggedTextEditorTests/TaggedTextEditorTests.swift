import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import TaggedTextEditor

private struct Catalog: TaggedTextProviding, Sendable {
    var tokens: [TaggedTextToken]

    func catalog(kind: TaggedTextKind) -> [TaggedTextToken] {
        tokens.filter { $0.kind == kind }
    }
}

@Test func catalogLocalizesKindTitles() {
    let bundle = Bundle.taggedText
    #expect(bundle.localizedString(forKey: "People", value: "MISSING", table: nil) == "People")
    #expect(bundle.localizedString(forKey: "Topics", value: "MISSING", table: nil) == "Topics")

    let spanishPath = bundle.path(forResource: "es", ofType: "lproj")
    let spanishBundle = spanishPath.flatMap(Bundle.init(path:))
    #expect(spanishBundle?.localizedString(forKey: "People", value: "MISSING", table: nil) == "Personas")
    #expect(spanishBundle?.localizedString(forKey: "No Matches", value: "MISSING", table: nil) == "Sin coincidencias")
    #expect(TaggedTextKind.mention().menuTitle == String(localized: TaggedTextStrings.people))
    #expect(TaggedTextKind.hashtag().menuTitle == String(localized: TaggedTextStrings.topics))
}

@Test func uniqueHandleResolves() {
    let kind = TaggedTextKind.mention()
    let alice = TaggedTextToken(id: "person.alice", kind: kind, value: "alice.chen", title: "Alice Chen")
    let catalog = Catalog(tokens: [alice])
    let resolved = TokenResolver.resolve(kind: kind, query: "alice.chen", provider: catalog, strict: true)
    #expect(resolved?.id == "person.alice")
}

@Test func homonymsDoNotAutoResolve() {
    let kind = TaggedTextKind.mention()
    let design = TaggedTextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let sales = TaggedTextToken(id: "person.alice.sales", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let catalog = Catalog(tokens: [design, sales])
    #expect(TokenResolver.resolve(kind: kind, query: "alice.rivera", provider: catalog, strict: true) == nil)
    #expect(TokenResolver.resolve(kind: kind, query: "alice.rivera", provider: catalog, strict: false) == nil)
}

@Test func documentRoundTripPreservesTokenIdentity() throws {
    let kind = TaggedTextKind.hashtag()
    let token = TaggedTextToken(id: "topic.swiftui", kind: kind, value: "swiftui", title: "SwiftUI")
    let document = TaggedTextDocument(runs: [
        .text("See "),
        .token(token),
        .text(" 👩‍💻")
    ])
    let data = try JSONEncoder().encode(document)
    let decoded = try JSONDecoder().decode(TaggedTextDocument.self, from: data)
    #expect(decoded == document)
    #expect(decoded.plainText == "See #swiftui 👩‍💻")
}

@Test func tokenKindTriggerEncodesAsString() throws {
    let kind = TaggedTextKind.hashtag()
    let data = try JSONEncoder().encode(kind)
    let decoded = try JSONDecoder().decode(TaggedTextKind.self, from: data)
    #expect(decoded.trigger == "#")
    #expect(decoded.id == "hashtag")
}

@Test func pasteboardPayloadRestoresTokenID() {
    let kind = TaggedTextKind.mention()
    let token = TaggedTextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let document = TaggedTextDocument(runs: [.text("Hey "), .token(token)])
    let data = TaggedTextCodec.pasteboardData(from: document)
    let restored = data.flatMap { TaggedTextCodec.document(fromPasteboardData: $0, kinds: [kind], provider: nil) }
    #expect(restored?.tokens.first?.id == "person.alice.design")
}

@Test func oversizedPasteboardPayloadIsRejected() {
    let huge = String(repeating: "a", count: TaggedTextCodec.maximumPayloadBytes)
    let document = TaggedTextDocument(runs: [.text(huge)])
    #expect(TaggedTextCodec.pasteboardData(from: document) == nil)
}

@Test func composedCharactersStayInOneTextRun() {
    let attributed = NSAttributedString(string: "Hi 👩‍💻 there")
    let document = TaggedTextCodec.document(from: attributed)
    #expect(document.runs.count == 1)
    if case .text(let string) = document.runs[0] {
        #expect(string == "Hi 👩‍💻 there")
    } else {
        Issue.record("Expected a single text run")
    }
}

@Test @MainActor func htmlMarkerRoundTripKeepsTokenID() {
    let kind = TaggedTextKind.mention()
    let token = TaggedTextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let catalog = Catalog(tokens: [token])
    let document = TaggedTextDocument(runs: [.token(token)])
    let html = TaggedTextCodec.htmlString(from: document)
    #expect(html.contains("data-tagged-text=\"1\""))
    #expect(html.contains("data-tagged-token=\"person.alice.design\""))

    let data = Data(html.utf8)
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.clearContents()
    pasteboard.setData(data, forType: .html)
    let restored = TaggedTextCodec.attributedString(
        fromPasteboard: pasteboard,
        kinds: [kind],
        provider: catalog
    )
    let restoredDocument = restored.map(TaggedTextCodec.document(from:))
    #expect(restoredDocument?.tokens.first?.id == "person.alice.design")
}

@Test func defaultSuggestionsFilterCatalog() async {
    let kind = TaggedTextKind.mention()
    let alice = TaggedTextToken(id: "person.alice", kind: kind, value: "alice.chen", title: "Alice Chen")
    let bob = TaggedTextToken(id: "person.bob", kind: kind, value: "bob", title: "Bob Chen")
    let catalog = Catalog(tokens: [alice, bob])
    let matches = await catalog.suggestions(kind: kind, query: "alice")
    #expect(matches.map(\.id) == ["person.alice"])
}

@Test func cancelledSuggestionsReturnNothing() async {
    struct SlowCatalog: TaggedTextProviding {
        func catalog(kind: TaggedTextKind) -> [TaggedTextToken] { [] }

        func suggestions(kind: TaggedTextKind, query: String) async -> [TaggedTextToken] {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return [] }
            return [TaggedTextToken(kind: kind, value: query, title: query)]
        }
    }

    let task = Task {
        await SlowCatalog().suggestions(kind: .mention(), query: "alice")
    }
    task.cancel()
    let result = await task.value
    #expect(result.isEmpty)
}

@Test func titleFontResolvesLargerThanBody() {
    let context = EnvironmentValues().fontResolutionContext
    let body = TaggedTextAppKitBridge.font(.body, controlSize: .regular, context: context)
    let title = TaggedTextAppKitBridge.font(.title, controlSize: .regular, context: context)
    #expect(title.pointSize > body.pointSize)
}

@Test func controlSizeChangesSystemFontWhenFontIsOmitted() {
    let context = EnvironmentValues().fontResolutionContext
    let small = TaggedTextAppKitBridge.font(nil, controlSize: .small, context: context)
    let regular = TaggedTextAppKitBridge.font(nil, controlSize: .regular, context: context)
    let large = TaggedTextAppKitBridge.font(nil, controlSize: .large, context: context)
    #expect(small.pointSize < regular.pointSize)
    #expect(large.pointSize > regular.pointSize)
}

@Test func controlSizeScalesExplicitFont() {
    let context = EnvironmentValues().fontResolutionContext
    let regular = TaggedTextAppKitBridge.font(.title, controlSize: .regular, context: context)
    let small = TaggedTextAppKitBridge.font(.title, controlSize: .small, context: context)
    #expect(small.pointSize < regular.pointSize)
}

@Test func serifDesignUsesNewYork() {
    let context = EnvironmentValues().fontResolutionContext
    let serif = TaggedTextAppKitBridge.font(.body, controlSize: .regular, context: context, design: .serif)
    #expect(serif.fontName.contains("NewYork"))
}

@Test func monospacedDesignIsFixedPitch() {
    let context = EnvironmentValues().fontResolutionContext
    let mono = TaggedTextAppKitBridge.font(.body, controlSize: .regular, context: context, design: .monospaced)
    #expect(mono.fontName.contains("Mono"))
}

@Test func emphasizedChipKeepsMonospacedDesign() {
    let context = EnvironmentValues().fontResolutionContext
    let mono = TaggedTextAppKitBridge.font(.body, controlSize: .regular, context: context, design: .monospaced)
    let chip = TaggedTextAppKitBridge.emphasized(mono)
    #expect(chip.fontName.contains("Mono"))
}

@Test func documentTransfersAsJSONAndPlainText() throws {
    let token = TaggedTextToken(id: "topic.swiftui", kind: .hashtag(), value: "swiftui", title: "SwiftUI")
    let document = TaggedTextDocument(runs: [.text("See "), .token(token)])
    let data = try JSONEncoder().encode(document)
    let decoded = try JSONDecoder().decode(TaggedTextDocument.self, from: data)
    #expect(decoded == document)
    #expect(document.plainText == "See #swiftui")
    #expect(UTType.taggedText.identifier == "com.taggedtext.taggedtext")
    #expect(UTType.taggedText.conforms(to: .json))
}

@Test @MainActor func writingDirectionLivesOnParagraphStyle() {
    let view = TokenTextView.makeTextKit1View()
    view.applyWritingDirection(.rightToLeft)
    let style = view.plainAttributes[.paragraphStyle] as? NSParagraphStyle
    #expect(style?.baseWritingDirection == .rightToLeft)
    #expect(view.writingDirection == .rightToLeft)
}

@Test @MainActor func draftFindsMentionAtEndOfRTLParagraph() {
    let view = TokenTextView.makeTextKit1View()
    view.kinds = [.mention()]
    view.applyWritingDirection(.rightToLeft)
    view.replaceDocument(TaggedTextDocument(runs: [.text("مرحبا @al")]), registerUndo: false)
    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    let draft = view.currentDraft()
    #expect(draft?.kind == .mention())
    #expect(draft?.query == "al")
}

@Test func bidiMarksAreDraftBoundaries() {
    #expect("\u{2066}".first?.isTokenDraftBoundary == true)
    #expect("\u{200F}".first?.isTokenDraftBoundary == true)
    #expect("@".first?.isTokenDraftBoundary == false)
}

@Test @MainActor func customSuggestionStyleReceivesContext() {
    let context = TaggedTextSuggestionContext(
        kind: .mention(),
        query: "al",
        matches: [],
        highlightedIndex: 0,
        emptyText: "None",
        select: { _ in }
    )
    var capturedQuery: String?
    func probe(_ query: String) -> some View {
        capturedQuery = query
        return Text(query)
    }
    struct ProbeStyle: TaggedTextSuggestionStyle {
        var content: (String) -> AnyView
        func makeBody(configuration: Configuration) -> some View {
            content(configuration.query)
        }
    }
    let style = ProbeStyle { query in
        AnyView(probe(query))
    }
    _ = style.makeBody(configuration: context)
    #expect(capturedQuery == "al")
    _ = DefaultTaggedTextSuggestionStyle.automatic.makeBody(configuration: context)
    _ = EnvironmentValues().taggedTextSuggestionStyle.makeBody(configuration: context)
    _ = EnvironmentValues().taggedTextDetailStyle.makeBody(
        configuration: TaggedTextToken(kind: .mention(), value: "alice", title: "Alice")
    )
}

@Test @MainActor func chipsGrowWithEditorFontEvenIfCaretFontShrinks() {
    let context = EnvironmentValues().fontResolutionContext
    let body = TaggedTextAppKitBridge.font(.body, controlSize: .regular, context: context)
    let title = TaggedTextAppKitBridge.font(.title, controlSize: .regular, context: context)
    let token = TaggedTextToken(id: "person.alice", kind: .mention(), value: "alice.chen", title: "Alice Chen")
    let view = TokenTextView.makeTextKit1View()
    view.applyTypography(font: body, color: .labelColor, inset: 10)
    view.replaceDocument(TaggedTextDocument(runs: [.text("Hey "), .token(token)]), registerUndo: false)
    let bodyChip = firstChipSize(in: view)

    view.applyTypography(font: title, color: .labelColor, inset: 10)
    view.font = body
    let titleChip = firstChipSize(in: view)

    #expect(title.pointSize > body.pointSize)
    #expect(view.editorFont.pointSize == title.pointSize)
    #expect(titleChip.height > bodyChip.height)
    #expect(titleChip.width > bodyChip.width)
}

@MainActor
private func firstChipSize(in view: TokenTextView) -> NSSize {
    guard let storage = view.textStorage else {
        Issue.record("Expected text storage")
        return .zero
    }
    var size = NSSize.zero
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
        guard let attachment = value as? NSTextAttachment,
              let cell = attachment.attachmentCell as? TokenAttachmentCell else { return }
        cell.controlView = view
        size = cell.cellSize()
        stop.pointee = true
    }
    return size
}
