import Foundation
import SwiftUI

/// Resident memory of this process, in bytes.
///
/// The plan's ceiling is peak RSS < 600 MB with a 256 MB thumbnail cap in force,
/// and that number is meaningless unless it is visible while using the app. There
/// is no Foundation API for it, so this asks the kernel directly.
func residentMemoryBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(
        MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
        }
    }
    return result == KERN_SUCCESS ? info.resident_size : 0
}

/// Live counters, overlaid on the library.
///
/// Phase 1 has no animation loop yet, so there is no frame time or dropped-frame
/// count to show — those arrive with the `CADisplayLink` in Phase 3. What it can
/// show is everything that decides whether the wall will be smooth when it does
/// arrive: the probed bucket size, how much of the library is coming back without
/// the network, and whether the request window and cache are holding.
struct MetricsHUD: View {
    let source: PhotoKitSource
    let stats: ThumbnailService.Stats
    let wallPixelSize: CGFloat

    @State private var residentBytes: UInt64 = 0

    /// Frequent enough to catch a climbing footprint while scrolling, cheap
    /// enough to be free — one `task_info` call.
    private static let sampleInterval = Duration.milliseconds(500)

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row("assets", "\(source.index.count)")
            if let duration = source.lastLoadDuration {
                row("index build", format(duration))
            }
            row("wall bucket", "\(Int(wallPixelSize))px")
            row("requested", "\(stats.requested)")
            row("delivered", "\(stats.imagesDelivered)")
            row("cache hits", "\(stats.cacheHits)")
            row("in flight", "\(stats.inFlight) / \(ThumbnailService.maxInFlight)")
            if stats.needingNetwork > 0 {
                row("needs iCloud", "\(stats.needingNetwork)", tint: .orange)
            }
            if stats.droppedForBackpressure > 0 {
                row("backpressure", "\(stats.droppedForBackpressure)", tint: .orange)
            }
            if stats.cacheFlushes > 0 {
                row("cache flushes", "\(stats.cacheFlushes)", tint: .orange)
            }
            if source.reloadCount > 0 {
                row("library changes", "\(source.reloadCount)")
            }
            row("resident", "\(residentBytes / 1024 / 1024) MB",
                tint: residentBytes > 600 * 1024 * 1024 ? .red : nil)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .task {
            while !Task.isCancelled {
                residentBytes = residentMemoryBytes()
                try? await Task.sleep(for: Self.sampleInterval)
            }
        }
    }

    private func row(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(tint ?? .primary)
        }
        .frame(width: 190)
    }

    private func format(_ duration: Duration) -> String {
        let milliseconds = Double(duration.components.seconds) * 1000
            + Double(duration.components.attoseconds) / 1e15
        return String(format: "%.0f ms", milliseconds)
    }
}
