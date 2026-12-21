import CoreGraphics
import Foundation

/// A connected display, identified by a stable UUID string so we can recognize
/// the same physical monitor across unplug / replug cycles.
struct DisplayInfo: Identifiable, Hashable, Sendable {
    let id: String                 // stable UUID (CGDisplayCreateUUIDFromDisplayID)
    let displayID: CGDirectDisplayID
    let name: String
    let isMain: Bool
    let widthPx: Int
    let heightPx: Int

    var resolutionText: String { "\(widthPx) × \(heightPx)" }
}
