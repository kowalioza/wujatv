import SwiftUI
import TVVLCKit

@main
struct WujaTVApp: App {
    var body: some Scene {
        WindowGroup { Text("WUJA TV – test budowania \(VLCLibrary.shared().version)") }
    }
}
