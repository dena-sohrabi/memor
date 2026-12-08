import Foundation

/// Decides how hard the study pal thinks about a message: medium, unless
/// it's a hard problem, which gets high. A quick model from the same
/// company as her mind (Claude Haiku 5.5 or GPT-6 Luna) looks at the
/// message, with what was on screen and anything circled, and says
/// whether it's hard. It costs a fraction of a cent. If it takes too long
/// or fails, she thinks at medium.
@MainActor
enum PalEffortJudge {
    static let normal = "medium"
    static let hard = "high"

    /// What the judge looks at.
    struct Input {
        /// The message with what was on screen, as she'll get it (text only).
        var text: String
        /// Her reply before it, if any: "I still don't get it" means more
        /// after a hard explanation.
        var lastReply: String
        /// What they circled.
        var circled: Data?
    }

    /// The effort for a message, and why, for the log.
    static func effort(for input: Input, mind: PalMind, waitingAtMost limit: Duration) async -> (effort: String, why: String) {
        let started = ContinuousClock.now
        let verdict: Bool? = await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await isHard(input, mind: mind) }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        let elapsed = (ContinuousClock.now - started).components
        let took = String(format: "%.1fs", Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        switch verdict {
        case true?: return (hard, "judged hard in \(took)")
        case false?: return (normal, "judged normal in \(took)")
        case nil: return (normal, "no verdict in \(took), so medium")
        }
    }

    /// Nil if it couldn't tell (an error, or it was cancelled).
    private static func isHard(_ input: Input, mind: PalMind) async -> Bool? {
        var text = String(input.text.suffix(4_000))
        if !input.lastReply.isEmpty {
            text = "The study pal's previous reply (for context): " + String(input.lastReply.prefix(400)) + "\n\n" + text
        }
        do {
            let reply: String
            switch mind {
            case .claude:
                var content: [[String: Any]] = [["type": "text", "text": text]]
                if let circled = input.circled {
                    content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": circled.base64EncodedString()]])
                }
                let message = try await ClaudeClient.send(body: [
                    "model": ClaudeClient.choresModel,
                    "max_tokens": 1_000,
                    "output_config": ["effort": "low"],
                    "system": prompt,
                    "messages": [["role": "user", "content": content]],
                ], for: .brain, kind: "effort check")
                reply = (message["content"] as? [[String: Any]] ?? [])
                    .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined()
            case .openAI:
                var content: [[String: Any]] = [["type": "input_text", "text": text]]
                if let circled = input.circled {
                    content.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + circled.base64EncodedString(), "detail": "low"])
                }
                reply = try await OpenAIClient.respond(body: [
                    "model": OpenAIClient.choresModel,
                    "instructions": prompt,
                    "input": [["role": "user", "content": content]],
                    "reasoning": ["effort": "low"],
                    "max_output_tokens": 1_000,
                    "store": false,
                ], for: .brain, kind: "effort check")
            }
            let word = reply.lowercased()
            if word.contains("hard") { return true }
            if word.contains("normal") { return false }
            return nil
        } catch {
            return nil
        }
    }

    private static let prompt = """
        A student is talking to their study pal, a tutor in a notes app. You get their message with what's on their screen (and anything they circled). Decide how hard the pal has to think to answer it well.

        "hard": it needs careful multi-step reasoning to get right: solving a maths, physics or chemistry problem; a tricky exam or multiple-choice question where the choices are close; checking a long worked solution for the mistake; a proof; a concept they've stayed confused about after explanations; planning a whole study plan from their material.

        "normal": everything else: explaining or defining something, translating, a simple question, chat, and work on the page like writing notes, drawing, highlighting, organizing or changing what's there.

        Reply with one word: hard or normal.
        """
}
