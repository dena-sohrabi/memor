import CoreGraphics
import Foundation

func effort(_ text: String, circle: Bool = false, checkIn: Bool = false) -> String {
    PalEffortJudge.effort(for: text, circled: circle, checkIn: checkIn, note: false).effort
}
precondition(effort("Hello!") == "low")
precondition(effort("make it red") == "low")
precondition(effort("این رو حل کن") == "high")
precondition(effort("Solve this step by step", circle: true) == "high")
precondition(effort("why?") == "high" && effort("", circle: true) == "high")
precondition(effort("solve", checkIn: true) == "low")
precondition(PalEffortJudge.outputLimit(effort: "high", checkIn: true) == 2_048)

precondition(effort("Why can’t it be B?") == "high")
precondition(effort("چرا گزینه دوم غلطه؟") == "high")

let start = ContinuousClock.now
func at(_ milliseconds: Int) -> ContinuousClock.Instant {
    start.advanced(by: .milliseconds(milliseconds))
}
var live = PalLiveTranscript()
live.append("Why is it", end: 800, now: at(0))
precondition(live.delegate("first", offset: 1_000, now: at(500)))
precondition(live.take(now: at(510)) == nil)
live.append(" not B?", end: 1_010, now: at(700))
live.append("And C?", end: 1_800, now: at(750))
precondition(live.take(now: at(820))?.text == "Why is it not B?")
precondition(!live.delegate("first", offset: 1_000, now: at(830)))
precondition(live.delegate("next", offset: 1_800, now: at(850)))
precondition(live.take(now: at(960))?.text == "And C?")
precondition(live.delegate("empty", offset: 2_000, now: at(1_000)))
precondition(live.take(now: at(1_100)) == nil)
precondition(live.take(now: at(2_200))?.text == "")
precondition(!live.append("late", end: 1_950, now: at(2_220)))
live.append("Explain the graph", end: nil, now: at(2_240))
precondition(live.delegate("old", offset: nil, now: at(2_250)))
live.append(" — the second peak", end: nil, now: at(2_300))
precondition(live.delegate("latest", offset: nil, now: at(2_340)))
precondition(live.take(now: at(2_600)) == nil)
let joined = live.take(now: at(2_700))
precondition(joined?.id == "latest" && joined?.text == "Explain the graph — the second peak")
precondition(live.take(now: at(4_000)) == nil)
var recording = PalRecordingTranscript()
recording.complete("other", text: "stale")
recording.commit("mine")
precondition(recording.final == nil)
recording.complete("mine", text: " نه، دومی ")
precondition(recording.final == "نه، دومی")
var segmented = PalRecordingTranscript()
segmented.commit("intro", final: false)
segmented.commit("end")
segmented.complete("end", text: "the second peak")
precondition(segmented.final == nil)
segmented.complete("intro", text: "Explain")
precondition(segmented.final == "Explain the second peak")
var reversed = PalRecordingTranscript()
reversed.complete("mine", text: "")
precondition(reversed.final == nil)
reversed.commit("mine")
precondition(reversed.final == "")
precondition(PalSpeechTerms.words(in: "pH, ATP, DNA, Na+, CO₂ and Ca²⁺ 1234") == ["pH", "ATP", "DNA", "Na+", "CO₂", "Ca²⁺"])
print("Live handoff timing, corrections, recording commits and speech terms passed")

for example in ["Which statement is NOT always true?", "What is true only if y > 0?",
                "کدام گزینه نادرست است؟", "چند مورد درست است؟", "گزینهٔ ب؟", "B?", "نه، دومی",
                "Explain this", "Check again", "Explain why the marked answer is wrong",
                "What is the least possible value?", "Can both be true?", "Make a quiz",
                "Explain the answer even if the key says C", "Recheck your last answer"] {
    precondition(effort(example) == "high", example)
}
precondition(effort("Define osmosis") == "low")
precondition(effort("What does ATP mean?") == "low")
precondition(effort("Explain osmosis") == "medium")
precondition(effort("اسمز یعنی چی؟") == "low")
precondition(effort("شتاب چیه؟") == "medium")
precondition(PalEffortJudge.effort(for: "Explain osmosis", circled: false, checkIn: false, note: false, practice: true).effort == "high")
precondition(PalEffortJudge.effort(for: "Finished", circled: false, checkIn: false, note: true).effort == "high")
precondition(PalEffortJudge.effort(for: "what is the reason?", circled: false, checkIn: false, note: false, followingProblem: true).effort == "high")
print("Reasoning, ambiguous questions, grading and routine requests passed")

do {
    let items = ["−4 m/s", "4 m/s", "4 m/s²", "−4 m/s²"]
    precondition(PalQuestion.consistent(options: items, index: 2, answer: "4  m/s²"))
    for wrong in ["4 m/s", "−4 m/s²", "4 M/s²"] {
        precondition(!PalQuestion.consistent(options: items, index: 2, answer: wrong))
    }
    precondition(!PalQuestion.consistent(options: ["A", "", "B"], index: 1, answer: "B"))
    precondition(!PalQuestion.consistent(options: ["pH", " pH "], index: 0, answer: "pH"))
    let visible = PalQuestion.evidence(prompt: "کدام گزینه نادرست است؟", options: items) {
        ["۱","۲","۳","۴"][$0]
    }
    precondition(visible.contains("[۳] 4 m/s²") && !visible.contains("correct"))
}
print("Option positions, signs, units, blank entries, duplicates and Persian labels passed")

do {
    var fast = PalLiveTranscript()
    fast.append("Not the second one", end: 800, now: at(0))
    precondition(fast.delegate("onTime", offset: 800, now: at(300)))
    precondition(fast.take(now: at(300))?.text == "Not the second one")
    var delayed = PalLiveTranscript()
    delayed.append("Option", end: 800, now: at(0))
    precondition(delayed.delegate("lagging", offset: 905, now: at(500)))
    precondition(delayed.take(now: at(640)) == nil)
    delayed.append(" C", end: 920, now: at(650))
    precondition(delayed.take(now: at(680)) == nil)
    precondition(delayed.take(now: at(730))?.text == "Option C")
}
print("Immediate covered handoff and delayed final choice passed")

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

do {
    var scanner = PalStepScanner()
    let prefix = #"{"steps":[{"say":"گزینه \"ب\" درست"#
    for char in prefix {
        precondition(scanner.feed(String(char)).isEmpty && scanner.openingLine == nil)
    }
    precondition(scanner.feed(#" نیست.","tool":"draw","input":{"strokes":["#).isEmpty)
    precondition(scanner.openingLine == "گزینه \"ب\" درست نیست.")
    let final = scanner.feed(#""M 0 0 L 20 30"]}}]}"#)
    precondition(final.count == 1 && final.first?["say"] as? String == scanner.openingLine)
    var nested = PalStepScanner()
    precondition(nested.feed(#"{"steps":[{"input":{"say":"ignore"},"tool":"draw","#).isEmpty)
    precondition(nested.openingLine == nil)
    precondition(nested.feed(#""say":"Use the slope.""#).isEmpty)
    precondition(nested.openingLine == "Use the slope.")
}
print("Early lesson speech without partial tools or nested speech passed")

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

do {
    let line = "شتاب توپ −۹٫۸ m/s² و زمان ۲ s است."
    let spoken = PalSpeechStyle.spoken(line)
    precondition(spoken.contains("منفی ۹٫۸ متر بر مجذور ثانیه") && spoken.contains("۲ ثانیه"))
    precondition(PalSpeechStyle.spoken("پس ۲۰ − ۵ = ۱۵").contains("۲۰ منهای ۵"))
    precondition(PalSpeechStyle.spoken("داریم 20 = 5 × t²").contains("ضرب در تی به توان دو"))
    let english = "In this example, what is the Persian word سرعت in English?"
    precondition(!PalSpeechStyle.isPersian(english))
    precondition(PalSpeechStyle.spoken("a = 10 m/s²") == "a = 10 m/s²")
    var scanner = PalStepScanner()
    let json = #"{"steps":[{"say":"حرکت توپ","tool":"animate","input":{"path":[0,0,50,100,100,0]}}]}"#
    let steps = json.flatMap { scanner.feed(String($0)) }
    precondition(steps.count == 1 && steps.first?["say"] as? String == "حرکت توپ")
    let input = steps[0]["input"] as! [String:Any]
    let arc = PalMotionPath(points: input["path"] as! [Double])!
    precondition(arc.sample(0.5).point == CGPoint(x: 50, y: 50))
    precondition(arc.sample(0.5).angle == 0 && arc.sample(1.5).point == arc.c)
    precondition(PalMotionPath(points: [0,0,.nan,10]) == nil)
    precondition(PalMotionPath(points: [1,2]) == nil)
    let clock = PalLessonClock()
    clock.enqueue(48000)
    precondition(clock.seconds == 0 && clock.total == nil)
    clock.played(12000)
    clock.seal()
    precondition(clock.seconds == 0.5 && clock.total == 2 && !clock.isFinished)
    precondition(clock.hasPendingVoice)
    clock.played(36000)
    clock.finish()
    precondition(clock.isFinished && !clock.hasPendingVoice)
    let live = PalLessonClock()
    live.enqueue(2400, audible: false)
    live.enqueue(2400)
    live.enqueue(2400, audible: false)
    live.played(2400)
    precondition(live.hasPendingVoice)
    live.played(2400)
    precondition(!live.hasPendingVoice)
    precondition(PalLessonClock.count([("یک", false),("دو",true)]) == 1)
    precondition(PalLessonClock.count([("یک", false),("",false)]) == 1)
    precondition(PalLessonClock.count(Array(repeating: ("یک",false), count: 5)) == 3)
    precondition(PalLessonClock.count([("next",false),(String(repeating:"word ", count:29),false)]) == 1)
    var converter = PalResampler()
    let pcm = Data(repeating: 0, count: 48000)
    var result = [Float]()
    for i in stride(from: 0, to: pcm.count, by: 514) {
        result += converter.convert(pcm.subdata(in: i..<min(i+514,pcm.count)), rate: 16000)
    }
    precondition(result.count == 16000 && result.allSatisfy { $0 == 0 })
}
print("Persian speech, streamed steps, motion paths, playback timing, grouping and PCM conversion passed")
