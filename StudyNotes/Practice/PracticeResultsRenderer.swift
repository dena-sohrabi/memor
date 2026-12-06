import SwiftUI
import UIKit

/// Draws a finished practice sheet as pictures for the Practice notebook:
/// a header with the score, then one picture per question with your answer,
/// the right one, and what she said. Always light, like the paper.
@MainActor
enum PracticeResultsRenderer {
    /// As wide as a sheet in the Pages style, less its margins.
    static let width: CGFloat = NotebookSheets.sheetSize.width - 48

    static func blocks(for set: PracticeSet) -> [UIImage] {
        let questions = set.questions
        let answers = set.answers
        var views: [AnyView] = [AnyView(PracticeResultHeader(set: set))]
        for (index, question) in questions.enumerated() {
            let answer = answers[safe: index] ?? PracticeAnswer(questionID: question.id)
            views.append(AnyView(PracticeResultRow(number: index + 1, question: question, answer: answer, inkImage: PracticeInk.image(answer.ink))))
        }
        return views.compactMap { render($0) }
    }

    private static func render(_ view: AnyView) -> UIImage? {
        let content = view
            .frame(width: width, alignment: .topLeading)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.isOpaque = true
        // Sharp, but within the 2048 pixels pictures keep.
        renderer.scale = 2
        guard let first = renderer.uiImage else { return nil }
        let longest = max(first.size.width, first.size.height) * 2
        guard longest > CGFloat(ImageImport.maxPixelSize) else { return first }
        renderer.scale = CGFloat(ImageImport.maxPixelSize) / max(first.size.width, first.size.height)
        return renderer.uiImage
    }
}

private struct PracticeResultHeader: View {
    let set: PracticeSet

    var body: some View {
        let score = set.score
        VStack(alignment: .leading, spacing: 6) {
            Text(set.title)
                .font(.system(size: 28, weight: .bold))
            Text([set.scope, (set.finishedAt ?? set.createdAt).formatted(date: .abbreviated, time: .shortened)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(PracticeSet.format(score.points)) / \(score.total)")
                    .font(.system(size: 34, weight: .bold).monospacedDigit())
                if score.waiting > 0 {
                    Text("\(score.waiting) written answer\(score.waiting == 1 ? "" : "s") still being checked")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        }
        .foregroundStyle(.black)
        .padding(.vertical, 8)
        .environment(\.layoutDirection, set.title.isMostlyRightToLeft ? .rightToLeft : .leftToRight)
    }
}

private struct PracticeResultRow: View {
    let number: Int
    let question: PracticeQuestion
    let answer: PracticeAnswer
    let inkImage: UIImage?

    var body: some View {
        let rightToLeft = question.isRightToLeft
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                PracticeVerdictMark(verdict: answer.verdict, isWaiting: answer.verdict == nil && answer.hasWriting)
                Text("\(number). \(question.prompt)")
                    .font(.system(size: 18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch question.kind {
            case .multipleChoice:
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(question.options.indices, id: \.self) { index in
                        let isRight = index == question.correctOption
                        let isPicked = index == answer.choice
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(PracticeQuestion.optionLabel(index, rightToLeft: rightToLeft))
                                .font(.system(size: 15, weight: .bold))
                            Text(question.options[index])
                                .font(.system(size: 16))
                                .fixedSize(horizontal: false, vertical: true)
                            if isPicked { Image(systemName: isRight ? "checkmark.circle.fill" : "xmark.circle.fill") }
                        }
                        .foregroundStyle(isRight ? Color.green : (isPicked ? Color.red : Color.black))
                    }
                    if answer.choice == nil {
                        Text("Not answered").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
            case .shortAnswer:
                if let inkImage {
                    Image(uiImage: inkImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: min(inkImage.size.width, PracticeResultsRenderer.width), maxHeight: 260, alignment: .leading)
                }
                if !answer.text.isEmpty {
                    Text(answer.text).font(.system(size: 16))
                }
                if !answer.hasWriting {
                    Text("Not answered").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Text("Answer: \(question.answer)")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.green)
            }
            if !answer.feedback.isEmpty {
                Text(answer.feedback)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(red: 0.75, green: 0.25, blue: 0.5))
            }
            if !question.explanation.isEmpty {
                Text(question.explanation)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            if let source = question.source {
                Text("From \(source.description)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.black)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).stroke(Color.black.opacity(0.12)))
        .padding(1)
        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }
}

/// ✓, ✗, half, or a clock while she's checking it.
struct PracticeVerdictMark: View {
    let verdict: PracticeAnswer.Verdict?
    var isWaiting = false

    var body: some View {
        switch verdict {
        case .correct: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .partial: Image(systemName: "circle.lefthalf.filled").foregroundStyle(.orange)
        case .wrong: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case nil:
            if isWaiting {
                Image(systemName: "clock").foregroundStyle(.secondary)
            } else {
                Image(systemName: "circle").foregroundStyle(.secondary)
            }
        }
    }
}
