import SwiftUI

@main struct ShelfApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup { HomeView().environment(library) }
    }
}
