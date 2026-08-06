import Foundation
import Observation

/// Collects spike findings for the on-screen report and mirrors them to stdout so
/// the run is readable when launched from a terminal.
@MainActor
@Observable
final class SpikeLog {
    struct Line: Identifiable, Sendable {
        let id = UUID()
        let kind: Kind
        let text: String

        enum Kind: Sendable {
            case heading, info, pass, fail, warn
            var prefix: String {
                switch self {
                case .heading: return "\n=="
                case .info:    return "  ·"
                case .pass:    return "  ✓"
                case .fail:    return "  ✗"
                case .warn:    return "  !"
                }
            }
        }
    }

    private(set) var lines: [Line] = []
    private(set) var finished = false

    /// When launched through LaunchServices (`open -a`), which is what gives the
    /// app a proper foreground activation for the TCC prompt, stdout is discarded.
    /// Set MOSAIC_SPIKE_LOG=<path> to also mirror the report to a file.
    private let logFileURL: URL? = ProcessInfo.processInfo
        .environment["MOSAIC_SPIKE_LOG"].map { URL(fileURLWithPath: $0) }

    func heading(_ s: String) { append(.heading, s) }
    func info(_ s: String)    { append(.info, s) }
    func pass(_ s: String)    { append(.pass, s) }
    func fail(_ s: String)    { append(.fail, s) }
    func warn(_ s: String)    { append(.warn, s) }

    func finish() {
        finished = true
        let failures = lines.filter { $0.kind == .fail }.count
        append(.heading, failures == 0
               ? "Spike complete — no failures"
               : "Spike complete — \(failures) failure(s)")
        // Flush before any caller exits the process.
        fflush(stdout)
    }

    private func append(_ kind: Line.Kind, _ text: String) {
        lines.append(Line(kind: kind, text: text))
        let rendered = "\(kind.prefix) \(text)"
        print(rendered)
        fflush(stdout)
        appendToFile(rendered)
    }

    private func appendToFile(_ line: String) {
        guard let url = logFileURL else { return }
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
