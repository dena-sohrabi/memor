# Study pal performance

A student should get a direct reply or see the first useful action quickly. Measure preparation, time to first text or tool, and time to completion separately. The last of these includes time spent speaking, handwriting and waiting for student choices.

## What changed

- Memor sets reasoning effort directly on each Claude or GPT request. Greetings, simple edits and short definitions can use low effort. Recognizable routine explanations use medium. Circled problems, practice questions, grading, challenges, ambiguous references and reasoning tasks use high. A check-in uses low. The selected model answers without a separate classifier or automatic second opinion.
- The current practice question travels with its visible labels and option text. This excerpt omits the stored key and the student's selection. The tutor can still request submitted work. A generated multiple-choice question needs distinct nonempty choices and any supplied answer text must agree with the indexed option. This catches inconsistent keys, but it cannot prove that a consistent key is correct.
- The PDF lasso includes the native text under the circle when available, alongside the crop. A scan may have no text layer, and reading order and symbols need to be checked against the picture. The tutor is instructed to verify the actual question, including negatives, alternatives and units, before giving a conclusion. Recheck requests a fresh solution from the same model on demand.
- The full tool set stays available. Simple edits use page tools directly. A successful lesson explicitly marked as the final answer ends after its results are recorded. Failed or unfinished lessons can get a follow-up.
- Unchanged pages reuse their snapshot. PDF selections are read separately on every message. A PDF read returns at most 12 pages, stopping at a page boundary after 24,000 characters with a continuation hint. Search returns up to 40 hits. The library overview fetches only the 12 most recent items of each kind.
- Claude no longer replays the conversation while idle to extend the cache. A return after the cache expires may therefore cost more. A long Claude talk requests a summary at 56,000 reported input tokens. GPT uses local excerpts at that size or after 16 turns, keeping the latest two or six complete turns respectively. Older details may be missing. The chat displayed on the device remains intact through compaction.
- Each new talk includes up to 12 personal notes and 12 preferences, each group within 1,600 characters. Relevance to the first message comes first, then recency. The rest stays searchable. Repeated saves for the same talk share a writer. An update includes the previous summary, at most two previously processed lines and the new material within the transcript limit. Check-ins, quiet study reflection and memory updates can still incur charges.
- Lesson parsing consumes only the incoming JSON fragment. The first complete spoken line can appear and play before the diagram arguments arrive. A page action waits for the entire step. Later lines can share a request when already buffered, up to three lines and 28 words. Playback callbacks and relative word counts estimate the next action cue. Page turns and silent actions always stand alone. Placement checks the preferred rectangle before searching outward. If automatic placement on a PDF runs out of space, it returns a failure so the model can choose another approach.

## Voice and live calls

Typing, recording or starting a circle prepares a versioned page snapshot. Recording or circling in voice mode can also warm the speaker. Edits invalidate the snapshot. During a live call, local English partial results can also start page preparation. Only the live server hands a question to the tutor. Live calls always send audio to the server regardless of the voice message setting.

In Automatic, installed English speech recognition runs locally when English is primary and Persian is neither a preferred language nor enabled for explanations. It retains the recording until transcription finishes so OpenAI can retry if recognition fails. The two explicit local modes never retry with cloud transcription. Whisper Small requires a separate download and decodes after recording. Prefer cloud transcription for mixed Persian and English or precise technical dictation. The tutor still receives the transcript and page context.

Temporary motion follows the drawing’s own coordinates. A moving point, tangent, arrow, or particle trail disappears after playback. Highlights leave the original ink in place. An equation transformation writes its next line as ordinary undoable ink. Reduce Motion shows the final position.

Voice messages use the final text for committed audio in recording order. A failed transcription surfaces an error. Live calls have no equivalent final message here. If the last timestamp covers the handoff, the app counts the time since that fragment arrived toward a 75 ms settling interval. It preserves a 350 ms grace period for untimed or slightly lagging speech and waits up to 1.2 seconds for a missing or far-behind transcript. It uses audio offsets to separate turns when available. Words arriving beyond that window can still be missed. A newer pending handoff takes over the wait.

Interrupting the pal with a correction keeps the preceding question, any settled tool results and up to 2,000 characters of partial response in the conversation. The correction goes in its own message. Previously queued speech is discarded. No extra model request is used to interpret a correction.

## Tools and cost

Memor has no per-turn cap on tool calls, rounds, web searches or repeated failures. A provider pause can resume. After each batch, every tool call is paired with its result before the next request. A student can interrupt from chat or stop work from the activity bubble. Completed edits remain on the page.

Output allowances apply to each individual API response. Check-ins use 2,048 tokens, low effort 4,096, medium 16,384 and high 32,768. Prior responses never reduce the next allowance. Provider context, response size, service errors and rate limits still apply. Incomplete tool arguments never execute as a complete command.

The chat header shows the estimated tutor cost reported so far during multi-request work. The amount can increase while the model uses tools. It excludes unreported usage, separate voice and background activity. High effort can increase latency and cost, and changing effort may affect cache reuse. Use Usage for session totals.

## Verification

Run `Tools/PalChecks/check.sh` on a Mac with Xcode. It checks late and overlapping transcripts, recording order, technical vocabulary, effort routing, key consistency, early narration, memory ranking, streamed lesson parsing, GPT history boundaries and placement against an exhaustive grid. `Tools/InkRender/render.sh` renders English, Persian and mixed handwriting samples.

To measure real usage, compare the same page and model across builds with a short question, a follow-up selection, a worked problem, a chat lesson and a spoken lesson. Use the `ai` log for preparation, first text or tool, first visible reply, rounds and elapsed time. Join the turn ID to the `usage` log for input, cache reads and writes, output, effort and estimated cost. Compare cold and warm talks separately. Check answer accuracy, missing steps and repeated writing alongside latency. Include background requests and voice in a session total.

### Voice checks on a device

Use the same diagram and model for a voice message and a live call. Compare the spoken request with the text received by the brain, then compare its response with what actually plays. This distinguishes recognition errors from reasoning and playback errors.

- Ask “Explain the graph,” pause and add “the second peak.” Check that the explanation focuses on the second peak.
- Interrupt with “No, I meant the falling side.” Check that the previous audio stops, the explanation shifts to the decline and no previous drawing is repeated.
- Ask “Why can’t it be B?” after a multiple-choice question. Check the negation and the explanation of the deciding difference.
- Ask a Persian question with an English technical term and a number from the page. Check the term, value, unit and response language.
