import AppKit
import Foundation
import Testing
@testable import TaggedTextEditor

private struct Catalog: TokenProviding, Sendable {
    var tokens: [TextToken]

    func suggestions(kind: TokenKind, query: String) -> [TextToken] {
        let pool = tokens.filter { $0.kind == kind }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return pool }
        return pool.filter {
            $0.value.localizedStandardContains(needle) || $0.title.localizedStandardContains(needle)
        }
    }
}

@Test func uniqueHandleResolves() {
    let kind = TokenKind.mention()
    let alice = TextToken(id: "person.alice", kind: kind, value: "alice.chen", title: "Alice Chen")
    let catalog = Catalog(tokens: [alice])
    let resolved = TokenResolver.resolve(kind: kind, query: "alice.chen", provider: catalog, strict: true)
    #expect(resolved?.id == "person.alice")
}

@Test func homonymsDoNotAutoResolve() {
    let kind = TokenKind.mention()
    let design = TextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let sales = TextToken(id: "person.alice.sales", kind: kind, value: "alice.rivera", title: "Alice Rivera")
    let catalog = Catalog(tokens: [design, sales])
    #expect(TokenResolver.resolve(kind: kind, query: "alice.rivera", provider: catalog, strict: true) == nil)
    #expect(TokenResolver.resolve(kind: kind, query: "alice.rivera", provider: catalog, strict: false) == nil)
}

@Test func documentRoundTripPreservesTokenIdentity() throws {
    let kind = TokenKind.hashtag()
    let token = TextToken(id: "topic.swiftui", kind: kind, value: "swiftui", title: "SwiftUI")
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
    let kind = TokenKind.hashtag()
    let data = try JSONEncoder().encode(kind)
    let decoded = try JSONDecoder().decode(TokenKind.self, from: data)
    #expect(decoded.trigger == "#")
    #expect(decoded.id == "hashtag")
}

@Test func pasteboardPayloadRestoresTokenID() {
    let kind = TokenKind.mention()
    let token = TextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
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
    let kind = TokenKind.mention()
    let token = TextToken(id: "person.alice.design", kind: kind, value: "alice.rivera", title: "Alice Rivera")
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
