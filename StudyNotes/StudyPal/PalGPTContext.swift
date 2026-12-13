import Foundation

/// Collapse only completed GPT turns, without another model request.
/// Keep the recent native transcript (including tool pairs and reasoning)
/// verbatim. Older excerpts are for continuity, never a new instruction.
enum PalGPTContext {
    typealias Item = [String: Any]

    static func compact(_ history: [Item], large: Bool) -> [Item]? {
        let turns = history.indices.filter { history[$0]["role"] as? String == "user" }
        let keep = large ? 2 : 6
        guard turns.count > (large ? keep : 16) else { return nil }
        let boundary = turns[turns.count - keep]
        var excerpts: [String] = []
        var room = 8_000
        for item in history[..<boundary].reversed() {
            let excerpt: String
            if let parts = item["content"] as? [Item], let text = parts.last?["text"] as? String {
                excerpt = (item["role"] as? String == "user" ? "Student: " : "Pal: ") + text.prefix(900)
            } else if let text = item["content"] as? String {
                excerpt = String(text.suffix(room))
            } else if item["type"] as? String == "function_call_output", let text = item["output"] as? String {
                excerpt = "Tool: " + text.prefix(200)
            } else if item["type"] as? String == "function_call", let name = item["name"] as? String {
                excerpt = "Called " + name
            } else {
                continue
            }
            excerpts.append(String(excerpt.prefix(room)))
            room -= excerpt.count + 1
            if room <= 0 { break }
        }
        let text = "Earlier excerpts, possibly truncated. Check the current page for details.\n"
            + excerpts.reversed().joined(separator: "\n")
        return [["role": "assistant", "content": text]] + history[boundary...]
    }
}
