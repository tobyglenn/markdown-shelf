import SwiftUI

@main struct ShelfApp: App {
    @State private var library = Library()

    init() { SharedFile.discardInterruptedExports() }

    var body: some Scene {
        WindowGroup { HomeView().environment(library) }
    }
}
