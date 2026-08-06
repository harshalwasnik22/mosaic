import AppKit
import SwiftUI

@main
struct MosaicApp: App {
    @State private var log = SpikeLog()
    /// Set MOSAIC_SPIKE=1 to run the Phase 0 measurement harness instead of the
    /// app. It is kept because it is what produced the numbers in
    /// `docs/phase-0-findings.md`, and those numbers are machine-specific — a new
    /// Mac, or a change to iCloud Optimize Storage, is a reason to re-measure.
    private let runSpike = ProcessInfo.processInfo.environment["MOSAIC_SPIKE"] == "1"
    /// Set MOSAIC_SPIKE_EXIT=1 to run the spike and quit — lets the whole check
    /// run from a terminal without a human closing the window.
    private let exitWhenDone = ProcessInfo.processInfo.environment["MOSAIC_SPIKE_EXIT"] == "1"

    var body: some Scene {
        WindowGroup(runSpike ? "Mosaic — Phase 0 Spike" : "Mosaic") {
            if runSpike {
                SpikeReportView(log: log)
                    .frame(minWidth: 720, minHeight: 480)
                    .task {
                        // PhotoKit's TCC prompt needs a foreground app to attach to.
                        NSApp.activate(ignoringOtherApps: true)
                        await PhotoKitSpike(log: log).run()
                        if exitWhenDone {
                            NSApp.terminate(nil)
                        }
                    }
            } else {
                LibraryView()
                    .frame(minWidth: 720, minHeight: 480)
            }
        }
        .defaultSize(width: 1100, height: 760)
    }
}

struct SpikeReportView: View {
    let log: SpikeLog

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(log.lines) { line in
                        Text(line.text)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(color(for: line.kind))
                            .fontWeight(line.kind == .heading ? .bold : .regular)
                            .padding(.top, line.kind == .heading ? 12 : 0)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: log.lines.count) {
                if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func color(for kind: SpikeLog.Line.Kind) -> Color {
        switch kind {
        case .heading: return .primary
        case .info:    return .secondary
        case .pass:    return .green
        case .fail:    return .red
        case .warn:    return .orange
        }
    }
}
