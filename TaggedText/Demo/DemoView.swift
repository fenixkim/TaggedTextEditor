import SwiftUI

struct DemoView: View {
    private let catalog = DemoCatalog()
    @State private var document = DemoCatalog.welcomeDocument

    var body: some View {
        TaggedTextEditor(
            document: $document,
            kinds: catalog.kinds,
            provider: catalog,
            emptySuggestionsText: "Sin coincidencias"
        )
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
        }
        .padding(16)
        .frame(minWidth: 420, minHeight: 200)
    }
}

#Preview {
    DemoView()
        .frame(width: 520, height: 280)
}
