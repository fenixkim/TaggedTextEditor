import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup("TaggedText") {
            DemoView()
        }
        .defaultSize(width: 520, height: 300)
    }
}
