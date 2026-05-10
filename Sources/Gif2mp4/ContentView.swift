import Gif2mp4Kit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var viewModel = ConversionViewModel()
    @StateObject private var launchCoordinator = AppLaunchCoordinator()
    private let metricFont = Font.body.weight(.semibold)

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            progressSection
            dropZone
            statusCard
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            launchCoordinator.configureCLISupportIfNeeded()
        }
        .alert("Terminal Command Not Installed", isPresented: cliSupportAlertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(launchCoordinator.cliSupportMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gif2mp4")
                .font(.system(size: 28, weight: .semibold))

            Text("Drop a GIF or a folder of GIFs to convert them into MP4 files beside the originals.")
                .foregroundStyle(.secondary)

            HStack(alignment: .center, spacing: 18) {
                Toggle("Use HEVC (H.265)", isOn: $viewModel.useHEVC)
                    .toggleStyle(.checkbox)
                    .disabled(!viewModel.isHEVCAvailable)

                Toggle("Keep originals", isOn: $viewModel.keepOriginals)
                    .toggleStyle(.checkbox)

                Toggle("High quality", isOn: $viewModel.highQuality)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 20) {
                ProgressView(value: viewModel.progressFraction)
                    .progressViewStyle(.linear)
                    .tint(.secondary)
                    .frame(maxWidth: .infinity)
                    .controlSize(.large)

                Button("Cancel") {
                    viewModel.cancelActiveBatch()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canCancel)
            }

            Text(viewModel.progressText)
                .font(metricFont)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            savedSpaceSection
        }
        .padding(.vertical, 2)
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(viewModel.isDropTargeted ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        viewModel.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 8])
                    )
            }
            .overlay {
                VStack(spacing: 0) {
                    Text(viewModel.isDropTargeted ? "Release to convert" : "Drop GIFs or folders here")
                        .font(.headline)
                }
                .padding(30)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 180)
            .onDrop(of: [UTType.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
                viewModel.handleDrop(providers: providers)
            }
    }

    private var statusCard: some View {
        HStack(spacing: 8) {
            statusPill(title: "Converted", value: viewModel.succeededCount, style: convertedPillStyle)
            statusPill(title: "Queued", value: viewModel.queuedCount, style: .neutral)
            statusPill(title: "Skipped", value: viewModel.skippedCount, style: .neutral)
            statusPill(title: "Failed", value: viewModel.failedCount, style: failedPillStyle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var savedSpaceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved space")
                .font(.body)
                .foregroundStyle(.secondary)

            Text(viewModel.savedSpaceSummary ?? "0")
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var convertedPillStyle: PillStyle {
        guard viewModel.succeededCount > 0 else {
            return .neutral
        }
        return .success
    }

    private var failedPillStyle: PillStyle {
        guard viewModel.failedCount > 0 else {
            return .neutral
        }
        return .failure
    }

    private var cliSupportAlertBinding: Binding<Bool> {
        Binding(
            get: { launchCoordinator.cliSupportMessage != nil },
            set: { isPresented in
                if !isPresented {
                    launchCoordinator.cliSupportMessage = nil
                }
            }
        )
    }

    private func statusPill(title: String, value: Int, style: PillStyle) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(metricFont)
                .foregroundStyle(style.foreground)
            Text("\(value)")
                .font(metricFont)
                .monospacedDigit()
                .foregroundStyle(style.foreground)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(style.background, in: Capsule(style: .continuous))
    }

    private struct PillStyle {
        let foreground: Color
        let background: Color

        static let neutral = PillStyle(
            foreground: .secondary,
            background: Color.secondary.opacity(0.14)
        )
        static let success = PillStyle(
            foreground: Color(nsColor: .systemGreen),
            background: Color(nsColor: NSColor.systemGreen.withAlphaComponent(0.18))
        )
        static let failure = PillStyle(
            foreground: Color(nsColor: .systemRed),
            background: Color(nsColor: NSColor.systemRed.withAlphaComponent(0.18))
        )
    }
}
