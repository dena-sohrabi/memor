import CoreGraphics
import Foundation

func effort(_ text: String, circle: Bool = false, checkIn: Bool = false) -> String {
    PalEffortJudge.effort(for: text, circled: circle, checkIn: checkIn, note: false).effort
}
precondition(effort("Hello!") == "low")
precondition(effort("make it red") == "low")
precondition(effort("این رو حل کن") == "high")
precondition(effort("Solve this step by step", circle: true) == "high")
precondition(effort("why?") == "medium" && effort("", circle: true) == "medium")
precondition(effort("solve", checkIn: true) == "low")
precondition(PalEffortJudge.outputLimit(effort: "high", checkIn: true) == 2_048)

var budget = PalTurnBudget(checkIn: false)
for round in 1...12 {
    precondition(budget.shouldStop(rounds: round, failedTools: []) == (round == 12))
}
var failures = PalTurnBudget(checkIn: false)
for (index, names) in [["look_at"], ["look_at"], [], ["mark"], ["mark"], ["mark"]].enumerated() {
    precondition(failures.shouldStop(rounds: index + 1, failedTools: names) == (index == 5))
}
var checkIn = PalTurnBudget(checkIn: true)
precondition(checkIn.shouldStop(rounds: 3, failedTools: []))
print("Effort and round budgets passed")

let words = PalMemorySearch.terms("pH")
precondition(PalMemorySearch.score("phosphorus", words: words) == 0)
precondition(PalMemorySearch.score("pH in water", words: words) > 0)
precondition(PalMemorySearch.score("زيست", words: PalMemorySearch.terms("زیست")) > 0)
precondition(PalMemorySearch.isGreeting("ممنون!") && !PalMemorySearch.isGreeting("Thanks, my exam is tomorrow"))
var notes = (1...60).map { PalMemory.Note(kind: .about, text: String(repeating: "a", count: 200), date: Date(timeIntervalSince1970: Double($0))) }
notes[0].text = "pH of buffers"
let selected = PalMemorySearch.select(notes, query: "what was the pH?")
precondition(selected.first?.id == notes.first?.id && selected.count <= 12)
precondition(selected.reduce(0) { $0 + $1.text.count } <= 1_600)
print("Memory selection and recall passed")

let lines = (0..<120).map { "مرحله \($0) \u{1F9EA} [ { \"quoted\" } ] \\" }
let steps = lines.map { ["say": $0, "tool": "draw", "input": ["coords": [1, 2, 3]]] as [String: Any] }
let json = String(decoding: try JSONSerialization.data(withJSONObject: ["steps": steps]), as: UTF8.self)
for width in [1, 7, 100, 100_000] {
    var scanner = PalStepScanner()
    var read: [String] = []
    var rest = json[...]
    while !rest.isEmpty {
        let chunk = rest.prefix(width)
        read += scanner.feed(String(chunk)).compactMap { $0["say"] as? String }
        rest = rest.dropFirst(chunk.count)
    }
    precondition(read == lines)
}
print("Streamed lesson parsing passed at 4 fragment sizes")

var history: [PalGPTContext.Item] = []
for i in 1...17 {
    history.append(["role": "user", "content": [["text": "screen"], ["text": "question \(i)"]]])
    history.append(["type": "reasoning", "encrypted_content": "secret \(i)"])
    history.append(["type": "function_call", "name": "mark", "call_id": i])
    history.append(["type": "function_call_output", "call_id": i, "output": "Marked it."])
    history.append(["role": "assistant", "content": [["text": "answer \(i)"]]])
}
for large in [false, true] {
    let result = PalGPTContext.compact(history, large: large)!
    let keep = large ? 2 : 6
    precondition(result.count == 1 + keep * 5)
    let excerpt = result[0]["content"] as! String
    precondition(!excerpt.contains("secret") && excerpt.contains("question 1") && excerpt.contains("answer 1"))
    let original = try JSONSerialization.data(withJSONObject: Array(history.suffix(keep * 5)), options: .sortedKeys)
    let recent = try JSONSerialization.data(withJSONObject: Array(result.dropFirst()), options: .sortedKeys)
    precondition(original == recent)
    precondition(PalGPTContext.compact(result, large: large) == nil)
}
print("GPT history boundaries and recent call/result pairs passed")

// Independent reference search, same cost function as the original sorted grid.
func reference(_ size: CGSize, _ preferred: CGPoint, _ visible: CGRect, _ taken: [CGRect], _ prefersScreen: Bool) -> CGPoint? {
    let step = max(16, max(visible.width, visible.height) / 70)
    let reach = Int(ceil(max(visible.width, visible.height) * 1.5 / step))
    var best: CGPoint?
    var cheapest = CGFloat.infinity
    for r in -reach...reach {
        for c in -reach...reach {
            let point = CGPoint(x: preferred.x + CGFloat(c) * step, y: preferred.y + CGFloat(r) * step)
            let rect = CGRect(origin: point, size: size)
            guard visible.contains(rect), !taken.contains(where: { $0.insetBy(dx: -16, dy: -16).intersects(rect) }) else { continue }
            var cost = hypot(point.x - preferred.x, point.y - preferred.y)
            if point.x < preferred.x - 1 { cost *= 1.4 }
            if point.y < preferred.y - 1 { cost *= 1.2 }
            if prefersScreen, !visible.insetBy(dx: 12, dy: 12).contains(rect) { cost += 1500 }
            if cost < cheapest { cheapest = cost; best = point }
        }
    }
    return best
}
let page = CGRect(x: 0, y: 0, width: 320, height: 400)
for i in 0..<100 {
    let size = CGSize(width: 50 + i, height: 22 + i % 3)
    let target = CGPoint(x: i * 31 % 320, y: i * 17 % 400)
    let taken = i.isMultiple(of: 10) ? [page] : (0..<(i % 9)).map { CGRect(x: $0 * 39, y: $0 * 44, width: 103, height: 50) }
    let screen = i.isMultiple(of: 2)
    let match = PalSpot.search(for: size, preferred: target, visible: page, taken: taken, prefersScreen: screen, allowed: { page.contains($0) })
    precondition(match?.origin == reference(size, target, page, taken, screen))
}
print("100 placement comparisons passed, including full pages")
