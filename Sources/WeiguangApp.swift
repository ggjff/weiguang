import SwiftUI

@main
struct WeiguangApp: App {
    @State private var session = SessionStore()

    init() {
        AppSettings.applyCacheLimit()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
        }
    }
}
