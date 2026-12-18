import SwiftUI

@main
struct Gif2mp4App: App {
    @StateObject private var launchCoordinator = AppLaunchCoordinator()

    var body: some Scene {
        WindowGroup("Gif2mp4", id: "conversion") {
            ContentView(launchCoordinator: launchCoordinator)
                .fontDesign(.monospaced)
        }
        .defaultSize(width: 512, height: 540)
        .windowResizability(.contentSize)
    }
}
