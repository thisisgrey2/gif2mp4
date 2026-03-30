import AppKit
import SwiftUI

struct WindowConfigurator: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configureWindow(for: view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configureWindow(for: nsView)
        }
    }

    private func configureWindow(for view: NSView) {
        guard let window = view.window else {
            return
        }

        let targetHeight = max(1, ceil(window.contentView?.fittingSize.height ?? view.fittingSize.height))
        let targetSize = NSSize(width: width, height: targetHeight)

        window.styleMask.remove(.resizable)
        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.remove(.fullScreenAuxiliary)
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.minSize = NSSize(width: width, height: 1)
        window.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        if abs(window.contentLayoutRect.size.width - width) > 0.5 || abs(window.contentLayoutRect.size.height - targetHeight) > 0.5 {
            window.setContentSize(targetSize)
        }
    }
}
