import SwiftUI
import LimonKit

@main
struct LimonIOSApp: App {
    @StateObject var store = AppStore()

    var body: some Scene {
        WindowGroup {
            LimonRootView(store: store)
                .onAppear {
                    if SelfTest.enabled { SelfTest.run(store) } else { store.start() }
                }
        }
    }
}
