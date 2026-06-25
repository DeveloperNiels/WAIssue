import SwiftUI

struct RootView: View {
    var body: some View {
        if #available(iOS 26, *) {
            TabView {
                Tab("Send", systemImage: "antenna.radiowaves.left.and.right") {
                    NavigationStack { ListenerView() }
                }
                Tab("Receive", systemImage: "arrow.down.to.line") {
                    NavigationStack { BrowserView() }
                }
            }
        } else {
            ContentUnavailableView(
                "iOS 26 Required",
                systemImage: "wifi.exclamationmark",
                description: Text("Wi-Fi Aware requires iOS 26 or later.")
            )
        }
    }
}
