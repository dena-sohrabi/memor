# Memor: Practice (quizzes, flashcards, exams) — draft spec

> Status: spec agreed 2026-12-06, all open questions decided (see [Decisions](#decisions)). Milestone 1 (quick quiz) is written but not built or tried yet.
>
> **Milestone 1 as built:** `make_practice` (she writes the questions as the tool's input, from your pages), a practice sheet opened like a notebook or PDF (`OpenTarget.practice`), multiple choice checked as you tap, short answers written by hand or typed, `get_practice_answers` and `grade_practice` for her to check written answers when you finish (Memor tells her with a hidden note), topics updated by her with `update_topics`, and the finished sheet saved as a page of pictures in the Practice notebook. Questions and answers are kept as JSON on one `PracticeSet` model instead of the three models sketched below; flashcards (milestone 3) will need their own.

## The idea in one line

Every study app has flashcards, quizzes and exams. In Memor they aren't a separate study mode: your study pal makes them **from what you actually studied** (your pages, highlights, handwriting and weak topics) and **in the style of the tests you actually do** (the test PDFs you open). You get them when you ask her, or with one button.

## What makes it personal

Three things decide every question set. Memor already records the last two; only the first is new.

### 1. How your tests look (new: the *test style*)

When you open a PDF of questions (a test book, a past Konkur, a teacher's worksheet), she notices it's a test and learns its style:

- **Format:** multiple choice with 4 options, "how many of these statements are correct" (چند مورد), "which is *wrong*" (نادرست), match the pairs, short answer, worked problems.
- **Language and layout:** Persian, right to left, options numbered ۱–۴; or English, a–d.
- **Difficulty and traps:** how long the stems are, how close the wrong options are, typical tricks (one word changed, exceptions, negatives).
- **Timing:** questions per page and, if you take it as a test, how long you spend on each.
- **Subject:** which subject or chapter the questions are about, matched to your notebooks and PDFs.

She keeps one style per subject, for example *"Biology: Konkur-style 4-option MCQ, about 40% 'how many are correct', Persian, hard"*. It's stored with her memory, shown in Settings → Memory, and you can edit or delete it. If you haven't opened any tests yet, she uses a plain mixed style and says so.

*How:* the first time a PDF opens, the small model looks at a few pages and decides "test or not". If it's a test, it reads 10–20 sample questions and writes the style. This happens once per PDF. If she gets it wrong, tell her "this isn't a test" (or "this is a test") and she fixes it.

### 2. What you studied (already there: the study trail)

The default scope is **what you studied recently**: the pages you spent the most time on and came back to, from `PalStudyTrail`, plus your highlights, your handwriting and typed notes on them. You can narrow it down:

- "today", "this week", "since Saturday"
- one notebook or PDF, a page range ("pages 40–55"), or the page that's open
- what you circled with the lasso ("make questions from this")
- a topic ("meiosis")

Questions come **only from your material** unless you ask for more. When you do ("…and add more on this"), she writes new questions herself. She searches the web for real past exam questions only when you ask for them ("…and add past Konkur questions on this"), and marks where each one came from. Each question remembers which page it came from, so "show me where this is" opens that page at that spot.

### 3. How it's going (already there: topics)

She leans toward **weak** and **learning** topics, and keeps a few **strong** ones in so you don't forget them. Your answers update topics with evidence ("got 3 of 4 on crossing-over wrong"), the same way talks do now.

## Formats

### Quick quiz

5–15 questions, mixed types, with feedback right after each answer: right or wrong, the right answer, a short explanation, and a link to the page it came from. Good for after studying a section.

### Exam (mock test)

Like the real thing:

- Built to match your test style: number of questions, mix of types and difficulty.
- **Timed**, with a timer you can hide. Suggested time comes from the style (for example about 1 minute per biology question).
- No feedback until you finish. You can mark questions to come back to, and skip.
- **Scoring** like your exam: percentage, with negative marking (−⅓ for a wrong answer) on by default for Konkur-style exams. You can turn it off for any exam.
- **Results:** score, time, which topics you lost points on, every question with your answer and the right one, and "practice my mistakes".

### Flashcards

- Made from your highlights, definitions in your notes, weak topics and **every question you got wrong** (a "Mistakes" deck builds itself).
- Front/back cards and cloze cards (a sentence from your page with a key word blanked out). Diagram cards: a figure clipped from the PDF with its labels hidden.
- **Spaced repetition:** after each card you pick *Again / Hard / Good / Easy*, and Memor schedules it (FSRS, the method Anki uses now). "Cards due today: 24" shows where you start practice. Once a day, a notification tells you how many cards are due (turn it off in Settings → Practice).
- Decks are per notebook, PDF or topic, and she can make one deck across subjects.

### Question types

| Type | You answer by | Checked by |
|---|---|---|
| Multiple choice (4 options) | tapping, or circling with the Pencil | Memor (exact) |
| "How many are correct" (چند مورد) | tapping 1–4 | Memor (exact) |
| True / false | tapping | Memor (exact) |
| Fill in the blank / cloze | writing or typing a word | she checks (spelling and synonyms are OK) |
| Short free answer | writing by hand or typing | she grades against a rubric, with partial credit |
| Explain / long answer | writing by hand | she grades and marks your writing with her ink, as she does now |
| Worked problem (math, physics, chemistry) | writing your working | she checks each step and circles where it went wrong |
| Label the diagram | writing labels on a figure from your PDF | she checks |
| Match / put in order | dragging | Memor (exact) |

Which types she uses follows your test style. You can ask for any type ("only free answer this time").

## How you start it

Two ways, and both do the same thing.

**1. Ask her.** In Voice, Chat or a call:

- "Quiz me on what I studied today."
- "Give me a 30-question biology test like the Gaj ones, 30 minutes."
- "Make flashcards from my highlights in chapter 5."
- "Ask me 5 questions on this" (with something circled).
- "Practice my mistakes."

She does it without follow-up questions, picking whatever you didn't say from the three things above.

**2. One button.** To keep the app calm, it's not a new toolbar: **Practice** joins Voice and Chat in her hold menu. It opens a small card with up to four suggestions she picks, each one tap:

```
┌─────────────────────────────────┐
│  Practice                       │
│                                 │
│  ▸ Today's pages · 10 questions │
│  ▸ Weak: Meiosis · 8 questions  │
│  ▸ Flashcards due · 24          │
│  ▸ Mock exam · Biology · 30 min │
│                                 │
│  Customize…                     │
└─────────────────────────────────┘
```

*Customize* lets you pick the scope, format, types, number of questions and time.

Two shortcuts start practice on one thing right away:

- **Practice this** in the long-press menu of a notebook or PDF card in the library.
- **Practice this** when you circle something with the lasso, next to what she already does with what you circle.

She can also offer, through her check-ins: "You spent 40 minutes on photosynthesis. Want 5 quick questions?" Not more than once per study session, and never during an exam.

## Where you answer

**Decided (2026-12-06): a practice sheet, saved to a notebook.**

- A full-screen view in Memor's style: one question at a time for quizzes and flashcards, and a scrolling sheet for exams. Options are tappable (or circle one with the Pencil), and free-answer questions have a writing area for the Pencil.
- When you finish, the whole sheet is saved as a page in a **Practice** notebook: the questions, your answers and handwriting, her marks, and the score. You can look back at it there, and practicing your mistakes again starts from it.
- Flashcard reviews aren't saved as pages (they'd be too many). Their history is in the deck.

(Dropped: writing the questions straight onto a dotted notebook page. It feels most like paper, but tapping options, timing and flipping flashcards are clumsier there.)

 she stays on screen and you can ask her about any question ("why is 3 wrong?"). In an exam she stays quiet until you finish.

## Making good questions

Wrong answer keys ruin trust, so:

- Every question is written **from a specific page** and keeps a reference to it (item, page, spot).
- After writing a set, her mind checks it in a second pass: each answer really is correct from the page, there's exactly one right option, the wrong options are wrong for a clear reason. Questions that fail are dropped or rewritten.
- **Report a question** ("this answer is wrong") marks it, she explains or fixes it, and it never counts against you.
- No repeats: questions you got right recently aren't asked again soon; ones you got wrong come back later, reworded.

## What changes in the app

### New things she can do (tools)

- `make_practice` — make a quiz, exam or deck: scope, format, types, count, time. Returns the set and opens it.
- `get_test_styles` / `update_test_style` — read and change test styles.
- `get_practice_history` — past results by topic and type, so she can plan.
- `grade_answer` — internal, for free answers and handwriting.

### Data (SwiftData + CloudKit, synced like everything else)

```swift
@Model final class PracticeSet {      // a quiz, an exam or a flashcard deck
    var id = UUID()
    var kind: Kind = .quiz            // quiz | exam | deck
    var title = ""
    var scope = ""                    // "Today's pages", "Biology ch. 5"…
    var testStyleID: String?
    var timeLimit: Double?            // seconds, exams only
    var createdAt = Date.now
    var questions: [PracticeQuestion]? = []
    var attempts: [PracticeAttempt]? = []
}

@Model final class PracticeQuestion {  // also a flashcard
    var id = UUID()
    var type: QuestionType = .multipleChoice
    var stem = ""                       // rich text
    var options: [String] = []
    var answer = ""                     // or the rubric, for free answers
    var explanation = ""
    var topic = ""
    var difficulty = 2                  // 1–3
    var sourceItemID: UUID?             // notebook or PDF
    var sourcePage: Int?
    var sourceRect: CodableRect?
    @Attribute(.externalStorage) var image: Data?   // diagram questions
    var review: CardReview?             // FSRS state: due, stability, difficulty, reps
    var reported = false
    var set: PracticeSet?
}

@Model final class PracticeAttempt {
    var id = UUID()
    var startedAt = Date.now
    var finishedAt: Date?
    var answers: [AnswerRecord] = []    // question ID, answer, ink, correct/partial, seconds
    var score: Double?
    var set: PracticeSet?
}
```

Test styles live in her memory JSON (`StudyPalMemory`), next to topics.

### Study Time

Time spent practicing counts as study time, under the notebook or PDF the questions came from (or a "Practice" line).

### Cost

A 10-question quiz from a few pages is one request to her mind plus the checking pass. An exam with 30+ questions costs more. It shows in Usage like her other requests.

## Build plan

| # | Milestone | You can… |
|---|---|---|
| 1 | **Quick quiz** | Ask her for a quiz on today's pages; answer multiple-choice and free-answer questions in the practice sheet; see results; topics update. |
| 2 | **Test styles** | Open a test PDF and see your quizzes switch to its style (Konkur MCQ, چند مورد, Persian). |
| 3 | **Flashcards** | Decks from highlights and mistakes, spaced repetition, "cards due" in Practice. |
| 4 | **Exam mode** | Timed mock exams with your exam's scoring and a results review. |
| 5 | **More types** | Worked problems checked step by step, diagram labeling, matching and ordering. |
| 6 | **Practice button and offers** | Practice in her hold menu with suggestions, and her check-in offers. |

(Milestone 6 could also come first. It's small, but more useful once there's something to suggest.)

## Not in this version

- Sharing quizzes with friends, or classes
- Downloading ready-made decks (Anki import could come later)
- A question bank from the web, unless you ask her for one in a request
- Leaderboards, XP, badges

## Decisions

Settled on 2026-12-06:

1. **Test PDFs:** she detects them herself, and you can tell her "this isn't a test".
2. **Negative marking:** on by default for Konkur-style exams, and you can turn it off for any exam.
3. **Flashcard reminders:** one notification a day when cards are due, which you can turn off in Settings.
4. **Where practice starts:** her hold menu, plus "Practice this" on library cards and when you circle something.
5. **Where you answer:** a full-screen practice sheet, saved to a Practice notebook when you finish.
6. **Beyond your pages:** she writes new questions herself, and searches the web for past exam questions only when you ask.
7. **Which exams:** mostly Konkur to start (biology, chemistry, physics, math). Before any test PDF is opened, the default style is Konkur-style 4-option multiple choice in Persian, with some چند مورد questions in biology.
