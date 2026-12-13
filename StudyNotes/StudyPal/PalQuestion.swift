import Foundation

/// Keep the displayed label, option position and wording together. The stored
/// key and the student's own pick are deliberately absent from this evidence.
enum PalQuestion {
    static func evidence(prompt: String, options: [String], label: (Int) -> String) -> String {
        ([prompt] + options.indices.map { "[\(label($0))] \(options[$0])" }).joined(separator: "\n")
    }

    /// Whitespace differences are harmless. Case, signs and units can
    /// distinguish two answers, so never fold those to force a match.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func consistent(options: [String], index: Int, answer: String) -> Bool {
        guard options.indices.contains(index) else { return false }
        let choices = options.map(normalized)
        guard !choices.contains(""), Set(choices).count == choices.count else { return false }
        return normalized(answer).isEmpty || normalized(answer) == choices[index]
    }
}
