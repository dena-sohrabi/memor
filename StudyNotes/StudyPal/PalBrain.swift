import os
import UIKit

/// Which company's API is the study pal's mind: Anthropic (Claude) or
/// OpenAI (GPT). Follows the model picked in Settings (`PalBrainModel`); a
/// talk keeps the mind it started with.
enum PalMind: String, CaseIterable, Identifiable {
    /// A Claude model, with your Anthropic key.
    case claude
    /// A GPT model, with your OpenAI key.
    case openAI = "openai"

    /// Before the model picker, Settings picked only the company. Still
    /// read, so that choice carries over.
    nonisolated static let settingKey = "studyPal.mind"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .openAI: "GPT"
        }
    }

    var company: String {
        switch self {
        case .claude: "Anthropic"
        case .openAI: "OpenAI"
        }
    }

    var hasKey: Bool {
        switch self {
        case .claude: APIKeyStore.hasKey
        case .openAI: OpenAIKeyStore.hasKey
        }
    }

    /// The company of the model she'd use now. Nil without any key.
    static var current: PalMind? { PalBrainModel.current?.mind }
}

/// A model that can be the study pal's mind, picked in Settings. A talk
/// keeps the model it started with; a new one takes the new pick.
struct PalBrainModel: Identifiable, Hashable, Sendable {
    /// The model's id in the API.
    let id: String
    let title: String
    let mind: PalMind
    /// What it's like, in a line.
    let blurb: String
    /// Claude: a safety decline is retried on another model in the same
    /// request (`fallbacks`). Haiku has no such fallback, and the parameter
    /// isn't sent for it.
    var hasServerFallback = true
    /// Claude: the web tools that filter results with code. Haiku takes the
    /// basic ones.
    var hasFilteringWebTools = true

    nonisolated static let settingKey = "studyPal.brainModel"

    static let fable = PalBrainModel(id: "claude-fable-5-2", title: "Claude Fable 5.2", mind: .claude,
                                     blurb: "Anthropic's most capable model. Thinks longest, at twice Opus's price.")
    static let opus = PalBrainModel(id: "claude-opus-5-5", title: "Claude Opus 5.5", mind: .claude,
                                    blurb: "Anthropic's best for most work: smart and careful with tools. Her usual mind.")
    static let sonnet = PalBrainModel(id: "claude-sonnet-5-5", title: "Claude Sonnet 5.5", mind: .claude,
                                      blurb: "Quick and capable, at half Opus's price.")
    static let haiku = PalBrainModel(id: "claude-haiku-5-5", title: "Claude Haiku 5.5", mind: .claude,
                                     blurb: "The quickest and cheapest Claude. Best for simple help.",
                                     hasServerFallback: false, hasFilteringWebTools: false)
    static let astra63 = PalBrainModel(id: "gpt-6.3-astra", title: "GPT-6.3 Astra", mind: .openAI,
                                       blurb: "OpenAI's flagship for complex reasoning and research.")
    static let astra62 = PalBrainModel(id: "gpt-6.2-astra", title: "GPT-6.2 Astra", mind: .openAI,
                                       blurb: "The previous Astra, at four times Sol's price.")
    static let sol = PalBrainModel(id: "gpt-6.2-sol", title: "GPT-6.2 Sol", mind: .openAI,
                                   blurb: "OpenAI's go-to for agents: reads pages and handwriting, uses tools well.")
    static let terra = PalBrainModel(id: "gpt-6.1-terra", title: "GPT-6.1 Terra", mind: .openAI,
                                     blurb: "A step below Sol, at half its price.")
    static let luna = PalBrainModel(id: "gpt-6-luna", title: "GPT-6 Luna", mind: .openAI,
                                    blurb: "The quickest and cheapest GPT. Best for simple help.")

    static let all: [PalBrainModel] = [fable, opus, sonnet, haiku, astra63, astra62, sol, terra, luna]

    static func model(_ id: String) -> PalBrainModel? {
        all.first { $0.id == id }
    }

    static func usual(for mind: PalMind) -> PalBrainModel {
        mind == .claude ? opus : sol
    }

    /// The model picked in Settings: Claude Opus 5.5 unless changed (or
    /// GPT-6.2 Sol, if GPT was picked before there was a model picker).
    static var chosen: PalBrainModel {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: settingKey), let model = model(id) { return model }
        return defaults.string(forKey: PalMind.settingKey) == PalMind.openAI.rawValue ? sol : opus
    }

    /// The model she'd use now: the one picked, or, when its company's key
    /// isn't there, the other company's usual model. Nil without any key.
    static var current: PalBrainModel? {
        let chosen = chosen
        if chosen.mind.hasKey { return chosen }
        let other = usual(for: chosen.mind == .claude ? .openAI : .claude)
        return other.mind.hasKey ? other : nil
    }

    /// Its prices, per million tokens.
    var price: AIPrice? { AIPricing.text[id] }
}

/// The study pal's mind: one conversation for the whole app, whether you
/// type to her or talk, wherever you are in it, with the Claude or GPT
/// model picked in Settings.
///
/// Every message you send starts with what's on your screen right then:
/// the notebook or PDF that's open, pictures of what's on screen (when a
/// page changed since she last saw it), their text, what you selected or
/// circled, what she did on your pages lately, and what she remembers
/// about them. So she
/// always answers about what you're doing now, and the conversation itself
/// is there for continuity. After ten quiet minutes a new talk starts;
/// what mattered in the old one goes into her memory. A talk that grows
/// long is summed up after one of her answers, and the summary takes the
/// place of the messages it covers. GPT keeps local excerpts instead.
///
/// A talk's instructions and tools are fixed when it starts, and its
/// history is only ever added to (or summed up from the start), kept
/// exactly as it came back (thinking and tool calls included), as both
/// APIs need.
@MainActor
@Observable
final class PalBrain {
    struct Message: Identifiable, Equatable {
        enum Role { case student, pal }
        let id = UUID()
        let role: Role
        var text: String
        /// What was circled with it (JPEG).
        var circled: Data?
        var wasSpoken = false
        /// Part of a check-in she made on her own (`PalCheckIns`): the note
        /// that started it never shows, and her reply shows only once she
        /// decided to say something.
        var isCheckIn = false
        /// A note from Memor, not from you (a practice sheet you finished,
        /// say): it never shows, but her reply does.
        var isNote = false

        /// Shown in her chat card.
        var isShown: Bool {
            if isNote { return false }
            guard isCheckIn else { return true }
            return role == .pal && !PalBrain.isQuiet(text)
        }
    }

    /// What she answers a check-in with when nothing would help right now.
    nonisolated static let quietReply = "(quiet)"

    /// A check-in reply that's (so far) her staying quiet, or nothing yet.
    nonisolated static func isQuiet(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty || quietReply.hasPrefix(text) || text.hasPrefix(quietReply)
    }

    private(set) var messages: [Message] = []
    private(set) var isWorking = false
    /// What she's doing with a tool right now ("Creating an image…").
    private(set) var status: PalActivity?
    private(set) var errorText: String?
    private(set) var canRetry = false
    /// Goes up each time she changes a page, so she can be pleased.
    private(set) var pageChanges = 0
    /// Goes up each time she finishes a reply.
    private(set) var finishedReplies = 0
    /// Options waiting for you to pick one.
    private(set) var pendingChoice: PalChoice?
    /// The turn running now is a check-in she started on her own.
    private(set) var isCheckingIn = false

    /// She's writing her reply, rather than thinking or using a tool.
    var isAnswering: Bool {
        guard isWorking, status == nil, let last = messages.last, last.role == .pal else { return false }
        return !last.text.isEmpty
    }

    /// Her reply so far as it streams in, and whether it's complete.
    @ObservationIgnored var onReply: ((_ text: String, _ isComplete: Bool) -> Void)?
    /// She stopped writing to use her tools, with her reply so far, so a
    /// line like "Drawing it now." can be said before the tools run.
    @ObservationIgnored var onPause: ((_ text: String) -> Void)?
    /// Says one line of a lesson (`PalLesson`): out loud, in the call, or
    /// not at all (Chat mode, where it shows with her reply). Gets her
    /// reply as read out so far too. Returns once the line has been said,
    /// and whether it was.
    @ObservationIgnored var willSpeakLesson: (() -> Bool)?
    @ObservationIgnored var onLessonLine: (@MainActor (_ line: String, _ voicedSoFar: String, _ clock: PalLessonClock) async -> Bool)?

    /// Her reply in this turn as it's put together: what came before this
    /// response (as shown, and as read out), this response's text so far,
    /// and the lines of a lesson shown during it. A lesson says its own
    /// lines as it plays them, so they're shown but aren't in the reply as
    /// read out (`onReply` and `onPause` get that).
    private struct ReplyParts {
        var shown = ""
        var voiced = ""
        var text = ""
        var lessonLines: [String] = []

        var shownReply: String { Self.joined([shown, text] + lessonLines) }
        var voicedReply: String { Self.joined([voiced, text]) }

        /// Keeps this response's text and lines as they are, for the next.
        mutating func fold() {
            shown = shownReply
            voiced = voicedReply
            text = ""
            lessonLines = []
        }

        private static func joined(_ parts: [String]) -> String {
            parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    @ObservationIgnored private var replyParts = ReplyParts()
    @ObservationIgnored private var firstOutputAt: Date?
    @ObservationIgnored private var snapshotCache: [UUID: (version: Int, snapshot: PalSnapshot)] = [:]
    /// Lessons in the turn that's running (her `teach` tool), by the tool
    /// call's id. Each starts while its input is still coming in.
    @ObservationIgnored private var lessons: [String: PalLesson] = [:]
    /// The turn's tool context and reply, for lessons that start mid-answer.
    @ObservationIgnored private var turnContext: PalTools.Context?
    @ObservationIgnored private var turnReplyID: Message.ID?

    /// What stays the same for a whole talk.
    private struct Talk {
        var id = UUID()
        var mind: PalMind?
        /// The model that thinks for the whole talk (thinking from one
        /// model can't be read by another).
        var model: PalBrainModel?
        var instructions = ""
        /// Claude's system prompt: the instructions as two blocks, the part
        /// that's the same in every talk cached for an hour on its own.
        var claudeSystem: [[String: Any]] = []
        /// In the mind's own format.
        var tools: [[String: Any]] = []
        /// The notebooks and PDFs it was about, for her memory.
        var items: [UUID: String] = [:]
        /// How many messages you've sent in it.
        var userTurns = 0
        /// Which version of each page she last saw a picture of, and in
        /// which of your messages.
        var seen: [UUID: (version: Int, turn: Int)] = [:]
        /// The notebooks and PDFs she's been told what she remembers about
        /// in this talk. It's in the talk from then on, so it isn't sent
        /// again with every message.
        var briefed: Set<UUID> = []
        var recentRevision: Int?
        var memoryEnabled = false
        var deletionRevision = 0
        /// What it cost so far, for the log.
        var cost = 0.0
        /// How much she read for the last request of the last turn
        /// (instructions and tools included), to know when to sum it up.
        var lastContext = 0
        /// Summaries that didn't come back in this talk. After two, it
        /// isn't summed up again.
        var compactionFailures = 0
    }

    /// What happens in her talks, for the console: talks starting and
    /// ending (and why), each message with its effort and what was on
    /// screen, each round of tools, and what each turn cost. Never what
    /// was said. Each request's own line is in the "usage" log.
    static let log = Logger(subsystem: "com.denasohrabi.memor", category: "ai")

    private static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    /// A message to send again with Try Again.
    private struct Retry {
        let text: String
        let circle: PalCircle?
        let spoken: Bool
        var checkIn = false
        var note = false
    }

    /// A tool she called.
    private struct Call {
        let id: String
        let name: String
        let arguments: String
        /// Arguments that weren't valid JSON, to tell her so.
        var invalid: String?
    }

    /// One response: what goes into the history, the tools to run, and
    /// whether to carry on without them (a paused web search).
    private struct Round {
        var items: [[String: Any]]
        var calls: [Call]
        var note: String?
        var goOn = false
    }

    @ObservationIgnored private var history: [[String: Any]] = []
    @ObservationIgnored private var talk = Talk()
    @ObservationIgnored private var lastMessageAt = Date.distantPast
    @ObservationIgnored private var memoryWriter = PalMemoryWriter()
    /// How many messages were in the most recent memory snapshot.
    @ObservationIgnored private var rememberedCount = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The turn that's running. A turn whose id is no longer this one
    /// (stopped, or a new topic) leaves everything alone.
    @ObservationIgnored private var turnID = UUID()
    @ObservationIgnored private var keepInterruptedQuestion = false
    @ObservationIgnored private var pendingRetry: Retry?
    @ObservationIgnored private var choiceAnswer: CheckedContinuation<String, Never>?
    /// For a check-in that's running: how many page changes she'd made
    /// before it, and when the last message before it was, so a check-in
    /// where she stays quiet leaves no trace.
    @ObservationIgnored private var checkInStart: (pageChanges: Int, lastMessageAt: Date)?

    /// After this long without a message or an answer, the next message
    /// starts a new talk, so she doesn't carry an hour of old pages around
    /// (what mattered goes into her memory). It's also shorter than the 20
    /// minutes GPT keeps a code workspace, so a talk never points at a
    /// gone one.
    private static let newTalkAfter: TimeInterval = 10 * 60

    /// When she last finished an answer.
    @ObservationIgnored private var lastAnswerAt = Date.distantPast

    /// How long the talk has been quiet: since your last message, or her
    /// last answer if that's later.
    private var quietFor: TimeInterval {
        Date.now.timeIntervalSince(max(lastMessageAt, lastAnswerAt))
    }
    /// With GPT, pictures stay in the last this many of your messages.
    private static let turnsWithPictures = 2

    // MARK: Talking

    /// Sends what you said or typed, with what you circled. `spoken`: you
    /// said it out loud, so she answers the way she would out loud.
    /// `checkIn`: nobody said anything; `text` is Memor's note about the
    /// moment (`PalCheckIns`), and she decides whether to step in.
    /// `note`: nobody said anything either, but `text` is something Memor
    /// tells her that needs an answer (a practice sheet was finished).
    func send(_ text: String, circle: PalCircle? = nil, spoken: Bool, checkIn: Bool = false, note: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || circle != nil else { return }
        if checkIn, isWorking || pendingChoice != nil { return }
        if pendingChoice != nil, circle == nil {
            answerChoice(saying: text)
            return
        }
        guard !isWorking else { return }
        let began = Date.now
        let idle = quietFor
        // A talk keeps its model, so after you pick another one in Settings
        // (or a key is added or removed) the next message starts a new talk
        // with it, instead of carrying on with the old one.
        let modelChanged = talk.model?.id != PalBrainModel.current?.id
        let memoryChanged = talk.memoryEnabled != PalMemoryStore.isOn ||
            (talk.memoryEnabled && talk.deletionRevision != PalMemoryStore.shared.deletionRevision)
        if !history.isEmpty, idle > Self.newTalkAfter || modelChanged || memoryChanged {
            let why = idle > Self.newTalkAfter ? "quiet for \(Int(idle / 60)) min" : modelChanged ? "another model was picked" : "memory setting changed"
            let ending = "Talk \(Self.short(talk.id)) ends: \(why)"
            Self.log.notice("\(ending, privacy: .public)")
            startNewTalk()
        }
        if history.isEmpty { beginTalk(query: text) }
        errorText = nil
        canRetry = false
        pendingRetry = nil
        guard let mind = talk.mind else {
            if !checkIn { errorText = "I need an API key to think. Add one in Settings." }
            return
        }
        let lastMessageBefore = lastMessageAt
        lastMessageAt = .now

        messages.append(Message(role: .student, text: text, circled: circle?.image, wasSpoken: spoken, isCheckIn: checkIn, isNote: note))
        let before = talk
        talk.userTurns += 1
        let parts = content(for: text, circle: circle, spoken: spoken, checkIn: checkIn, note: note)
        if PalTrace.isOn {
            let words = parts.compactMap { part -> String? in
                if case .text(let text) = part { return text }
                return nil
            }
            let pictures = parts.compactMap { part -> Data? in
                if case .image(let data, _) = part { return data }
                return nil
            }
            PalTrace.record(.sent(text: words.joined(separator: "\n\n"), images: pictures))
        }
        let historyCount = history.count
        history.append(Self.userMessage(parts, for: mind))
        let kind = checkIn ? "check-in" : note ? "note" : spoken ? "spoken" : circle != nil && text.isEmpty ? "circled" : "typed"
        let verdict = PalEffortJudge.effort(for: text, circled: circle != nil, checkIn: checkIn, note: note)
        messages.append(Message(role: .pal, text: "", wasSpoken: spoken, isCheckIn: checkIn))
        let replyID = messages[messages.count - 1].id
        keepInterruptedQuestion = false
        isWorking = true
        isCheckingIn = checkIn
        checkInStart = checkIn ? (pageChanges: pageChanges, lastMessageAt: lastMessageBefore) : nil
        let token = UUID()
        turnID = token
        let retry = Retry(text: text, circle: circle, spoken: spoken, checkIn: checkIn, note: note)
        task = Task { [weak self] in
            let (wanted, why) = verdict
            guard let self, self.turnID == token else { return }
            let effort = self.turnEffort(wanted, mind: mind)
            self.logTurn(parts, kind: kind, effort: mind == .claude && Self.perTurnEffortRefused ? Self.talkEffort : wanted, why: why)
            await self.runTurn(began: began, token: token, replyID: replyID, historyCount: historyCount, before: before, retry: retry, effort: effort, circle: circle)
        }
    }

    /// Sets the effort for this turn, and returns the effort the request
    /// itself carries. Claude's request keeps one effort for the whole
    /// talk, so its cache stays warm; a turn's own level goes in the talk
    /// as a note right after the message, which keeps the cache too.
    private func turnEffort(_ wanted: String, mind: PalMind) -> String {
        guard mind == .claude else { return wanted }
        if !Task.isCancelled, !Self.perTurnEffortRefused, claudeEffort != wanted {
            history.append(Self.effortNote(wanted))
        }
        return Self.talkEffort
    }

    /// Stops her answer. A lesson stops after the step it's on, and what
    /// she's writing goes on the page at once.
    func cancel(keepingQuestion: Bool = false) {
        keepInterruptedQuestion = keepingQuestion && !isCheckingIn
        resolveChoice("They stopped you before choosing.")
        for lesson in lessons.values { lesson.stop() }
        PalHand.shared.finishAll()
        task?.cancel()
    }

    func retry() {
        guard let pendingRetry, !isWorking else { return }
        self.pendingRetry = nil
        // The message that failed is still showing; it's sent again.
        if let index = messages.lastIndex(where: { $0.role == .student }) {
            messages.remove(at: index)
        }
        send(pendingRetry.text, circle: pendingRetry.circle, spoken: pendingRetry.spoken, note: pendingRetry.note)
    }

    /// The message Try Again would send, so its reply can be read aloud.
    var retryIsSpoken: Bool { pendingRetry?.spoken ?? false }

    /// Starts afresh: what mattered goes into her memory, and the next
    /// message begins a new talk.
    func startNewTalk() {
        compactionTask?.cancel()
        compactionTask = nil
        pendingCompaction = nil
        if !history.isEmpty {
            let ended = "Talk \(Self.short(talk.id)) ended after \(talk.userTurns) messages: " + String(format: "$%.3f", talk.cost)
            Self.log.notice("\(ended, privacy: .public)")
        }
        rememberTalk()
        resolveChoice("They started a new topic.")
        endLessons()
        task?.cancel()
        task = nil
        turnID = UUID()
        history = []
        messages = []
        warmTask?.cancel()
        snapshotCache = [:]
        talk = Talk()
        rememberedCount = 0
        memoryWriter = PalMemoryWriter()
        errorText = nil
        canRetry = false
        pendingRetry = nil
        isWorking = false
        isCheckingIn = false
        checkInStart = nil
        status = nil
    }

    /// Fixes the model, instructions and tools for a new talk.
    private func beginTalk(query: String) {
        let model = PalBrainModel.current
        let canDraw = OpenAIKeyStore.hasKey
        let definitions = PalTools.definitions(canDraw: canDraw)
        talk.memoryEnabled = PalMemoryStore.isOn
        if talk.memoryEnabled { talk.deletionRevision = PalMemoryStore.shared.deletionRevision }
        talk.model = model
        talk.mind = model?.mind
        let instructions = StudyPalCharacter.instructionParts(canDraw: canDraw, query: query)
        talk.instructions = instructions.fixed + "\n\n" + instructions.perTalk
        talk.claudeSystem = Self.claudeSystem(fixed: instructions.fixed, perTalk: instructions.perTalk)
        if let model, model.mind == .claude {
            talk.tools = Self.claudeTools(definitions, filteringWebTools: model.hasFilteringWebTools)
        } else {
            talk.tools = Self.withoutRefusedSettings(definitions)
        }
        if let model {
            let thinking = "local effort selection (low, medium, high)"
            let window = AIPricing.contextWindow(for: model.id).map { AIUsageFormat.tokens($0) } ?? "unknown"
            let starting = "Talk \(Self.short(talk.id)) starts: \(model.title) (\(model.id)), \(thinking), \(talk.tools.count) tools, context window \(window)"
            Self.log.notice("\(starting, privacy: .public)")
        }
    }

    /// Logs a message going to her mind: what kind, the effort, and what
    /// was on screen with it (never the words).
    private func logTurn(_ parts: [Part], kind: String, effort: String, why: String) {
        let pictures = parts.filter { if case .image = $0 { true } else { false } }.count
        let characters = parts.reduce(0) { total, part in
            if case .text(let text) = part { total + text.count } else { total }
        }
        let workspace = PalWorkspace.shared
        let pages = workspace.visiblePages.prefix(3).map { page in
            "\(workspace.shortID(of: page)) page \(page.palPageNumber)\(page === workspace.focusedPage ? " (focused)" : "")"
        }
        let line = "Message \(talk.userTurns) in talk \(Self.short(talk.id)): \(kind), effort \(effort) (\(why)), \(pictures) pictures, \(characters) characters of text, on screen: \(pages.isEmpty ? "library" : pages.joined(separator: "; "))"
        Self.log.notice("\(line, privacy: .public)")
    }

    /// Writes down what's worth remembering from the talk so far (in the
    /// background), if there's anything new since last time.
    func rememberTalk() {
        guard talk.memoryEnabled, PalMemoryStore.isOn, talk.deletionRevision == PalMemoryStore.shared.deletionRevision,
              messages.contains(where: { $0.role == .student }) else { return }
        rememberedCount = messages.count
        var lines: [PalLine] = []
        for message in messages {
            guard message.isShown else { continue }
            var text = message.text
            if message.circled != nil { text = "(circled part of a page) " + text }
            guard !text.isEmpty else { continue }
            lines.append(PalLine(isStudent: message.role == .student, text: text))
        }
        memoryWriter.remember(lines, talkID: talk.id, items: talk.items, mind: talk.mind ?? .openAI)
    }

    // MARK: Choices

    func choose(_ option: PalChoice.Option) {
        resolveChoice("They chose option \(option.id + 1): \(option.label)")
    }

    func answerChoice(saying text: String) {
        resolveChoice("Instead of choosing, they said: \(text)")
    }

    func dismissChoice() {
        resolveChoice("They closed the options without choosing.")
    }

    private func resolveChoice(_ answer: String) {
        guard let choiceAnswer else { return }
        self.choiceAnswer = nil
        pendingChoice = nil
        choiceAnswer.resume(returning: answer)
    }

    private func offerChoices(question: String, options: [PalChoice.Option]) async -> String {
        guard !Task.isCancelled else { return "They stopped you before choosing." }
        resolveChoice("They closed the options without choosing.")
        return await withCheckedContinuation { continuation in
            choiceAnswer = continuation
            pendingChoice = PalChoice(question: question, options: options)
        }
    }

    // MARK: What's on screen

    private enum Part {
        case text(String)
        case image(Data, detail: String)
    }

    /// Warm only visible, versioned context. No history mutation, network
    /// request or page edit is permitted until the student's actual question.
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    func preparePage(_ page: PalPage? = nil) {
        guard warmTask == nil, let page = page ?? PalWorkspace.shared.focusedPage else { return }
        let id = page.palPageID
        guard snapshotCache[id]?.version != page.palVersion else { return }
        warmTask = Task { [weak self, weak page] in
            await Task.yield()
            guard let self else { return }
            defer { self.warmTask = nil }
            guard let page, !Task.isCancelled,
                  PalWorkspace.shared.visiblePages.contains(where: { $0 === page }),
                  !PalHand.shared.isWriting else { return }
            let version = page.palVersion
            guard self.snapshotCache[id]?.version != version else { return }
            let snapshot = page.palSnapshot()
            if page.palVersion == version { self.snapshotCache[id] = (version, snapshot) }
        }
    }

    /// Your message, after what's on your screen right now.
    private func content(for text: String, circle: PalCircle?, spoken: Bool, checkIn: Bool = false, note: Bool = false) -> [Part] {
        let workspace = PalWorkspace.shared
        let pages = Array(workspace.visiblePages.prefix(3))
        let focused = workspace.focusedPage
        var parts: [Part] = []
        var overview = ["What's on their screen at \(Date.now.formatted(date: .omitted, time: .shortened)):"]

        if PalSpeechStyle.prefersPersian {
            overview.append("The student has enabled Persian explanations. Explain in conversational Iranian Persian even on English pages and circle-only questions, unless they explicitly ask for a different language. Retain technical labels and formulas from the page.")
        }
        let practice = PracticeCenter.shared.onScreenSummary()
        if let practice { overview.append(practice) }
        if pages.isEmpty {
            if practice == nil { overview.append("No notebook or PDF page is open: they're in the library, or a notebook's page grid.") }
            let library = PalLibrary.overview()
            if !library.isEmpty { overview.append(library) }
        } else {
            if focused == nil, practice == nil { overview.append("They're in the library or a notebook's page grid right now.") }
            for page in pages {
                let role = page === focused ? "on their screen" : "also open"
                let kind = page.palKind == .notebook ? "notebook" : "PDF"
                overview.append("- \(workspace.shortID(of: page)), \(role): \(kind) “\(page.palItemTitle)” (item_id \(page.palItemID.uuidString)), \(page.palWhere).")
                talk.items[page.palItemID] = page.palItemTitle
            }
            if let focused { PalMemoryStore.shared.studied(focused.palItemID, title: focused.palItemTitle) }
        }
        // So "make it green" still finds "it", after they've worked on the
        // page themselves, or in a new talk.
        let actions = PalRecentActions.shared
        if talk.recentRevision != actions.revision {
            let recent = actions.summary()
            if !recent.isEmpty { overview.append(recent) }
            talk.recentRevision = actions.revision
        }
        parts.append(.text(overview.joined(separator: "\n")))

        snapshotCache = snapshotCache.filter { entry in pages.contains { $0.palPageID == entry.key } }
        for page in pages {
            let name = workspace.shortID(of: page)
            let isFocused = page === focused || (focused == nil && page === pages.first)
            var notes: [String] = []
            if hasSeen(page) {
                notes.append("\(name) looks the same as when you last saw it.")
            } else {
                let version = page.palVersion
                let snapshot: PalSnapshot
                if let saved = snapshotCache[page.palPageID], saved.version == version {
                    snapshot = saved.snapshot
                } else {
                    snapshot = page.palSnapshot()
                    snapshotCache[page.palPageID] = (version, snapshot)
                }
                let refresh = talk.seen[page.palPageID]?.version == version
                talk.seen[page.palPageID] = (version, talk.userTurns)
                if let image = snapshot.image {
                    let area = snapshot.area
                    notes.append("\(name) on screen: the picture below shows page points x \(Int(area.minX))–\(Int(area.maxX)), y \(Int(area.minY))–\(Int(area.maxY)) (\(Int(snapshot.imageSize.width))×\(Int(snapshot.imageSize.height)) pixels).")
                    parts.append(.text(notes.joined(separator: "\n")))
                    parts.append(.image(image, detail: isFocused ? "high" : "auto"))
                    notes = []
                } else {
                    notes.append("\(name) is empty on screen.")
                }
                if !refresh {
                    let text = snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { notes.append("Text on \(name):\n" + text) }
                }
            }
            if let selection = page.palSelection?.trimmingCharacters(in: .whitespacesAndNewlines), !selection.isEmpty {
                notes.append("Text they selected on \(name): “\(selection)”")
            }
            // What she remembers about it, the first time it comes up in the talk.
            let firstTime = talk.briefed.insert(page.palItemID).inserted
            if firstTime, PalMemoryStore.isOn, let item = PalMemoryStore.shared.item(page.palItemID), !item.notes.isEmpty {
                notes.append("What you remember about “\(page.palItemTitle)”:\n" + item.notes.map { "- \($0.text)" }.joined(separator: "\n"))
            }
            if firstTime, PalMemoryStore.isOn {
                let store = PalMemoryStore.shared
                let topics = store.topics(in: page.palItemID).filter { $0.level != .strong }.prefix(10)
                if !topics.isEmpty {
                    notes.append("Topics in “\(page.palItemTitle)” they're still working on:\n" + store.describe(Array(topics), withEvidence: false))
                }
            }
            if !notes.isEmpty { parts.append(.text(notes.joined(separator: "\n\n"))) }
        }

        if let circle {
            let page = workspace.page(id: circle.pageID)
            let name = page.map { workspace.shortID(of: $0) } ?? "their page"
            let onPage = circle.pageIndex.map { ", PDF page \($0 + 1)" } ?? ""
            let rect = circle.rect
            parts.append(.text("They circled this on \(name)\(onPage), at page points x \(Int(rect.minX)), y \(Int(rect.minY)), width \(Int(rect.width)), height \(Int(rect.height)):"))
            parts.append(.image(circle.image, detail: "high"))
        }

        if checkIn {
            parts.append(.text("No message from them: this is a check-in, your chance to step in on your own. \(text)\n\nDecide whether one thing would really help them learn right now. If so, do it, with at most one short line about the idea (not about what you added). If not, reply with exactly \(Self.quietReply) and do nothing."))
            return parts
        }
        if note {
            parts.append(.text("No message from them: a note from Memor. \(text)"))
            return parts
        }
        var said = text.isEmpty ? "(They circled this without saying anything.)" : text
        if spoken { said = "(said out loud) " + said }
        parts.append(.text("Their message: " + said))
        return parts
    }

    /// She saw this version of the page, and the picture is still in what
    /// she reads (with GPT, older pictures are left out).
    private func hasSeen(_ page: PalPage) -> Bool {
        guard let seen = talk.seen[page.palPageID], seen.version == page.palVersion else { return false }
        if talk.mind == .openAI, talk.userTurns - seen.turn >= Self.turnsWithPictures { return false }
        return true
    }

    // MARK: A turn

    // Count reported output (including reasoning) across all rounds of a
    // turn. A fresh tool result does not reset the generation budget.
    private func remainingOutput(_ effort: String, turn: UUID) -> Int {
        let level = talk.mind == .claude ? claudeEffort : effort
        let limit = PalEffortJudge.outputLimit(effort: level, checkIn: isCheckingIn)
        return max(0, limit - AIUsageStore.shared.turnTotals(turn).output)
    }

    /// One answer: stream her reply, run any tools she calls, and go on
    /// until she's done.
    private func runTurn(began: Date, token: UUID, replyID: Message.ID, historyCount: Int, before: Talk, retry: Retry, effort: String, circle: PalCircle?) async {
        var budget = PalTurnBudget(checkIn: retry.checkIn)
        var outcome = "stopped"
        var rounds = 0
        firstOutputAt = nil
        let prepared = Date.now.timeIntervalSince(began)
        defer {
            let totals = AIUsageStore.shared.turnTotals(token)
            let first = turnID == token ? firstOutputAt.map { String(format: "%.2fs", $0.timeIntervalSince(began)) } : nil
            let summary = "Turn \(Self.short(token)) \(outcome) in " + String(format: "%.1fs", Date.now.timeIntervalSince(began))
                + String(format: ", prep %.2fs", prepared) + ", first text/tool \(first ?? "–")"
                + ": \(rounds) rounds, \(totals.requests) requests, context \(AIUsageFormat.tokens(totals.lastContext)), " + String(format: "$%.4f", totals.cost)
            Self.log.notice("\(summary, privacy: .public)")
            if turnID == token {
                talk.cost += totals.cost
                if totals.lastContext > 0 { talk.lastContext = totals.lastContext }
                isWorking = false
                isCheckingIn = false
                checkInStart = nil
                status = nil
                task = nil
                endLessons()
                turnContext = nil
                turnReplyID = nil
                // A summary that came back while she answered goes in now;
                // otherwise a talk that's grown long is summed up.
                if pendingCompaction != nil {
                    applyCompaction()
                } else if outcome == "answered" || outcome == "paused at limit" {
                    compactIfLong()
                }
            }
        }
        let context = PalTools.Context(circle: circle) { [weak self] question, options in
            await self?.offerChoices(question: question, options: options) ?? "They closed the options."
        }
        replyParts = ReplyParts()
        turnContext = context
        turnReplyID = replyID
        /// Where the history is complete: after your message, or after the
        /// last tool results.
        var settled = historyCount
        while true {
            if Task.isCancelled {
                stop(replyID: replyID, settled: settled, historyCount: historyCount, before: before)
                return
            }
            if rounds > 0, remainingOutput(effort, turn: token) < 512 {
                outcome = "paused at limit"
                break
            }
            // What she wrote and taught before this response stays as it is.
            replyParts.fold()
            let round: Round
            do {
                round = try await respond(effort: effort, turn: token) { [weak self] text in
                    self?.replyParts.text = text
                    self?.showReply(id: replyID)
                }
            } catch {
                guard turnID == token else { return }
                if Task.isCancelled || error is CancellationError {
                    stop(replyID: replyID, settled: settled, historyCount: historyCount, before: before)
                } else {
                    // A lesson that played steps did something, even though
                    // the answer it was in didn't finish.
                    let taught = lessonsTaught
                    endLessons()
                    outcome = "failed (\(error.localizedDescription))"
                    fail(error.localizedDescription, replyID: replyID, settled: settled, historyCount: historyCount, before: before, retry: retry, didSomething: taught)
                }
                return
            }
            guard turnID == token else { return }
            if Task.isCancelled {
                stop(replyID: replyID, settled: settled, historyCount: historyCount, before: before)
                return
            }
            history.append(contentsOf: round.items)
            rounds += 1
            let did = round.calls.isEmpty ? (round.goOn ? "paused, going on" : "answered") : "tools " + round.calls.map(\.name).joined(separator: ", ")
            // How much she wrote as her reply in it (said out loud in Voice
            // mode and calls), so an explanation said twice, in the reply and
            // again in a lesson, shows in the log.
            let written = replyParts.text.isEmpty ? "" : ", \(replyParts.text.count) characters of reply"
            let roundLine = "Turn \(Self.short(token)) round \(rounds): \(did)\(written)" + (round.note.map { " · " + $0 } ?? "")
            Self.log.notice("\(roundLine, privacy: .public)")
            // A lesson the response didn't keep (a fallback dropped its
            // call) stops where it is.
            let callIDs = Set(round.calls.map(\.id))
            for (id, lesson) in lessons where !callIDs.contains(id) {
                lesson.stop()
                lessons[id] = nil
            }
            if let note = round.note {
                replyParts.fold()
                replyParts.text = note
                showReply(id: replyID)
            }

            // Finish every call in this response before deciding whether to
            // spend another request. Never strand a call without its result.
            if round.calls.isEmpty {
                if round.goOn {
                    settled = history.count
                    if budget.shouldStop(rounds: rounds, failedTools: []) {
                        outcome = "paused at limit"
                        break
                    }
                    continue
                }
                break
            }
            var completedLesson = false
            var outputs: [(call: Call, outcome: PalTools.Outcome)] = []
            for call in round.calls {
                if Task.isCancelled {
                    // Pair every call with a result, preserving edits already made.
                    outputs.append((call, .text("Skipped after interruption.", isError: true)))
                    continue
                }
                status = PalTools.status(for: call.name)
                let began = Date.now
                let outcome: PalTools.Outcome
                if call.name == PalLesson.toolName,
                   let lesson = lessons[call.id] ?? (call.invalid == nil ? lesson(for: call.id) : nil) {
                    // Usually already playing, since its first step came in.
                    lesson.finish(arguments: call.invalid ?? call.arguments)
                    outcome = await lesson.result()
                    guard turnID == token else { return }
                    completedLesson = round.calls.count == 1 && call.invalid == nil && lesson.completesRequest
                    let lines = replyParts.lessonLines
                    let lessonLine = "Turn \(Self.short(token)) lesson: \(lines.count) lines, \(lines.reduce(0) { $0 + $1.count }) characters"
                    Self.log.notice("\(lessonLine, privacy: .public)")
                    lessons[call.id] = nil
                } else if let invalid = call.invalid {
                    outcome = .text("INVALID_JSON: \(invalid.prefix(500)). Send the call again with valid JSON.", isError: true)
                } else {
                    // Her mind goes on while her hand writes it out.
                    outcome = await PalTools.run(name: call.name, arguments: call.arguments, context: context, waitsForWriting: false)
                }
                guard turnID == token else { return }
                PalTrace.record(.tool(name: call.name, arguments: call.invalid ?? call.arguments, outcome: outcome, seconds: Date.now.timeIntervalSince(began)))
                if outcome.changedPage { pageChanges += 1 }
                outputs.append((call: call, outcome: outcome))
            }
            history.append(contentsOf: toolResults(outputs))
            settled = history.count
            status = nil
            if Task.isCancelled {
                stop(replyID: replyID, settled: settled, historyCount: historyCount, before: before)
                return
            }
            if completedLesson { break }
            let failed = outputs.allSatisfy { $0.outcome.isError } ? outputs.map { $0.call.name } : []
            if budget.shouldStop(rounds: rounds, failedTools: failed) {
                outcome = "paused at limit"
                break
            }
        }
        if outcome == "paused at limit", !retry.checkIn {
            replyParts.fold()
            replyParts.text = "I paused to avoid more requests. Some steps may still be unfinished. Ask me to continue."
            showReply(id: replyID)
        }
        if retry.checkIn, Self.isQuiet(reply(replyID)) {
            settleQuietCheckIn(replyID: replyID, historyCount: historyCount, before: before)
            onReply?("", true)
            outcome = "stayed quiet (check-in)"
            return
        }
        if outcome != "paused at limit" { outcome = "answered" }
        lastAnswerAt = .now
        finishedReplies += 1
        onReply?(replyParts.voicedReply, true)
        if messages.count - rememberedCount >= 12 { rememberTalk() }
    }

    // MARK: Lessons

    /// The lesson for a `teach` call, started now if it hasn't been (its
    /// input may still be coming in). Its lines show with her reply, and
    /// `onLessonLine` says them.
    private func lesson(for callID: String) -> PalLesson? {
        if let lesson = lessons[callID] { return lesson }
        guard let context = turnContext, let replyID = turnReplyID else { return nil }
        let token = turnID
        let voice = PalLesson.Voice(
            show: { [weak self] line in
                guard let self, self.turnID == token else { return }
                self.replyParts.lessonLines.append(line)
                self.showReply(id: replyID, voicedChanged: false)
            },
            say: { [weak self] line, clock in
                guard let self, self.turnID == token, let onLessonLine = self.onLessonLine else { return false }
                return await onLessonLine(line, self.replyParts.voicedReply, clock)
            },
            activity: { [weak self] activity in
                guard let self, self.turnID == token else { return }
                self.status = activity
            }
        )
        let lesson = PalLesson(context: context, voice: voice, spoken: willSpeakLesson?() ?? (messages.last?.wasSpoken == true))
        lessons[callID] = lesson
        return lesson
    }

    /// Some lesson in this response already played a step on the page.
    private var lessonsTaught: Bool {
        lessons.values.contains { $0.hasStarted }
    }

    /// Stops every lesson that's going, and puts what she's writing on the
    /// page at once.
    private func endLessons() {
        guard !lessons.isEmpty else { return }
        for lesson in lessons.values { lesson.stop() }
        lessons = [:]
        PalHand.shared.finishAll()
    }

    /// She stayed quiet at a check-in. If she didn't touch a page either,
    /// it's as if it never happened, so it costs nothing in later turns;
    /// otherwise what she did is kept, without a reply to show.
    private func settleQuietCheckIn(replyID: Message.ID, historyCount: Int, before: Talk) {
        let start = checkInStart
        messages.removeAll { $0.id == replyID }
        guard let start, start.pageChanges == pageChanges else { return }
        if history.count > historyCount { history.removeSubrange(historyCount...) }
        talk.seen = before.seen
        talk.recentRevision = before.recentRevision
        talk.briefed = before.briefed
        talk.userTurns = before.userTurns
        lastMessageAt = start.lastMessageAt
        if let last = messages.last, last.role == .student, last.isCheckIn { messages.removeLast() }
    }

    /// Streams one response from the talk's mind. `turn`: the message it
    /// answers, for the usage log.
    private func respond(effort: String, turn: UUID, onText: (String) -> Void) async throws -> Round {
        switch talk.mind {
        case .claude: try await respondWithClaude(effort: effort, turn: turn, onText: onText)
        case .openAI, nil: try await respondWithGPT(effort: effort, turn: turn, onText: onText)
        }
    }

    // MARK: GPT

    /// GPT's newer optional tool settings it turned down, so later talks
    /// leave them out from the start.
    private static var refusedGPTSettings: Set<String> = []

    /// Sends to GPT. If OpenAI turns down one of the newer optional tool
    /// settings (a model that doesn't take it), she carries on without it
    /// instead of failing.
    private func respondWithGPT(effort: String, turn: UUID, onText: (String) -> Void) async throws -> Round {
        while true {
            do {
                return try await streamGPT(effort: effort, turn: turn, onText: onText)
            } catch let error as OpenAIError {
                guard turnID == turn, !Task.isCancelled, !lessonsTaught else { throw error }
                // Only a setting it turned down, not, say, an expired code
                // workspace (whose message names code_interpreter_call).
                guard case .other(let message) = error,
                      !message.contains("code_interpreter_call"), !message.localizedCaseInsensitiveContains("container"),
                      let setting = Self.optionalGPTSettings.first(where: { message.contains($0) && !Self.refusedGPTSettings.contains($0) }) else {
                    throw error
                }
                Self.refusedGPTSettings.insert(setting)
                Self.log.error("OpenAI turned down the tool setting \(setting, privacy: .public); going on without it")
                talk.tools = Self.withoutRefusedSettings(talk.tools)
            }
        }
    }

    /// Optional tool settings OpenAI might not take on every model.
    private static let optionalGPTSettings = ["code_interpreter"]

    /// GPT's tools without the settings it turned down.
    private static func withoutRefusedSettings(_ tools: [[String: Any]]) -> [[String: Any]] {
        tools.filter { !refusedGPTSettings.contains($0["type"] as? String ?? "") }
    }

    private func streamGPT(effort: String, turn: UUID, onText: (String) -> Void) async throws -> Round {
        let body: [String: Any] = [
            "model": talk.model?.id ?? OpenAIClient.brainModel,
            "instructions": talk.instructions,
            "input": prunedHistory(),
            "tools": talk.tools,
            "tool_choice": "auto",
            "reasoning": ["effort": effort],
            "max_output_tokens": remainingOutput(effort, turn: turn),
            "store": false,
            "include": ["reasoning.encrypted_content"],
        ]
        var items: [Int: [String: Any]] = [:]
        var final: [String: Any]?
        var text = ""
        /// Output items that are lessons, with their call ids and input so
        /// far: they start playing while their input streams in.
        var lessonItems: [Int: String] = [:]
        try await OpenAIClient.streamResponse(body: body, for: .brain, turn: turn) { [weak self] event in
            guard self?.turnID == turn, !Task.isCancelled else { return }
            switch event["type"] as? String {
            case "response.output_item.added":
                guard let item = event["item"] as? [String: Any] else { return }
                switch item["type"] as? String {
                case "function_call":
                    let name = item["name"] as? String ?? ""
                    self?.status = PalTools.status(for: name)
                    self?.pausedForTools()
                    if name == PalLesson.toolName, let id = item["call_id"] as? String, let index = event["output_index"] as? Int {
                        lessonItems[index] = id
                        _ = self?.lesson(for: id)
                    }
                case "web_search_call":
                    self?.status = PalTools.status(for: "web_search")
                    self?.pausedForTools()
                case "code_interpreter_call":
                    self?.status = PalTools.status(for: "code_interpreter")
                    self?.pausedForTools()
                case "message":
                    // A second message in the same response starts a new paragraph.
                    if !text.isEmpty { text += "\n\n" }
                    self?.status = nil
                default: break
                }
            case "response.output_text.delta":
                guard let delta = event["delta"] as? String else { return }
                text += delta
                self?.status = nil
                onText(text)
            case "response.function_call_arguments.delta":
                guard let index = event["output_index"] as? Int, let id = lessonItems[index],
                      let delta = event["delta"] as? String else { return }
                self?.lessons[id]?.feed(delta)
            case "response.function_call_arguments.done":
                guard let index = event["output_index"] as? Int, let id = lessonItems[index] else { return }
                if let arguments = event["arguments"] as? String { self?.lessons[id]?.finish(arguments: arguments) }
            case "response.output_item.done":
                if let index = event["output_index"] as? Int, let item = event["item"] as? [String: Any] {
                    items[index] = item
                }
            case "response.completed", "response.incomplete":
                final = event["response"] as? [String: Any]
            default:
                break
            }
        }
        let output = (final?["output"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 }
            ?? items.sorted { $0.key < $1.key }.map(\.value)
        if final?["status"] as? String == "incomplete" {
            let reason = (final?["incomplete_details"] as? [String: Any])?["reason"] as? String
            let note = reason == "content_filter" ? "(I can't help with that one.)" : "(My answer got cut off. Ask me to go on.)"
            // A partial tool request may contain valid JSON but still be
            // missing a required step. Never execute or replay it.
            return interruptedRound(text: text, note: note)
        }
        let calls = output.filter { $0["type"] as? String == "function_call" }.map { item in
            Call(id: item["call_id"] as? String ?? "", name: item["name"] as? String ?? "", arguments: item["arguments"] as? String ?? "{}")
        }
        return Round(items: output, calls: calls)
    }

    private func interruptedRound(text: String, note: String) -> Round {
        let partial = ([text] + replyParts.lessonLines + [note]).filter { !$0.isEmpty }.joined(separator: "\n")
        return Round(items: [["role": "assistant", "content": partial]], calls: [], note: note)
    }

    /// The history to send to GPT: as it is, except that pictures in all
    /// but your last few messages (and the looks that went with them) are
    /// left out, so a long talk stays small.
    private func prunedHistory() -> [[String: Any]] {
        let userTurns = history.indices.filter { history[$0]["role"] as? String == "user" }
        guard userTurns.count > Self.turnsWithPictures else { return history }
        let keepFrom = userTurns[userTurns.count - Self.turnsWithPictures]
        return history.enumerated().map { index, item in
            guard index < keepFrom else { return item }
            var item = item
            if let content = item["content"] as? [[String: Any]] {
                item["content"] = Self.withoutPictures(content)
            } else if item["type"] as? String == "function_call_output", let output = item["output"] as? [[String: Any]] {
                item["output"] = Self.withoutPictures(output)
            }
            return item
        }
    }

    private static func withoutPictures(_ parts: [[String: Any]]) -> [[String: Any]] {
        parts.map { part in
            part["type"] as? String == "input_image" ? ["type": "input_text", "text": "(A picture you saw then; it's no longer shown.)"] : part
        }
    }

    // MARK: Claude

    /// The effort Claude's requests carry for a whole talk. A turn that
    /// needs another level gets an effort note (`effortNote`) instead.
    private static let talkEffort = PalEffortJudge.normal

    /// Anthropic turned down effort notes, so talks leave them out.
    private static var perTurnEffortRefused = false

    /// A note in the talk that sets how hard Claude thinks from the turn
    /// before it on, without the cache starting over the way a new
    /// top-level effort would.
    private static func effortNote(_ effort: String) -> [String: Any] {
        ["role": "system", "content": [Any](), "output_config": ["effort": effort]]
    }

    /// The effort Claude answers the talk with now: the last effort note's,
    /// or the talk's own.
    private var claudeEffort: String {
        if Self.perTurnEffortRefused { return Self.talkEffort }
        for item in history.reversed() where item["role"] as? String == "system" {
            if let effort = (item["output_config"] as? [String: Any])?["effort"] as? String { return effort }
        }
        return Self.talkEffort
    }

    /// Sends to Claude. If Anthropic turns down effort notes, they come out
    /// of the talk (none was ever taken, so nothing else changes) and she
    /// carries on without them.
    private func respondWithClaude(effort: String, turn: UUID, onText: (String) -> Void) async throws -> Round {
        while true {
            do {
                return try await streamClaude(effort: effort, turn: turn, onText: onText)
            } catch let error as ClaudeError {
                guard turnID == turn, !Task.isCancelled, !lessonsTaught else { throw error }
                guard case .other(let message) = error, message.contains("output_config"), !Self.perTurnEffortRefused,
                      history.contains(where: { $0["role"] as? String == "system" && $0["output_config"] != nil }) else {
                    throw error
                }
                Self.perTurnEffortRefused = true
                Self.log.error("Anthropic turned down per-turn effort notes; every turn uses the talk's effort from now on")
            }
        }
    }

    /// A request to Claude for the talk, with `messages`.
    private func claudeBody(effort: String, maxTokens: Int, messages: [[String: Any]]) -> [String: Any] {
        var body: [String: Any] = [
            "model": talk.model?.id ?? ClaudeClient.model,
            "max_tokens": maxTokens,
            "system": talk.claudeSystem,
            "tools": talk.tools,
            "tool_choice": ["type": "auto"],
            // If the history ever doesn't match what a thinking block was
            // made with, that block is left out rather than the request failing.
            "thinking": ["type": "adaptive", "block_binding": ["prefix_mismatch_behavior": "drop_block"]] as [String: Any],
            "output_config": ["effort": effort],
            // Follow-up messages reuse the cached talk instead of paying for
            // it again (for 5 minutes after the request that last used it).
            "cache_control": ["type": "ephemeral"],
            "messages": Self.perTurnEffortRefused
                ? messages.filter { $0["role"] as? String != "system" || $0["output_config"] == nil }
                : messages,
        ]
        if talk.model?.hasServerFallback ?? true {
            // On a safety-classifier decline, retry on a fallback model in the same call.
            body["fallbacks"] = "default"
        }
        return body
    }

    /// Claude's system prompt: the part of her instructions that's the same
    /// in every talk, cached for an hour (with the tools, which come before
    /// it), then the part that changes from talk to talk. So a new talk
    /// reads the tools and most of her instructions from the cache, instead
    /// of writing them all again.
    private static func claudeSystem(fixed: String, perTalk: String) -> [[String: Any]] {
        [
            ["type": "text", "text": fixed, "cache_control": ["type": "ephemeral", "ttl": "1h"]],
            ["type": "text", "text": perTalk],
        ]
    }

    private func streamClaude(effort: String, turn: UUID, onText: (String) -> Void) async throws -> Round {
        let body = claudeBody(effort: effort, maxTokens: remainingOutput(effort, turn: turn), messages: history)
        var blocks: [Int: [String: Any]] = [:]
        var partialInputs: [Int: String] = [:]
        /// Blocks that are lessons, with their call ids: they start playing
        /// while their input streams in.
        var lessonBlocks: [Int: String] = [:]
        var stopReason: String?
        try await ClaudeClient.stream(body: body, for: .brain, turn: turn) { [weak self] event in
            guard self?.turnID == turn, !Task.isCancelled else { return }
            switch event["type"] as? String {
            case "content_block_start":
                guard let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { return }
                blocks[index] = block
                switch block["type"] as? String {
                case "tool_use", "server_tool_use":
                    let name = block["name"] as? String ?? ""
                    self?.status = PalTools.status(for: name)
                    self?.pausedForTools()
                    if name == PalLesson.toolName, let id = block["id"] as? String {
                        lessonBlocks[index] = id
                        _ = self?.lesson(for: id)
                    }
                case "text": self?.status = nil
                default: break
                }
            case "content_block_delta":
                guard let index = event["index"] as? Int,
                      let delta = event["delta"] as? [String: Any],
                      var block = blocks[index] else { return }
                switch delta["type"] as? String {
                case "text_delta":
                    block["text"] = (block["text"] as? String ?? "") + (delta["text"] as? String ?? "")
                    blocks[index] = block
                    self?.status = nil
                    onText(Self.visibleText(of: blocks))
                case "thinking_delta":
                    block["thinking"] = (block["thinking"] as? String ?? "") + (delta["thinking"] as? String ?? "")
                    blocks[index] = block
                case "signature_delta":
                    block["signature"] = (block["signature"] as? String ?? "") + (delta["signature"] as? String ?? "")
                    blocks[index] = block
                case "citations_delta":
                    if let citation = delta["citation"] {
                        block["citations"] = (block["citations"] as? [Any] ?? []) + [citation]
                        blocks[index] = block
                    }
                case "input_json_delta":
                    let json = delta["partial_json"] as? String ?? ""
                    partialInputs[index, default: ""] += json
                    if let id = lessonBlocks[index] {
                        self?.lessons[id]?.feed(json)
                    }
                default:
                    break
                }
            case "content_block_stop":
                // Tool inputs arrive as JSON fragments; parse them once complete.
                guard let index = event["index"] as? Int, let json = partialInputs.removeValue(forKey: index) else { return }
                if let id = lessonBlocks[index] {
                    self?.lessons[id]?.finish(arguments: json)
                }
                if let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] {
                    blocks[index]?["input"] = input
                } else if !json.trimmingCharacters(in: .whitespaces).isEmpty {
                    blocks[index]?["input"] = [String: Any]()
                    blocks[index]?["_invalidInput"] = json
                }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
                    stopReason = reason
                }
            default:
                break
            }
        }
        let content = Self.echoable(blocks.sorted { $0.key < $1.key }.map(\.value))
        var round = Round(items: [], calls: [])
        let calls = content.filter { $0["type"] as? String == "tool_use" }.map { block -> Call in
            let input = block["input"] as? [String: Any] ?? [:]
            let arguments = (try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return Call(id: block["id"] as? String ?? "", name: block["name"] as? String ?? "", arguments: arguments, invalid: block["_invalidInput"] as? String)
        }
        let echoed = content.map { block -> [String: Any] in
            var block = block
            block.removeValue(forKey: "_invalidInput")
            return block
        }
        if !echoed.isEmpty { round.items = [["role": "assistant", "content": echoed]] }
        switch stopReason {
        case "tool_use":
            round.calls = calls
        case "pause_turn":
            // A long web search paused; sending the history again resumes it.
            round.goOn = true
        case "refusal":
            round.note = "(I can't help with that one.)"
        case "max_tokens":
            return interruptedRound(text: Self.visibleText(of: blocks), note: "(My answer got cut off. Ask me to go on.)")
        default:
            break
        }
        return round
    }

    private static func visibleText(of blocks: [Int: [String: Any]]) -> String {
        blocks.sorted { $0.key < $1.key }
            .compactMap { $0.value["type"] as? String == "text" ? $0.value["text"] as? String : nil }
            .joined()
    }

    /// An answer as it's sent back. After a mid-answer fallback, the
    /// model-internal blocks from before the last `fallback` block are left
    /// out (thinking, tool calls, and server tool calls without their
    /// results), as the API asks; the `fallback` block stays where it was.
    private static func echoable(_ blocks: [[String: Any]]) -> [[String: Any]] {
        guard let boundary = blocks.lastIndex(where: { $0["type"] as? String == "fallback" }) else { return blocks }
        let answeredServerCalls = Set(blocks.compactMap { $0["tool_use_id"] as? String })
        return blocks.enumerated().compactMap { index, block in
            if index >= boundary { return block }
            switch block["type"] as? String {
            case "thinking", "redacted_thinking", "tool_use":
                return nil
            case "server_tool_use":
                return answeredServerCalls.contains(block["id"] as? String ?? "") ? block : nil
            default:
                return block
            }
        }
    }

    /// Claude's tools: hers as Claude tools, plus web search and web fetch
    /// (with filtering where supported), and code execution. The
    /// filtering web tools run code themselves, so those models get no
    /// second code tool (Anthropic advises against two).
    private static func claudeTools(_ definitions: [[String: Any]], filteringWebTools: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = filteringWebTools
            ? [
                ["type": "web_search_20260209", "name": "web_search", "max_uses": 5],
                ["type": "web_fetch_20260209", "name": "web_fetch"],
            ]
            : [
                ["type": "web_search_20250305", "name": "web_search", "max_uses": 5],
                ["type": "web_fetch_20250910", "name": "web_fetch"],
                ["type": "code_execution_20260521", "name": "code_execution"],
            ]
        for tool in definitions where tool["type"] as? String == "function" {
            guard let name = tool["name"] as? String, let parameters = tool["parameters"] else { continue }
            tools.append([
                "name": name,
                "description": tool["description"] as? String ?? "",
                "input_schema": parameters,
                "eager_input_streaming": true,
            ])
        }
        return tools
    }

    // MARK: Summing up a long talk

    /// Once she reads this much for a request (her instructions and tools,
    /// included), the talk is summed up after her answer, and
    /// the summary takes the place of the messages it covers. So every
    /// later request reads less and answers sooner, and when the cache has
    /// run out (Memor was in the background) writing it again costs less.
    private static let compactAt = 56_000

    /// The most the summary request may think and write.
    private static let compactionMaxTokens = 8_192

    @ObservationIgnored private var compactionTask: Task<Void, Never>?
    /// A summary that came back. It goes in when she isn't answering.
    @ObservationIgnored private var pendingCompaction: PendingCompaction?

    private struct PendingCompaction {
        /// The `compaction` block, exactly as it came back.
        let block: [String: Any]
        /// It sums up the first this many history items.
        let covers: Int
        /// Your messages up to then.
        let turns: Int
        let talkID: UUID
        /// What the talk read before it, for the log.
        let context: Int
        let seconds: TimeInterval
        let cost: Double
    }

    /// What the summary keeps. The summarizer is her (same model and
    /// instructions), so it's written as notes to herself.
    private static let compactionInstructions = """
    Sum up this study talk so far, so it can go on from your summary instead of the full transcript. The summary replaces every message before it, including the pictures of pages, which will be gone; the next message brings fresh pictures of what's on screen, and what you remember about each notebook or PDF again. Don't call any tools. Reply with the summary text only.

    Write it as notes to yourself, in the language the student uses with you (keep terms in the language they appeared in). Keep everything you'd need to carry on without a seam:
    - What they're studying: the subject, the notebook or PDF and the pages or sections you worked on (with the short ids used in the messages), and where they are now.
    - What you explained or taught, how far you got, and what's left: the key points, definitions, formulas, worked steps, results and numbers exactly as you gave them, so later answers agree with them.
    - What they understood, what they got wrong or stayed confused about, and how you could tell.
    - Their open questions and requests, and anything you said you'd do next.
    - How they asked you to work in this talk (where to write or not, how much, which language, a format), as instructions that still apply, if they do.
    - What you put on their pages: what it was, on which page and where (ids and places as the tool results gave them), so they can refer to it ("make that green", "move it up") and you can find it.
    - Anything else from the talk they'd expect you to remember a few minutes from now.

    Leave out greetings, small talk, and what's already in your instructions. Prioritize unresolved work and exact results. Aim for under 2,000 words.
    """

    /// Sums up the talk in the background if it's grown long. Her answer
    /// is already showing; the summary goes in when it's back, or after
    /// her answer to a message you send meanwhile.
    private func compactIfLong() {
        if talk.mind == .openAI {
            // Never split a call from its result. Refresh the workspace
            // on the next message since older screen context may be gone.
            if let compact = PalGPTContext.compact(history, large: talk.lastContext >= Self.compactAt) {
                history = compact
                talk.seen = [:]
                talk.briefed = []
                talk.recentRevision = nil
                talk.lastContext = 0
            }
            return
        }
        guard talk.mind == .claude, talk.lastContext >= Self.compactAt, talk.compactionFailures < 2,
              compactionTask == nil, pendingCompaction == nil,
              // A finished answer or all results of a completed lesson.
              let last = history.last,
              last["role"] as? String == "assistant" ||
                (last["content"] as? [[String: Any]])?.first?["type"] as? String == "tool_result" else { return }
        let covers = history.count
        let turns = talk.userTurns
        let talkID = talk.id
        let context = talk.lastContext
        let starting = "Talk \(Self.short(talkID)) reads \(AIUsageFormat.tokens(context)): summing up its \(covers) items"
        Self.log.notice("\(starting, privacy: .public)")
        compactionTask = Task { [weak self] in
            guard let self, self.talk.id == talkID, self.history.count >= covers else { return }
            // The same model, instructions, tools and thinking as the talk,
            // so it reads the talk from the cache.
            var body = self.claudeBody(effort: Self.talkEffort, maxTokens: Self.compactionMaxTokens, messages: Array(self.history.prefix(covers)))
            body.removeValue(forKey: "fallbacks")
            body["compaction"] = ["type": "summarize", "instructions": Self.compactionInstructions]
            let tag = UUID()
            let began = Date.now
            var block: [String: Any]?
            var stopReason: String?
            var failure: Error?
            do {
                // Streamed, so a long summary doesn't time out. The block
                // comes whole, in its start event.
                try await ClaudeClient.stream(body: body, for: .brain, turn: tag) { event in
                    switch event["type"] as? String {
                    case "content_block_start":
                        if let found = event["content_block"] as? [String: Any], found["type"] as? String == "compaction" {
                            block = found
                        }
                    case "message_delta":
                        if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
                    default:
                        break
                    }
                }
            } catch {
                failure = error
            }
            guard self.talk.id == talkID, !Task.isCancelled else { return }
            self.compactionTask = nil
            let cost = AIUsageStore.shared.turnTotals(tag).cost
            self.talk.cost += cost
            let name = Self.short(talkID)
            if let failure {
                // A busy or unreachable API: try again after her next answer.
                if let error = failure as? ClaudeError {
                    switch error {
                    case .overloaded, .rateLimited, .network: break
                    default: self.talk.compactionFailures += 1
                    }
                } else {
                    self.talk.compactionFailures += 1
                }
                let reason = failure.localizedDescription
                Self.log.error("Talk \(name, privacy: .public) wasn't summed up: \(reason, privacy: .public)")
                return
            }
            guard stopReason == "compaction", let block, block["content"] is String else {
                self.talk.compactionFailures += 1
                let reason = stopReason ?? "none"
                Self.log.error("Talk \(name, privacy: .public) wasn't summed up: no summary came back (stop reason \(reason, privacy: .public))")
                return
            }
            self.pendingCompaction = PendingCompaction(
                block: block, covers: covers, turns: turns, talkID: talkID,
                context: context, seconds: Date.now.timeIntervalSince(began), cost: cost
            )
            if !self.isWorking { self.applyCompaction() }
        }
    }

    /// Puts the summary in place of the messages it covers. What came
    /// after them (a message you sent while it was being written, and her
    /// answer) stays after it, as it was.
    private func applyCompaction() {
        guard let pending = pendingCompaction else { return }
        pendingCompaction = nil
        guard pending.talkID == talk.id, history.count >= pending.covers else { return }
        let kept = history.count - pending.covers
        let summary: [String: Any] = ["role": "assistant", "content": [pending.block]]
        history = [summary] + history[pending.covers...]
        // The pictures and memory notes it covered are gone from the talk,
        // so the next message brings them again.
        talk.seen = talk.seen.filter { $0.value.turn > pending.turns }
        talk.briefed = []
        talk.recentRevision = nil
        talk.lastContext = 0
        let characters = (pending.block["content"] as? String)?.count ?? 0
        let line = "Talk \(Self.short(talk.id)) summed up in " + String(format: "%.0fs", pending.seconds)
            + ": \(AIUsageFormat.tokens(pending.context)) read before, \(pending.covers) items became a summary of \(characters) characters, \(kept) kept after it, "
            + String(format: "$%.4f", pending.cost)
        Self.log.notice("\(line, privacy: .public)")
    }

    // MARK: History items

    private static func userMessage(_ parts: [Part], for mind: PalMind) -> [String: Any] {
        let content: [[String: Any]] = parts.map { part in
            switch (part, mind) {
            case (.text(let text), .openAI): ["type": "input_text", "text": text]
            case (.image(let jpeg, let detail), .openAI): ["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": detail]
            case (.text(let text), .claude): ["type": "text", "text": text]
            case (.image(let jpeg, _), .claude): ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
            }
        }
        return ["role": "user", "content": content]
    }

    /// The results of the tools she called, in the talk's format: one item
    /// per call for GPT, one message with every result for Claude.
    private func toolResults(_ outputs: [(call: Call, outcome: PalTools.Outcome)]) -> [[String: Any]] {
        switch talk.mind {
        case .claude:
            let results: [[String: Any]] = outputs.map { call, outcome in
                ["type": "tool_result", "tool_use_id": call.id, "content": Self.claudeContent(outcome.output), "is_error": outcome.isError]
            }
            return results.isEmpty ? [] : [["role": "user", "content": results]]
        case .openAI, nil:
            return outputs.map { call, outcome in
                ["type": "function_call_output", "call_id": call.id, "output": outcome.output]
            }
        }
    }

    /// A tool's output (text, or `input_text` and `input_image` parts) as
    /// Claude tool-result content.
    private static func claudeContent(_ output: Any) -> Any {
        guard let parts = output as? [[String: Any]] else { return output as? String ?? "" }
        return parts.compactMap { part -> [String: Any]? in
            switch part["type"] as? String {
            case "input_text":
                return ["type": "text", "text": part["text"] as? String ?? ""]
            case "input_image":
                let url = part["image_url"] as? String ?? ""
                guard let comma = url.firstIndex(of: ",") else { return nil }
                let data = String(url[url.index(after: comma)...])
                return ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]]
            default:
                return nil
            }
        }
    }

    // MARK: The reply

    private func reply(_ id: Message.ID) -> String {
        messages.first { $0.id == id }?.text ?? ""
    }

    /// Shows her reply as it is now (with any lesson's lines), and hands it
    /// on as it's read out. `voicedChanged` false: only a lesson's line was
    /// added, which the lesson says itself.
    private func showReply(id: Message.ID, voicedChanged: Bool = true) {
        guard let index = messages.lastIndex(where: { $0.id == id }) else { return }
        if firstOutputAt == nil { firstOutputAt = .now }
        messages[index].text = replyParts.shownReply
        if voicedChanged { onReply?(replyParts.voicedReply, false) }
    }

    /// She stopped writing to use a tool: what she wrote so far can be
    /// said now, rather than after the tool, which can take a minute.
    private func pausedForTools() {
        if firstOutputAt == nil { firstOutputAt = .now }
        guard isWorking, let last = messages.last, last.role == .pal else { return }
        onPause?(replyParts.voicedReply)
    }

    /// You stopped her: the history keeps what she finished (your message
    /// and any tools she'd run), and what she'd said so far stays on screen.
    private func stop(replyID: Message.ID, settled: Int, historyCount: Int, before: Talk) {
        endLessons()
        // A follow-up can be just "the second peak". Retain its referent,
        // including the original picture, without replaying it as a command.
        let keep = keepInterruptedQuestion ? max(settled, historyCount + 1) : settled
        if history.count > keep { history.removeSubrange(keep...) }
        if keepInterruptedQuestion {
            let partial = settled == historyCount ? replyParts.shownReply : replyParts.text
            let note = "[Interrupted by the student. Use this exchange as context. Follow their next message and do not repeat completed actions.]"
            let content = partial.isEmpty ? note : String(partial.suffix(2_000)) + "\n" + note
            history.append(["role": "assistant", "content": content])
        } else if settled == historyCount {
            talk.seen = before.seen
            talk.recentRevision = before.recentRevision
            talk.briefed = before.briefed
            talk.userTurns = before.userTurns
            if isCheckingIn {
                // A check-in cut short before she did anything: gone.
                if let start = checkInStart { lastMessageAt = start.lastMessageAt }
                if let index = messages.firstIndex(where: { $0.id == replyID }), index > 0, messages[index - 1].isCheckIn {
                    messages.remove(at: index - 1)
                }
                messages.removeAll { $0.id == replyID }
                onReply?("", true)
                return
            }
        }
        if let index = messages.firstIndex(where: { $0.id == replyID }) {
            if messages[index].isCheckIn, Self.isQuiet(messages[index].text) {
                messages.remove(at: index)
            } else if messages[index].text.isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].text += " …"
            }
        }
        let kept = messages.contains { $0.id == replyID }
        onReply?(kept ? replyParts.voicedReply + " …" : "", true)
    }

    /// Something went wrong. If she hadn't done anything yet, Try Again
    /// sends your message again; if she had (`didSomething`: a lesson
    /// already played some of its steps), what she did is kept and you can
    /// ask her to go on, so nothing is done twice.
    private func fail(_ message: String, replyID: Message.ID, settled: Int, historyCount: Int, before: Talk, retry: Retry, didSomething: Bool = false) {
        if retry.checkIn {
            // Nobody asked, so nobody sees it fail: what she finished stays.
            if history.count > settled { history.removeSubrange(settled...) }
            if settled == historyCount {
                settleQuietCheckIn(replyID: replyID, historyCount: historyCount, before: before)
            } else if let index = messages.firstIndex(where: { $0.id == replyID }), Self.isQuiet(messages[index].text) {
                messages.remove(at: index)
            }
            onReply?("", true)
            return
        }
        if history.count > settled { history.removeSubrange(settled...) }
        if settled == historyCount, !didSomething {
            if history.count > historyCount { history.removeSubrange(historyCount...) }
            talk.seen = before.seen
            talk.recentRevision = before.recentRevision
            talk.briefed = before.briefed
            talk.userTurns = before.userTurns
            messages.removeAll { $0.id == replyID }
            errorText = message
            pendingRetry = retry
            canRetry = true
        } else {
            if let index = messages.firstIndex(where: { $0.id == replyID }), messages[index].text.isEmpty {
                messages.remove(at: index)
            }
            errorText = message + " What I'd done so far is kept; ask me to go on."
        }
        onReply?("", true)
    }
}

#if DEBUG && targetEnvironment(simulator)
extension PalBrain {
    /// A short talk for screenshots of her chat card (see `DemoSeeder`).
    func showDemoChat() {
        messages = [
            Message(role: .student, text: "can you quiz me on the organelles before friday?"),
            Message(role: .pal, text: "Ooh, yes! 🌸 First one: which organelle is the cell's power plant, and what does it make?"),
            Message(role: .student, text: "mitochondria, they make ATP"),
            Message(role: .pal, text: "Spot on! That's why your muscle cells are packed with them. Next: which one packs proteins and ships them out?"),
            Message(role: .student, text: "golgi?"),
            Message(role: .pal, text: "Yes! Two for two. I ticked them on your Exam Review page. Ready for a harder one about the ER?"),
        ]
    }
}
#endif
