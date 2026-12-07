import Foundation

/// What the study pal's mind does, step by step, for the Mac test bench
/// (`PalBench`): each message that goes to her mind, each tool she calls
/// and what came of it, and each step of a lesson as it plays.
///
/// Memor itself never sets `sink`, so nothing is made or kept.
@MainActor
enum PalTrace {
    enum Event {
        /// A message went to her mind: its text parts, and the pictures
        /// with it (what was on screen, what was circled).
        case sent(text: String, images: [Data])
        /// She called a tool, and it finished: a lesson (`teach`) once all
        /// its steps have played. `arguments` as she sent them.
        case tool(name: String, arguments: String, outcome: PalTools.Outcome, seconds: Double)
        /// A step of a lesson started: its line, and its tool with the
        /// input it runs with (placed by the lesson). Nil for a line alone.
        case step(number: Int, say: String, tool: String?, arguments: String?)
        /// A lesson step's tool finished.
        case stepDone(number: Int, tool: String, outcome: PalTools.Outcome)
    }

    /// Gets every event, when set.
    static var sink: (@MainActor (Event) -> Void)?

    static var isOn: Bool { sink != nil }

    /// Hands `event` to the sink. It isn't made at all when there's none.
    static func record(_ event: @autoclosure () -> Event) {
        guard let sink else { return }
        sink(event())
    }
}
