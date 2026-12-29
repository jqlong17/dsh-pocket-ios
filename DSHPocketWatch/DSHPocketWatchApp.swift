import SwiftUI

@main
struct DSHPocketWatchApp: App {
    @State private var store = WatchApprovalStore()

    var body: some Scene {
        WindowGroup {
            ApprovalWatchView(store: store)
        }
    }
}
