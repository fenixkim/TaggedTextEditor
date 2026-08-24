import Foundation

/// Host-owned catalog used only by the demo app.
struct DemoCatalog: TokenProviding, Sendable {
    private let mention = TokenKind.mention(menuTitle: "Personas")
    private let hashtag = TokenKind.hashtag(menuTitle: "Temas")

    var kinds: [TokenKind] { [mention, hashtag] }

    static var welcomeDocument: TaggedTextDocument {
        let catalog = DemoCatalog()
        return TaggedTextDocument(runs: [
            .text("Hey "),
            .token(catalog.people[0]),
            .text(", ¿puedes revisar las notas de "),
            .token(catalog.topics[1]),
            .text("?")
        ])
    }

    private var people: [TextToken] {
        [
            TextToken(id: "person.alice.design", kind: mention, value: "alice.rivera", title: "Alice Rivera", subtitle: "@alice.rivera · Design", detail: "Lidera el sistema de diseño y revisa copys de producto."),
            TextToken(id: "person.alice.sales", kind: mention, value: "alice.rivera", title: "Alice Rivera", subtitle: "@alice.rivera · Sales", detail: "Misma handle que Design; se distingue por el equipo."),
            TextToken(kind: mention, value: "alice.chen", title: "Alice Chen", subtitle: "@alice.chen · Research", detail: "Investiga menciones ambiguas y homónimos en el catálogo."),
            TextToken(kind: mention, value: "alex", title: "Alex Kim", subtitle: "@alex · iOS", detail: "Trabaja en la app móvil y en componentes de SwiftUI."),
            TextToken(kind: mention, value: "bob", title: "Bob Chen", subtitle: "@bob · macOS", detail: "Encargado de la experiencia de escritorio y atajos."),
            TextToken(kind: mention, value: "carmen", title: "Carmen Díaz", subtitle: "@carmen · Product", detail: "Define el alcance de menciones y hashtags en el chat.")
        ]
    }

    private var topics: [TextToken] {
        [
            TextToken(kind: hashtag, value: "swift", title: "Swift", subtitle: "#swift", detail: "Lenguaje, APIs y cambios recientes del compilador."),
            TextToken(kind: hashtag, value: "swiftui", title: "SwiftUI", subtitle: "#swiftui", detail: "Vistas, AttributedString y patrones de interfaz."),
            TextToken(kind: hashtag, value: "macos", title: "macOS", subtitle: "#macos", detail: "Ventanas, popovers y comportamientos de escritorio."),
            TextToken(kind: hashtag, value: "mensajes", title: "Mensajes", subtitle: "#mensajes", detail: "Compositor, menciones y referencias interactivas.")
        ]
    }

    func suggestions(kind: TokenKind, query: String) -> [TextToken] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let pool = kind.id == mention.id ? people : topics
        guard !needle.isEmpty else { return pool }
        return pool.filter {
            $0.value.localizedStandardContains(needle) || $0.title.localizedStandardContains(needle)
        }
    }
}
