import Gif2mp4Kit
import SwiftUI

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var viewModel = ConversionViewModel()
    @State private var isLogExpanded = false
    @ObservedObject var launchCoordinator: AppLaunchCoordinator

    private let metricFont = Font.body.weight(.semibold)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Gif2mp4")
                    .font(.title.monospaced())
                Spacer()
                Button("New Window", systemImage: "plus.rectangle.on.rectangle") {
                    openWindow(id: "conversion")
                }
                .help("Open another conversion window (⌘N)")
            }

            Text("Drop a GIF or a folder of GIFs to convert them into MP4 files beside the originals.")
                .foregroundStyle(.secondary)

            settingsSection
            progressSection
            dropDestination
            resultsSection
            activityLog
        }
        .padding()
        .frame(width: 512, height: isLogExpanded ? 748 : 540, alignment: .topLeading)
        .dismissalConfirmationDialog("Stop conversion and close this window?", shouldPresent: viewModel.isProcessing) {
            Button("Stop and Close", role: .destructive) { viewModel.cancelActiveBatch() }
            Button("Keep Converting", role: .cancel) {}
        } message: {
            Text("Completed conversions will be kept. Other windows will continue working.")
        }
        .alert("GIFs already in use", isPresented: $viewModel.showConflict) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This drop includes GIFs in an active batch. Nothing was added. Try again after that batch finishes.")
        }
        .task {
            launchCoordinator.configureCLISupportIfNeeded()
        }
        .alert("Terminal Command Not Installed", isPresented: cliSupportAlertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(launchCoordinator.cliSupportMessage ?? "")
        }
    }

    private var settingsSection: some View {
        GroupBox("Conversion settings") {
            VStack(alignment: .leading) {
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
        GroupBox("Progress") {
            VStack(alignment: .leading) {
                ProgressView(value: viewModel.progressFraction)
                    .frame(maxWidth: .infinity)

                HStack {
                    Text(viewModel.isCancelling ? "Stopping…" : viewModel.isScanning ? "Scanning…" : viewModel.progressText)
                        .monospacedDigit()

                    Spacer()

                    Button("Cancel", role: .cancel) {
                        viewModel.cancelActiveBatch()
                    }
                    .disabled(!viewModel.canCancel)
                }

                LabeledContent("Saved space") {
                    Text(viewModel.savedSpaceSummary ?? "0")
                        .monospacedDigit()
                }
            }
        }
    }

    private var dropDestination: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color.secondary.opacity(0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 8])
                    )
            }
            .overlay {
                Text("Drop GIFs or folders here")
                    .font(.headline.monospaced())
                    .multilineTextAlignment(.center)
                    .padding()
            }
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity)
            .dropDestination(for: URL.self) { urls, _ in
                guard !viewModel.isCancelling else { return }
                Task {
                    await viewModel.enqueueDroppedURLs(urls)
                }
            }
    }

    private var resultsSection: some View {
        HStack(spacing: 8) {
            statusPill(
                title: "Converted",
                value: viewModel.succeededCount,
                style: viewModel.succeededCount > 0 ? .success : .neutral
            )
            statusPill(title: "Queued", value: viewModel.queuedCount, style: .neutral)
            statusPill(
                title: "Skipped",
                value: viewModel.skippedCount,
                style: viewModel.skippedCount > 0 ? .warning : .neutral
            )
            statusPill(
                title: "Failed",
                value: viewModel.failedCount,
                style: viewModel.failedCount > 0 ? .failure : .neutral
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var activityLog: some View {
        DisclosureGroup(isExpanded: $isLogExpanded) {
            let entries = viewModel.jobs.filter { $0.status != .queued && $0.status != .converting }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if entries.isEmpty {
                        Text("Conversion results will appear here.")
                    }
                    ForEach(entries) { job in
                        let status = job.status == .succeeded ? "CONVERTED" : job.status.label.uppercased()
                        Text(verbatim: "[\(status)]  \(job.sourceURL.lastPathComponent)  \(job.sourceURL.deletingLastPathComponent().path)  \(job.message ?? "")")
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .frame(height: 200)
        } label: {
            Text("Activity log")
                .font(.headline.monospaced())
        }
    }

    private func statusPill(title: String, value: Int, style: PillStyle) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(metricFont.monospaced())
                .foregroundStyle(style.foreground)

            Text("\(value)")
                .font(metricFont.monospaced())
                .monospacedDigit()
                .foregroundStyle(style.foreground)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(style.background, in: Capsule(style: .continuous))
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
}

private struct PillStyle {
    let foreground: Color
    let background: Color

    static let neutral = PillStyle(
        foreground: .secondary,
        background: Color.secondary.opacity(0.12)
    )
    static let success = PillStyle(
        foreground: .green,
        background: Color.green.opacity(0.18)
    )
    static let warning = PillStyle(
        foreground: .orange,
        background: Color.orange.opacity(0.18)
    )
    static let failure = PillStyle(
        foreground: .red,
        background: Color.red.opacity(0.18)
    )
}
