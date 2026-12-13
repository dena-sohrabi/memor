import SwiftUI
import UserNotifications

/// The one study pal in Memor, shared by every window: her mind
/// (`PalBrain`), her ears (`StudyPalListener`), her voice
/// (`StudyPalSpeaker`), live calls with her (`PalCall`), and the state of
/// her chat card.
///
/// - Hold her and let go to pick Voice or Chat.
/// - Voice: tap her to talk. With a Live server set up, that's a live
///   call: just talk, and she answers right away; anything about your
///   pages goes to her mind, and she says its answer. Tap her again to
///   hang up. Without one, it's a voice message: talk, then tap again to
///   send, and she says her reply out loud. Either way no words show on
///   screen, except a thought bubble over her head while she uses a tool
///   ("Creating an image…").
/// - Chat: she only writes. A compose box sits beside her, and her replies
///   show in her chat card.
/// - Circle something on a page and it goes to her right away, or with the
///   voice message you're in the middle of.
/// - She's always there, in the window you're using.
/// - Now and then she checks in on her own, at a good moment (you turned
///   a PDF page, or stopped writing): she steps in only when something
///   would really help, and otherwise stays quiet (`PalCheckIns`).
@MainActor
@Observable
final class Pal {
    static let shared = Pal()

    let brain = PalBrain()
    let speaker = StudyPalSpeaker()
    let listener = StudyPalListener()
    let call = PalCall()
    let checkIns = PalCheckIns()

    /// Her chat card is open.
    var isPaletteOpen = false
    /// Waiting for you to circle something on a page.
    private(set) var isCircling = false
    /// Something circled, waiting to go with your next message.
    private(set) var attachedCircle: PalCircle?

    nonisolated static let modeKey = "studyPal.mode"

    /// Voice or Chat, from the menu you get by holding her. Voice: you
    /// talk to her by tapping her, she answers out loud, and nothing shows
    /// as text (her card stays closed). Chat: she only writes, for when you
    /// can't talk out loud; a compose box sits beside her, and tapping her
    /// puts the cursor in it.
    var isVoiceMode = (UserDefaults.standard.string(forKey: Pal.modeKey) ?? "voice") != "chat" {
        didSet {
            UserDefaults.standard.set(isVoiceMode ? "voice" : "chat", forKey: Self.modeKey)
            if isVoiceMode {
                // The talk carries on; it just isn't shown.
                isPaletteOpen = false
            } else {
                hush()
                call.end()
            }
        }
    }

    /// Asks the compose box beside her to put the cursor in its field
    /// (Chat mode).
    private(set) var typingRequests = 0

    /// She can think: there's a key for her mind (Claude or GPT).
    private(set) var hasKey = PalMind.current != nil
    /// A Live server is set up: tapping her in Voice mode calls her.
    private(set) var hasLiveCalls = LiveServerStore.isSetUp

    /// A key was added or removed, her mind changed, or the Live server
    /// was set up or removed, in Settings. Your next message starts a new
    /// talk with it (`PalBrain.send`).
    func keyChanged() {
        let hasKey = PalMind.current != nil
        let hasLiveCalls = LiveServerStore.isSetUp
        if hasKey != self.hasKey { self.hasKey = hasKey }
        if hasLiveCalls != self.hasLiveCalls { self.hasLiveCalls = hasLiveCalls }
    }

    /// A message, on its way to her.
    private struct Outgoing {
        let text: String
        let spoken: Bool
        let circle: PalCircle?
        /// In a call, the hand-off it answers.
        var delegation: String?
        /// Not from you: a check-in she makes on her own (`PalCheckIns`).
        var checkIn = false
        /// Not from you: a note from Memor she answers (`tell`).
        var note = false
    }

    /// When you last talked to her, typed, or circled something.
    @ObservationIgnored private(set) var lastTalkedAt = Date.distantPast

    /// Where the reply being written goes in a call.
    private enum CallReply {
        /// To the hand-off it answers.
        case delegation(String)
        /// Said on its own (a circle, or Try Again, in a call).
        case say
    }

    /// The reply being written is read out loud.
    @ObservationIgnored private var speaksReply = false
    /// The reply being written is said in the call.
    @ObservationIgnored private var callReply: CallReply?
    /// In a call, how much of the reply (as read out, in characters) the
    /// call has been given to say: it says her reply a sentence or so at a
    /// time as she writes it, not all at once at the end.
    @ObservationIgnored private var callSaid = 0
    /// In a call, something of this answer was said (her words or a
    /// lesson's lines), so a hand-off isn't left waiting in silence.
    @ObservationIgnored private var callSpoke = false
    /// What the call says, one piece after another: the last piece given
    /// to it, which the next waits for.
    @ObservationIgnored private var callVoice: Task<Void, Never>?
    /// Goes up when she's stopped, so pieces still waiting aren't said.
    @ObservationIgnored private var callVoiceGeneration = 0
    /// Sent while she was still answering: it goes once she's stopped.
    @ObservationIgnored private var queued: Outgoing?
    /// The message she's answering now.
    @ObservationIgnored private var inFlight: Outgoing?
    @ObservationIgnored private weak var circlingPage: PalPage?

    private init() {
        brain.onReply = { [weak self] text, isComplete in
            guard let self else { return }
            // A check-in is said out loud only once she's decided to say
            // something, so "(quiet)" is never spoken.
            if self.inFlight?.checkIn == true, self.callReply == nil, !self.speaksReply,
               self.isVoiceMode, self.speaker.isAvailable, !PalBrain.isQuiet(text) {
                self.speaksReply = true
                self.speaker.begin(answering: "")
            }
            if isComplete { self.inFlight = nil }
            if let reply = self.callReply {
                // In a call, her answer is said as she writes it, a
                // sentence or so at a time, so the call never sits in
                // silence until she's done.
                if isComplete {
                    self.callReply = nil
                    self.finishInCall(text, reply)
                } else {
                    self.sayInCall(text, reply, all: false)
                }
            } else if self.speaksReply {
                self.speaker.feed(text, isComplete: isComplete)
                if isComplete { self.speaksReply = false }
            }
            if isComplete, let next = self.queued {
                self.queued = nil
                // Once this answer has wound down.
                Task { self.deliver(next) }
            }
        }
        // What she wrote before using a tool ("Let me show you on the
        // board.") is said right away, in the call too, not after the
        // tool, which can take a while.
        brain.onPause = { [weak self] text in
            guard let self, !PalBrain.isQuiet(text) || self.inFlight?.checkIn != true else { return }
            if let reply = self.callReply {
                self.sayInCall(text, reply, all: true)
                return
            }
            guard self.speaksReply else { return }
            self.speaker.feed(text, isComplete: false, isPausing: true)
        }
        // A lesson's lines, one at a time, as she writes: said out loud in
        // Voice mode, said in the call in a call, and only shown in Chat.
        brain.willSpeakLesson = { [weak self] in
            guard let self else { return false }
            return self.speaksReply || self.callReply != nil ||
                (self.inFlight?.checkIn == true && self.isVoiceMode && self.speaker.isAvailable)
        }
        brain.onLessonLine = { [weak self] line, voicedSoFar, clock in
            guard let self else { return false }
            if let reply = self.callReply, self.call.isOn {
                // After anything she said before it, in order.
                self.sayInCall(voicedSoFar, reply, all: true)
                await self.queueInCall(line, reply, clock: clock).value
                return true
            }
            // A check-in is said out loud once she decides to say something.
            if self.inFlight?.checkIn == true, !self.speaksReply, self.callReply == nil,
               self.isVoiceMode, self.speaker.isAvailable {
                self.speaksReply = true
                self.speaker.begin(answering: "")
            }
            guard self.speaksReply else { return false }
            await self.speaker.finishedSaying()
            guard !Task.isCancelled, self.speaksReply else { return false }
            self.speaker.sayLine(line, clock: clock)
            await self.speaker.finishedSaying()
            return true
        }
        listener.onHeard = { [weak self] text in
            self?.send(text, spoken: true)
        }
        // What you're studying goes along when you talk, so its words are
        // heard right.
        listener.context = {
            let pages = PalWorkspace.shared.visiblePages
            let text = pages.map { $0.palVocabularyText() }.joined(separator: "\n")
            var seen = Set<String>()
            let titles = pages.map(\.palItemTitle).filter { seen.insert($0).inserted }
            let name = StudyPalCharacter.name
            return SpeechContext(
                keywords: SpeechVocabulary.hints(from: text, name: name, selection: PalWorkspace.shared.focusedPage?.palSelection ?? ""),
                prompt: SpeechVocabulary.prompt(name: name, studying: titles)
            )
        }
        call.context = listener.context
        call.onPreview = { [weak self] in self?.brain.preparePage() }
        call.onStudentSpeech = { [weak self] in
            guard let self else { return }
            self.brain.preparePage()
            self.dropQueuedSpeech()
            if self.brain.isWorking, self.brain.pendingChoice == nil, self.callReply != nil {
                self.interrupt(keepingQuestion: true)
            }
        }
        call.onDelegate = { [weak self] id, request in
            self?.answerInCall(id, request: request)
        }
        call.isMindWorking = { [weak self] in
            self?.brain.isWorking ?? false
        }
        UNUserNotificationCenter.current().delegate = PalNotificationDelegate.shared
        checkIns.start(for: self)
        // The keys are only readable while the iPad is unlocked, and iCloud
        // can wake Memor while it's locked, so she'd think there's no key
        // and every tap would open Settings. Look again once it's unlocked
        // and whenever Memor comes to the front.
        for name in [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Pal.shared.keyChanged() }
            }
        }
    }

    // MARK: Talking

    /// Sends a message to her, with anything circled. If she's in the
    /// middle of an answer, she stops and takes this one instead.
    func send(_ text: String, spoken: Bool = false, delegation: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || attachedCircle != nil else { return }
        StudyClock.shared.talkedToPal()
        lastTalkedAt = .now
        // Answering options she showed isn't a new message.
        if brain.pendingChoice != nil, attachedCircle == nil {
            brain.answerChoice(saying: text)
            return
        }
        var message = Outgoing(text: text, spoken: spoken, circle: attachedCircle, delegation: delegation)
        attachedCircle = nil
        if brain.isCheckingIn {
            // You come first: her check-in gives way.
            queued = message
            interrupt()
            return
        }
        if brain.isWorking {
            // An interrupted question stays in history as a separate turn.
            // Only combine fragments still waiting to be sent.
            if let earlier = queued, !earlier.note {
                message = Outgoing(
                    text: [earlier.text, message.text].filter { !$0.isEmpty }.joined(separator: "\n"),
                    spoken: earlier.spoken || message.spoken,
                    circle: message.circle ?? earlier.circle,
                    delegation: message.delegation ?? earlier.delegation
                )
            }
            queued = message
            interrupt(keepingQuestion: true)
        } else {
            deliver(message)
        }
    }

    func recheck(_ message: PalBrain.Message) {
        guard attachedCircle == nil, let review = brain.reviewRequest(for: message) else { return }
        attachedCircle = review.circle
        send(review.text)
    }

    /// Try Again, read aloud if the message was a voice message (said in
    /// the call, if one's on).
    func retry() {
        guard brain.canRetry, !brain.isWorking else { return }
        if call.isOn {
            speaksReply = false
            callReply = .say
        } else {
            callReply = nil
            speaksReply = isVoiceMode && speaker.isAvailable
            if speaksReply { speaker.begin(answering: "") }
        }
        startCallReply()
        brain.retry()
    }

    private func deliver(_ message: Outgoing) {
        guard !brain.isWorking else {
            if !message.checkIn { queued = message }
            return
        }
        if message.checkIn {
            // Said out loud (in Voice mode) only once she decides to say
            // something: see `brain.onReply`.
            speaksReply = false
            callReply = nil
            inFlight = message
            brain.send(message.text, spoken: false, checkIn: true)
            if !brain.isWorking { inFlight = nil }
            return
        }
        if call.isOn {
            // In a call, the call says it.
            speaksReply = false
            speaker.stop()
            callReply = message.delegation.map { .delegation($0) } ?? .say
        } else {
            // In Voice mode she says every reply out loud; in Chat mode, none.
            callReply = nil
            speaksReply = isVoiceMode && speaker.isAvailable
            if speaksReply {
                speaker.begin(answering: message.text)
            } else {
                speaker.stop()
            }
        }
        inFlight = message
        startCallReply()
        brain.send(message.text, circle: message.circle, spoken: message.spoken, note: message.note)
        // It didn't start (no key for her mind): the call hears why, now,
        // since no answer is coming.
        if !brain.isWorking, let reply = callReply {
            callReply = nil
            inFlight = nil
            finishInCall("", reply)
        }
    }

    /// Stops her: her answer and her voice. In a call, the stopped answer
    /// goes nowhere (a newer hand-off gets the next one).
    func interrupt() { interrupt(keepingQuestion: false) }

    private func interrupt(keepingQuestion: Bool) {
        speaksReply = false
        callReply = nil
        dropQueuedSpeech()
        speaker.stop()
        brain.cancel(keepingQuestion: keepingQuestion)
    }

    private func dropQueuedSpeech() {
        callVoice?.cancel()
        callVoiceGeneration += 1
        callVoice = nil
    }

    // MARK: Checking in

    /// Whether now is a time she could check in: she has a mind, and
    /// nothing's going on with her (no answer, call, recording, circling,
    /// options or voice).
    var isFreeToCheckIn: Bool {
        hasKey && !brain.isWorking && brain.pendingChoice == nil && queued == nil
            && !call.isOn && !listener.isListening && !listener.isTranscribing
            && !speaker.isTalking && !isCircling && attachedCircle == nil
    }

    /// Lets her look at what you're doing and decide on her own whether to
    /// step in. `note`: what's happening, for her (`PalCheckIns`).
    func checkIn(_ note: String) {
        guard isFreeToCheckIn else { return }
        deliver(Outgoing(text: note, spoken: false, circle: nil, checkIn: true))
    }

    /// Tells her something that happened in Memor and needs her, like a
    /// practice sheet you finished. The note never shows; she answers it as
    /// she would a message (out loud in Voice mode). If she's busy, it goes
    /// once she's done.
    func tell(_ note: String) {
        let message = Outgoing(text: note, spoken: false, circle: nil, note: true)
        if brain.isCheckingIn {
            queued = message
            interrupt()
        } else {
            deliver(message)
        }
    }

    // MARK: Calls

    /// You tapped her in Voice mode, with a Live server set up: she picks up.
    func startCall() {
        lastTalkedAt = .now
        if brain.isCheckingIn { interrupt() }
        // An answer to a voice message still on its way: the call says it.
        if brain.isWorking, speaksReply {
            callReply = .say
            startCallReply()
        }
        hush()
        listener.cancel()
        dropQueuedSpeech()
        call.start()
    }

    /// You tapped her again, or switched to Chat: she hangs up.
    func endCall() {
        dropQueuedSpeech()
        call.end()
    }

    /// In the call, she handed what you said to her mind.
    private func answerInCall(_ id: String, request: String) {
        guard !request.isEmpty else {
            if brain.isWorking, case .delegation = callReply {
                // The same thing again: the answer that's coming goes here.
                callReply = .delegation(id)
            } else {
                call.answer("I didn't catch that. Could you say it again?", for: id)
            }
            return
        }
        // Answering options she showed: the turn that showed them goes on.
        if brain.pendingChoice != nil {
            callReply = .delegation(id)
            brain.answerChoice(saying: request)
            return
        }
        dropQueuedSpeech()
        send(request, spoken: true, delegation: id)
    }

    /// A new answer for the call: nothing of it said yet.
    private func startCallReply() {
        callSaid = 0
        callSpoke = false
    }

    /// Gives the call what it hasn't said yet of her reply (`text`, as read
    /// out so far): its whole sentences, or with `all`, all of it (she
    /// stopped writing to use a tool, or she's done).
    private func sayInCall(_ text: String, _ reply: CallReply, all: Bool) {
        guard call.isOn, text.count > callSaid else { return }
        let rest = String(text.dropFirst(callSaid))
        var piece = all ? rest : Self.wholeSentences(of: rest)
        // The first complete clause can play while the rest of a long
        // sentence streams. Later pieces wait for sentence boundaries.
        if !all, callSaid == 0, piece.isEmpty, let end = StudyPalSpeaker.firstBreak(in: rest[...]) {
            piece = String(rest[..<end])
        }
        guard !piece.isEmpty else { return }
        callSaid += piece.count
        guard !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        queueInCall(piece, reply)
    }

    /// Has the call say `text` once it's said what came before, and
    /// returns once it has. Stopping her drops what's still waiting.
    @discardableResult
    private func queueInCall(_ text: String, _ reply: CallReply, clock: PalLessonClock? = nil) -> Task<Void, Never> {
        callSpoke = true
        let previous = callVoice
        let generation = callVoiceGeneration
        let piece = Task { [weak self] in
            await previous?.value
            guard let self, self.callVoiceGeneration == generation, self.call.isOn else { return }
            self.call.beginPiece(text, clock: clock)
            switch reply {
            case .delegation(let id): self.call.answer(text, for: id)
            case .say: self.call.say(text)
            }
            await self.call.finishedSaying { self.callVoiceGeneration == generation }
        }
        callVoice = piece
        return piece
    }

    /// The start of `text` up to the end of its last whole sentence
    /// (with the space after it), or nothing if no sentence has ended yet.
    private static func wholeSentences(of text: String) -> String {
        var end: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "\n" {
                end = next
            } else if ".!?…؟".contains(character), next < text.endIndex, text[next].isWhitespace {
                end = text.index(after: next)
            }
            index = next
        }
        return end.map { String(text[..<$0]) } ?? ""
    }

    /// Her mind's answer, finished: the call says what it hasn't yet. If
    /// the call ended while her mind worked, that's read out loud instead
    /// (Voice mode shows no words, so it would be lost).
    private func finishInCall(_ text: String, _ reply: CallReply) {
        // Stopped for something newer: that one gets the answer.
        if text.hasSuffix(" …") { return }
        guard call.isOn else {
            let rest = text.count > callSaid ? String(text.dropFirst(callSaid)) : ""
            if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isVoiceMode, speaker.isAvailable {
                speaker.begin(answering: "")
                speaker.feed(rest, isComplete: true)
            }
            return
        }
        sayInCall(text, reply, all: true)
        if text.isEmpty, let error = brain.errorText {
            queueInCall("That didn't work. " + error, reply)
            return
        }
        // A hand-off always gets an answer, or the call waits in silence.
        guard !callSpoke, case .delegation = reply else { return }
        queueInCall("There you go.", reply)
    }

    /// Stops her voice, and lets her finish writing.
    func hush() {
        speaksReply = false
        speaker.stop()
    }

    /// Puts the cursor in the compose box beside her (Chat mode).
    func startTyping() {
        typingRequests += 1
    }

    // MARK: Voice messages

    /// You tapped the mic in her card, or tapped her in Voice mode without
    /// a Live server: she listens until you tap again to send
    /// (`finishRecording`), however long you pause.
    func startRecording() {
        lastTalkedAt = .now
        if brain.isWorking, brain.pendingChoice == nil { interrupt(keepingQuestion: true) }
        hush()
        if isVoiceMode { speaker.warmUp() }
        brain.preparePage()
        listener.start()
    }

    /// You tapped again: what you said is sent once it's worked out.
    func finishRecording() {
        listener.release()
    }

    func cancelRecording() {
        listener.cancel()
    }

    // MARK: Circling

    /// The next loop you draw on `page` (or the page you're using) goes to her.
    func startCircling(on page: PalPage? = nil) {
        guard let page = page ?? PalWorkspace.shared.focusedPage else { return }
        circlingPage?.palStopCircling()
        circlingPage = page
        brain.preparePage(page)
        if isVoiceMode, !call.isOn { speaker.warmUp() }
        page.palStartCircling()
        isCircling = true
    }

    func stopCircling() {
        circlingPage?.palStopCircling()
        circlingPage = nil
        isCircling = false
    }

    /// You drew a loop: it goes to her right away, unless you're in the
    /// middle of a voice message (then it goes with it). In Chat mode her
    /// card opens, and if she's busy it waits there; in Voice mode it
    /// takes over from what she was doing, and she answers out loud.
    func circled(_ circle: PalCircle) {
        circlingPage = nil
        isCircling = false
        attachedCircle = circle
        lastTalkedAt = .now
        // Her check-in gives way to what you circled.
        if brain.isCheckingIn { interrupt() }
        if !isVoiceMode { isPaletteOpen = true }
        guard !listener.isListening, hasKey else { return }
        guard isVoiceMode || !brain.isWorking else { return }
        send("", spoken: false)
    }

    func removeAttachment() {
        attachedCircle = nil
    }

    // MARK: Her card

    /// Opens her chat card. Only in Chat mode: Voice mode shows no words.
    func openPalette() {
        guard !isVoiceMode else { return }
        isPaletteOpen = true
    }

    /// Closes her card. She stays, and writes down what's worth remembering.
    func closePalette() {
        isPaletteOpen = false
        stopCircling()
        brain.rememberTalk()
    }

    func startNewTopic() {
        interrupt()
        attachedCircle = nil
        brain.startNewTalk()
    }

    /// A window went to the background: she keeps what's worth
    /// remembering. (A call hangs up only when all of Memor does: see
    /// `PalCall`.)
    func appWentToBackground() {
        listener.cancel()
        brain.rememberTalk()
    }
}
