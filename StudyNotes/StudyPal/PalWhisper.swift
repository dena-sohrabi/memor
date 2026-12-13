import Foundation
@preconcurrency import WhisperKit

/// Model and tokenizer downloads are initiated from Settings only. Keep
/// inference serialized because the decoder has mutable per-window state.
actor PalWhisper {
    static let shared = PalWhisper()
    static let variant = "openai_whisper-small"
    private static var root: URL {
        URL.applicationSupportDirectory.appending(path: "SpeechModels")
    }
    private static var localFolder: URL? {
        guard let path = try? String(contentsOf: root.appending(path: "ready"), encoding: .utf8),
              !path.isEmpty, !path.contains("..") else { return nil }
        let folder = root.appending(path: path)
        let tokenizer = root.appending(path: "models/openai/whisper-small/tokenizer.json")
        guard FileManager.default.fileExists(atPath: folder.path),
              FileManager.default.fileExists(atPath: tokenizer.path) else { return nil }
        return folder
    }
    static var installed: Bool { localFolder != nil }

    private var engine: WhisperKit?
    private var busy = false
    private var queue = [CheckedContinuation<Void, Never>]()
    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { queue.append($0) }
    }
    private func release() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }

    func prepare(install: Bool = false) async throws {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        guard engine == nil else { return }
        var root = Self.root
        let marker = root.appending(path: "ready")
        let folder: URL
        if install {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try root.setResourceValues(flags)
            folder = try await WhisperKit.download(variant: Self.variant, downloadBase: root)
        } else {
            guard let cached = Self.localFolder else { throw CocoaError(.fileNoSuchFile) }
            folder = cached
        }
        let kit = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: root, verbose: false, load: true, download: false))
        if install {
            let prefix = root.resolvingSymlinksInPath().path + "/"
            let path = folder.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { throw CocoaError(.fileReadInvalidFileName) }
            try String(path.dropFirst(prefix.count)).write(to: marker, atomically: true, encoding: .utf8)
        }
        engine = kit
    }

    func transcribe(_ data: Data) async throws -> String {
        await acquire()
        defer { release() }
        guard let engine else { throw CocoaError(.fileNoSuchFile) }
        try Task.checkCancellation()
        var converter = PalResampler()
        let audio = converter.convert(data, rate: 16000)
        guard audio.contains(where: { abs($0) > 0.004 }) else { return "" }
        let options = DecodingOptions(temperatureFallbackCount: 2, detectLanguage: true, skipSpecialTokens: true, concurrentWorkerCount: 1)
        let output = try await engine.transcribe(audioArray: audio, decodeOptions: options)
        return output.map(\.text).joined(separator: " ")
    }

    func remove() async throws {
        await acquire()
        defer { release() }
        engine = nil
        if FileManager.default.fileExists(atPath: Self.root.path) { try FileManager.default.removeItem(at: Self.root) }
    }
}
