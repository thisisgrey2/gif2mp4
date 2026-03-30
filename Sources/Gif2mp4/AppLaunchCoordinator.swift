import Gif2mp4Kit
import SwiftUI

@MainActor
final class AppLaunchCoordinator: ObservableObject {
    @Published var cliSupportMessage: String?

    private let cliSupportManager: CLISupportManager
    private var hasConfiguredCLISupport = false

    init(cliSupportManager: CLISupportManager = CLISupportManager()) {
        self.cliSupportManager = cliSupportManager
    }

    func configureCLISupportIfNeeded() {
        guard !hasConfiguredCLISupport else {
            return
        }

        hasConfiguredCLISupport = true
        let result = cliSupportManager.refreshForCurrentApp()
        cliSupportMessage = result.userMessage
    }
}
