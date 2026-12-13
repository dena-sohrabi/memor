import SwiftData
import SwiftUI

/// A practice sheet, opened like a notebook or PDF (`OpenTarget.practice`).
struct PracticeItemContent: View {
    @Query private var matches: [PracticeSet]

    init(id: UUID) {
        _matches = Query(filter: #Predicate<PracticeSet> { $0.id == id })
    }

    var body: some View {
        if let set = matches.first {
            PracticeSheetScreen(set: set)
                .id(set.id)
        } else {
            DeletedItemView(kind: "quiz")
        }
    }
}

/// Answering a quiz the study pal made: one question at a time, with how
/// you did right after each one. Tap an option, or write your answer by
/// hand (or type it). At the end, the results; she checks your written
/// answers, and the sheet is saved to your Practice notebook.
struct PracticeSheetScreen: View {
    @Bindable var set: PracticeSet
    @Environment(\.modelContext) private var modelContext

    @State private var questions: [PracticeQuestion] = []
    @State private var answers: [PracticeAnswer] = []
    @State private var index = 0
    @State private var isErasing = false
    @State private var isTyping = false
    @State private var questionShownAt = Date.now

    var body: some View {
        Group {
            if questions.isEmpty {
                ContentUnavailableView("This quiz has no questions", systemImage: "questionmark.circle")
            } else if set.isFinished {
                PracticeResultsView(set: set, questions: questions, answers: answers)
            } else {
                sheet
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(set.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                LibraryButton()
            }
            if !set.isFinished, !questions.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("\(index + 1) / \(questions.count)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: load)
        .onDisappear {
            saveTime()
            PracticeCenter.shared.hide(set.id)
        }
        // Her grades come in while the results are on screen.
        .onChange(of: set.answersData) { _, _ in
            answers = set.answers
        }
        .onChange(of: index) { _, _ in report() }
        .onChange(of: set.finishedAt) { _, _ in report() }
    }

    // MARK: The sheet

    private var sheet: some View {
        let question = questions[index]
        let answer = answers[index]
        return VStack(spacing: 0) {
            ProgressView(value: Double(answers.filter(\.isSubmitted).count), total: Double(questions.count))
                .padding(.horizontal)
                .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PracticeQuestionView(
                        number: index + 1,
                        question: question,
                        answer: binding(for: index),
                        isErasing: $isErasing,
                        isTyping: $isTyping,
                        onChoose: choose,
                        onSubmit: submitWriting,
                        onShowSource: { source in PracticeCenter.shared.openSource(source, in: modelContext) }
                    )
                }
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            bottomBar(answer: answer)
        }
    }

    private func bottomBar(answer: PracticeAnswer) -> some View {
        HStack {
            Button {
                go(to: index - 1)
            } label: {
                Label("Previous", systemImage: "chevron.backward")
            }
            .disabled(index == 0)
            Spacer()
            if index == questions.count - 1 {
                Button {
                    finish()
                } label: {
                    Label("Finish", systemImage: "flag.checkered")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    go(to: index + 1)
                } label: {
                    Label(answer.isSubmitted ? "Next" : "Skip", systemImage: "chevron.forward")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(answer.isSubmitted ? Color.accentColor : Color.secondary)
            }
        }
        .padding()
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    // MARK: Answering

    private func binding(for index: Int) -> Binding<PracticeAnswer> {
        Binding {
            answers[safe: index] ?? PracticeAnswer(questionID: questions[index].id)
        } set: { newValue in
            guard answers.indices.contains(index) else { return }
            answers[index] = newValue
            set.answers = answers
        }
    }

    /// Multiple choice: the answer is checked as soon as you tap.
    private func choose(_ option: Int) {
        guard !answers[index].isSubmitted else { return }
        let question = questions[index]
        answers[index].choice = option
        answers[index].isSubmitted = true
        answers[index].verdict = option == question.correctOption ? .correct : .wrong
        addTime()
        save()
    }

    /// A written answer: it's kept, the model answer shows, and she checks
    /// yours when you finish.
    private func submitWriting() {
        guard !answers[index].isSubmitted, answers[index].hasWriting else { return }
        answers[index].isSubmitted = true
        isErasing = false
        addTime()
        save()
    }

    private func go(to newIndex: Int) {
        guard questions.indices.contains(newIndex) else { return }
        saveTime()
        index = newIndex
        isErasing = false
        isTyping = !(answers[newIndex].text.isEmpty)
        set.currentIndex = newIndex
        questionShownAt = .now
        save()
    }

    private func finish() {
        saveTime()
        set.answers = answers
        PracticeCenter.shared.finish(set, in: modelContext)
        answers = set.answers
    }

    // MARK: Keeping it

    private func load() {
        questions = set.questions
        answers = set.answers
        index = min(max(set.currentIndex, 0), max(questions.count - 1, 0))
        isTyping = !(answers[safe: index]?.text.isEmpty ?? true)
        questionShownAt = .now
        report()
    }

    /// Time on the question so far, while it isn't answered.
    private func addTime() {
        guard answers.indices.contains(index) else { return }
        answers[index].seconds += Date.now.timeIntervalSince(questionShownAt)
        questionShownAt = .now
    }

    private func saveTime() {
        guard !set.isFinished, answers.indices.contains(index), !answers[index].isSubmitted else { return }
        addTime()
        save()
    }

    private func save() {
        set.answers = answers
        try? modelContext.save()
        report()
    }

    /// Tells the study pal where you are.
    private func report() {
        guard questions.indices.contains(index) else { return }
        let current = questions[index]
        let rtl = current.isRightToLeft
        let evidence = PalQuestion.evidence(prompt: current.prompt, options: current.options) {
            PracticeQuestion.optionLabel($0, rightToLeft: rtl)
        }
        PracticeCenter.shared.show(PracticeCenter.OnScreen(
            id: set.id,
            title: set.title,
            index: index,
            count: questions.count,
            question: evidence,
            answeredCurrent: answers[safe: index]?.isSubmitted ?? false,
            isFinished: set.isFinished
        ))
    }
}

// MARK: - One question

private struct PracticeQuestionView: View {
    let number: Int
    let question: PracticeQuestion
    @Binding var answer: PracticeAnswer
    @Binding var isErasing: Bool
    @Binding var isTyping: Bool
    let onChoose: (Int) -> Void
    let onSubmit: () -> Void
    let onShowSource: (PracticeSource) -> Void

    var body: some View {
        let rightToLeft = question.isRightToLeft
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Question \(number)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !question.topic.isEmpty {
                    Text(question.topic)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
            .environment(\.layoutDirection, .leftToRight)

            Text(question.prompt)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            switch question.kind {
            case .multipleChoice: options(rightToLeft: rightToLeft)
            case .shortAnswer: writing
            }

            if answer.isSubmitted { feedback }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(uiColor: .secondarySystemGroupedBackground)))
        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }

    // MARK: Multiple choice

    private func options(rightToLeft: Bool) -> some View {
        VStack(spacing: 10) {
            ForEach(question.options.indices, id: \.self) { index in
                Button {
                    onChoose(index)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(PracticeQuestion.optionLabel(index, rightToLeft: rightToLeft))
                            .font(.headline)
                            .frame(minWidth: 22)
                        Text(question.options[index])
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if answer.isSubmitted, index == question.correctOption {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if answer.isSubmitted, index == answer.choice {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                        }
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 12).fill(fill(for: index)))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(stroke(for: index), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(answer.isSubmitted)
            }
        }
    }

    private func fill(for index: Int) -> Color {
        guard answer.isSubmitted else { return Color(uiColor: .tertiarySystemGroupedBackground) }
        if index == question.correctOption { return .green.opacity(0.15) }
        if index == answer.choice { return .red.opacity(0.12) }
        return Color(uiColor: .tertiarySystemGroupedBackground)
    }

    private func stroke(for index: Int) -> Color {
        guard answer.isSubmitted else { return .secondary.opacity(0.25) }
        if index == question.correctOption { return .green }
        if index == answer.choice { return .red }
        return .clear
    }

    // MARK: Written answers

    private var writing: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isTyping {
                TextField("Your answer", text: $answer.text, axis: .vertical)
                    .lineLimit(3...10)
                    .textFieldStyle(.roundedBorder)
                    .disabled(answer.isSubmitted)
            } else {
                PracticeInkField(ink: $answer.ink, isErasing: isErasing, isLocked: answer.isSubmitted)
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.25)))
                    .environment(\.layoutDirection, .leftToRight)
            }
            if !answer.isSubmitted {
                HStack(spacing: 12) {
                    if !isTyping {
                        Picker("Tool", selection: $isErasing) {
                            Image(systemName: "pencil.tip").tag(false).accessibilityLabel("Pen")
                            Image(systemName: "eraser").tag(true).accessibilityLabel("Eraser")
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        Button("Clear", systemImage: "trash") { answer.ink = nil }
                            .disabled(answer.ink == nil)
                    }
                    Button(isTyping ? "Write Instead" : "Type Instead", systemImage: isTyping ? "pencil.and.scribble" : "keyboard") {
                        isTyping.toggle()
                    }
                    Spacer()
                    Button("Done", action: onSubmit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!answer.hasWriting)
                }
                .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    // MARK: After answering

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch question.kind {
            case .multipleChoice:
                Label(answer.verdict == .correct ? "Right!" : "Not quite", systemImage: answer.verdict == .correct ? "checkmark.seal.fill" : "arrow.uturn.backward.circle")
                    .font(.headline)
                    .foregroundStyle(answer.verdict == .correct ? .green : .orange)
            case .shortAnswer:
                Text("A good answer")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(question.answer)
                Label("She'll check yours when you finish.", systemImage: "clock")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !question.explanation.isEmpty {
                Text(question.explanation)
                    .foregroundStyle(.secondary)
            }
            if let source = question.source {
                Button {
                    onShowSource(source)
                } label: {
                    Label("See \(source.description)", systemImage: "book")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}

// MARK: - Results

private struct PracticeResultsView: View {
    let set: PracticeSet
    let questions: [PracticeQuestion]
    let answers: [PracticeAnswer]
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        let score = set.score
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(PracticeSet.format(score.points)) / \(score.total)")
                        .font(.system(size: 48, weight: .bold).monospacedDigit())
                    if score.waiting > 0 {
                        Label(Pal.shared.hasKey
                              ? "She's checking \(score.waiting) written answer\(score.waiting == 1 ? "" : "s")…"
                              : "Add a key in Settings for her to check your written answers.",
                              systemImage: "clock")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(set.scope).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    if set.savedPageID != nil {
                        Button("Open in Practice Notebook", systemImage: "book.closed") {
                            PracticeCenter.shared.openSavedPage(of: set, in: modelContext)
                        }
                        .buttonStyle(.bordered)
                    }
                    if answers.contains(where: { $0.verdict == .wrong || $0.verdict == .partial }) {
                        Button("Practice My Mistakes", systemImage: "arrow.triangle.2.circlepath") {
                            Pal.shared.send("Make me a quick quiz on what I got wrong in “\(set.title)”.")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                ForEach(questions.indices, id: \.self) { index in
                    row(index)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding()
        }
    }

    private func row(_ index: Int) -> some View {
        let question = questions[index]
        let answer = answers[safe: index] ?? PracticeAnswer(questionID: question.id)
        let rightToLeft = question.isRightToLeft
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                PracticeVerdictMark(verdict: answer.verdict, isWaiting: answer.verdict == nil && answer.hasWriting)
                Text("\(index + 1). \(question.prompt)")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch question.kind {
            case .multipleChoice:
                if let choice = answer.choice, choice != question.correctOption, question.options.indices.contains(choice) {
                    Text("You: \(PracticeQuestion.optionLabel(choice, rightToLeft: rightToLeft)) \(question.options[choice])")
                        .foregroundStyle(.red)
                } else if answer.choice == nil {
                    Text("Not answered").foregroundStyle(.secondary)
                }
                if let right = question.correctOption, question.options.indices.contains(right) {
                    Text("\(PracticeQuestion.optionLabel(right, rightToLeft: rightToLeft)) \(question.options[right])")
                        .foregroundStyle(.green)
                }
            case .shortAnswer:
                if let image = PracticeInk.image(answer.ink) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: image.size.width, maxHeight: 180, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if !answer.text.isEmpty { Text(answer.text) }
                if !answer.hasWriting { Text("Not answered").foregroundStyle(.secondary) }
                Text(question.answer).foregroundStyle(.green)
            }
            if !answer.feedback.isEmpty {
                Text(answer.feedback)
                    .foregroundStyle(.pink)
            }
            if let source = question.source {
                Button {
                    PracticeCenter.shared.openSource(source, in: modelContext)
                } label: {
                    Label("See \(source.description)", systemImage: "book")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(uiColor: .secondarySystemGroupedBackground)))
        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }
}
