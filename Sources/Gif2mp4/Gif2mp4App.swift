import SwiftUI

@main
struct Gif2mp4App: App {
    private let windowWidth: CGFloat = 580

    var body: some Scene {
        WindowGroup("Gif2mp4") {
            ContentView()
                .frame(width: windowWidth)
                .fixedSize(horizontal: false, vertical: true)
                .background(WindowConfigurator(width: windowWidth))
        }
        .windowResizability(.contentSize)
        .defaultSize(width: windowWidth, height: 420)
    }
}
