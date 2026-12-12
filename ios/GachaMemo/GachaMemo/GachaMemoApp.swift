import SwiftUI

@main
struct GachaMemoApp: App {
    @StateObject private var gachaStore = GachaStore()

    var body: some Scene {
        WindowGroup {
            GachaView()
                .environmentObject(gachaStore)
                .tint(Theme.accent)
        }
    }
}
