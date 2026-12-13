import AVFAudio
import Speech
import OSLog

enum PalHearing: String, CaseIterable {
    static let key = "studyPal.hearing"
    case automatic, english, multilingual, cloud
    static var selected: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .automatic
    }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .english: "English on iPad"
        case .multilingual: "Whisper on iPad"
        case .cloud: "OpenAI · Mixed Languages"
        }
    }
    var useEnglish: Bool {
        self == .english || (self == .automatic && !PalSpeechStyle.prefersPersian &&
            Locale.preferredLanguages.first?.hasPrefix("en") == true &&
            !Locale.preferredLanguages.contains { $0.hasPrefix("fa") })
    }
}

/// Keep the original 24 kHz stream for the relay. Convert only the local copy,
/// retaining fractional frames across microphone buffers.
struct PalResampler {
    private var next = 0.0
    mutating func convert(_ data: Data, rate: Double) -> [Float] {
        let step = 24_000 / rate
        var samples: [Float] = []
        let count = data.count / 2
        samples.reserveCapacity(Int(Double(count) / step) + 1)
        data.withUnsafeBytes { raw in
            func sample(_ i: Int) -> Float {
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 2*i, as: Int16.self))) / 32768
            }
            while Int(next) < count {
                let index = Int(next)
                let a = sample(index)
                let b = sample(min(count - 1, index + 1))
                samples.append(a + (b-a) * Float(next - Double(index)))
                next += step
            }
            next -= Double(count)
        }
        return samples
    }
}

@MainActor
protocol PalSpeechInput: AnyObject {
    var onText: ((String) -> Void)? { get set }
    func append(_ data: Data)
    func cancel()
    func finish() async -> Result<String, PalTranscriber.Failure>
}
extension PalTranscriber: PalSpeechInput {}

/// Input is streamed while the analyzer warms. Only final results can become
/// questions. During a call, this instance is preview-only and never delegates.
@MainActor
final class PalLocalSpeech: PalSpeechInput {
    var onText: ((String) -> Void)?
    private let context: SpeechContext
    private let mode: PalHearing
    private let preview: Bool
    private let stream: AsyncStream<Data>
    private let input: AsyncStream<Data>.Continuation
    private var task: Task<Void, Never>?
    private var fallback: PalTranscriber?
    private var pending = Data()
    private var final = ""
    private var failure: String?
    private var closed = false
    private var cancelled = false
    private var analyzer: SpeechAnalyzer?
    private static let log = Logger(subsystem: "com.denasohrabi.memor", category: "hearing")

    init(context: SpeechContext, mode: PalHearing, preview: Bool = false) {
        self.context = context
        self.mode = mode
        self.preview = preview
        (stream, input) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if mode == .multilingual {
                    try await PalWhisper.shared.prepare()
                } else {
                    try await recognize()
                }
            } catch {
                startFallback()
            }
        }
    }

    private func startFallback() {
        guard !cancelled, !preview, fallback == nil else { return }
        input.finish()
        guard mode == .automatic, let cloud = try? PalTranscriber(context: context) else {
            failure = "On-device transcription isn’t ready. Check Transcription in Settings."
            return
        }
        fallback = cloud
        cloud.onText = onText
        // Preserve audio order even when the asset check finishes late.
        for start in stride(from: 0, to: pending.count, by: 4800) {
            cloud.append(pending.subdata(in: start..<min(start+4800, pending.count)))
        }
        pending = Data()
    }

    func append(_ data: Data) {
        guard !closed, !cancelled else { return }
        if let fallback { fallback.append(data); return }
        if !preview, mode != .english { pending.append(data) }
        guard mode != .multilingual else { return }
        if case .dropped = input.yield(data), !preview {
            task?.cancel()
            startFallback()
        }
    }

    func cancel() {
        cancelled = true
        input.finish()
        task?.cancel()
        fallback?.cancel()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        pending = Data()
    }

    func finish() async -> Result<String, PalTranscriber.Failure> {
        closed = true
        let start = ContinuousClock.now
        input.finish()
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, fallback == nil, mode != .multilingual else { return }
            task?.cancel()
            if let analyzer { await analyzer.cancelAndFinishNow() }
            startFallback()
        }
        await task?.value
        timeout.cancel()
        guard !cancelled else { return .success("") }
        if mode == .automatic, final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fallback == nil, failure == nil, !pending.isEmpty {
            startFallback()
        }
        if let fallback { return await fallback.finish() }
        if let failure { return .failure(.init(message: failure)) }
        if mode == .multilingual {
            do { final = try await PalWhisper.shared.transcribe(pending) }
            catch { return .failure(.init(message: "Whisper couldn’t transcribe that recording. Check the downloaded model.")) }
        }
        pending = Data()
        Self.log.notice("Local transcription finalized after \(String(describing: ContinuousClock.now - start), privacy: .public)")
        return .success(final.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func recognize() async throws {
        guard let locale = await Self.englishLocale(installedOnly: true) else { throw LocalError.unavailable }
        try Task.checkCancellation()
        let module = Self.module(locale: locale)
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        defer { self.analyzer = nil }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              format.channelCount == 1, format.sampleRate > 0 else { throw LocalError.unavailable }
        let hints = AnalysisContext()
        hints.contextualStrings[.general] = context.keywords
        try await analyzer.setContext(hints)
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let (audio, buffers) = AsyncStream<AnalyzerInput>.makeStream()
        let consumer = Task {
            for try await result in module.results {
                guard !cancelled, fallback == nil else { break }
                let text = String(result.text.characters)
                if result.isFinal { final += text }
                if preview { final = "" }
                onText?(preview ? text : result.isFinal ? final : final + text)
            }
        }
        defer { buffers.finish(); consumer.cancel() }
        do {
            try await analyzer.start(inputSequence: audio)
            var resampler = PalResampler()
            for await data in stream {
                try Task.checkCancellation()
                let samples = resampler.convert(data, rate: format.sampleRate)
                guard !samples.isEmpty else { continue }
                let count = AVAudioFrameCount(samples.count)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw LocalError.unavailable }
                buffer.frameLength = count
                if let channel = buffer.floatChannelData?[0] {
                    channel.update(from: samples, count: samples.count)
                } else if let channel = buffer.int16ChannelData?[0] {
                    for i in samples.indices { channel[i] = Int16(clamping: Int(samples[i] * 32768)) }
                } else { throw LocalError.unavailable }
                buffers.yield(AnalyzerInput(buffer: buffer))
            }
            buffers.finish()
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await consumer.value
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    enum LocalError: Error { case unavailable }

    static func englishLocale(installedOnly: Bool) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let available = installedOnly ? await SpeechTranscriber.installedLocales : await SpeechTranscriber.supportedLocales
        let english = available.filter { $0.language.languageCode?.identifier == "en" }
        return english.first { $0.region == Locale.current.region } ?? english.first { $0.region?.identifier == "US" } ?? english.first
    }

    static func module(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func installEnglish() async throws {
        guard let locale = await englishLocale(installedOnly: false) else { throw LocalError.unavailable }
        let transcriber = module(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard await englishLocale(installedOnly: true) != nil else { throw LocalError.unavailable }
    }
}
