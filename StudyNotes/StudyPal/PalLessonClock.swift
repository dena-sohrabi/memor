import Foundation

/// One short phrase group. Scheduled audio may be seconds ahead of the
/// loudspeaker. Advance the board using played PCM, never network arrival.
final class PalLessonClock: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var scheduled = 0
    private var ended = false
    private var sealed = false

    // Live calls also stream silence. Wait only through the last voiced
    // buffer, even if the device is playing behind the network.
    private var lastVoicedFrame = 0
    var hasPendingVoice: Bool { lock.withLock { frames < lastVoicedFrame } }
    func enqueue(_ count: Int, audible: Bool = true) {
        lock.withLock {
            scheduled += count
            if audible { lastVoicedFrame = scheduled }
        }
    }
    func played(_ count: Int) { lock.withLock { frames += count } }
    func seal() { lock.withLock { sealed = true } }
    func finish() { lock.withLock { ended = true } }

    var seconds: Double { lock.withLock { Double(frames) / 24000 } }
    var total: Double? { lock.withLock { sealed && scheduled > 0 ? Double(scheduled) / 24000 : nil } }
    var isFinished: Bool { lock.withLock { ended } }

    static func weight(_ line: String) -> Double {
        let count = line.split(whereSeparator: \.isWhitespace).count
        return line.isEmpty ? 0 : max(2, Double(count))
    }

    /// Group complete, already buffered lines. Never wait to fill a group,
    /// cross a page switch, or let an unspoken action borrow another line.
    static func count(_ lines: [(text: String, boundary: Bool)]) -> Int {
        var n = 0
        var words = 0.0
        for line in lines.prefix(3) {
            if line.boundary || line.text.isEmpty { break }
            words += weight(line.text)
            if words > 28 { break }
            n += 1
        }
        return min(lines.count, max(1, n))
    }
}
