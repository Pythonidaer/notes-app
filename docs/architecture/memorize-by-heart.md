# Practice → First Letter

## Implemented in Notes Dev

The native Practice menu opens First Letter setup for the note in the key Notes Dev window. Both the main detail column and detached note windows register their displayed note against their exact AppKit window. Setup stays bound to that origin. Its centered setup defaults to Easy on each opening. A grouped card shows the note title, difficulty, and saved best, and a capsule Start button begins the attempt. Standard window closing brings the originating window forward when it is still open.

Start requests one read-only snapshot from the live editor. Its payload carries the title, serialized body, document generation, and document revision. Capture validates the originating window, note, and editor after the async call. A loading editor, composition in progress, or a superseded capture can be retried. Capture leaves the editor selection, transactions, and normal autosave lifecycle alone. An active native reader uses the saved body it displays.

A structured HTML extraction pass preserves readable block and line breaks and joins text across inline formatting. It skips attachment subtrees, captions, and hidden content. The separate note title provides context. Title-styled body blocks and ordinary text inserted from transcripts remain practice content. An attempt and its Play Again action share a frozen source. A fresh opening captures the latest body on Start.

### Difficulty and shared rules

| Difficulty | Unanswered words |
| --- | --- |
| Easy | All words are visible. |
| Medium | Alternate visible and masked words, starting visible in each paragraph. Punctuation and other non-answerable parts do not count. |
| Hard | All words are masked. |

- A mask is an underline measured from the bold word width. Each lexical word is masked in full, including its internal apostrophes and hyphens. Surrounding punctuation and paragraph boundaries stay visible. Each slot reserves its revealed width throughout the attempt. An accent underline marks the active word, and a visible active initial is bold and accent-colored. Masked words stay masked when active and expose only a generic label and active state through accessibility.
- One committed Unicode letter or decimal digit advances one word. Incorrect answers advance too. Answered words are bold with primary or red text according to correctness. Accessibility exposes the active word and answer states.
- Matching uses canonical normalization and case folding with accents significant. Internal apostrophes and hyphens stay in a word. Leading punctuation and standalone emoji remain display text. A number uses its first digit.
- The practice answer responder accepts committed text and ignores preedit, multi-grapheme input, paste, key repeat, and navigation and editing commands as answers.
- The progress bar is answered divided by total words. The result ring represents correct divided by total words. Displayed accuracy rounds to the nearest integer, with ties up and a 99% cap when any answer is wrong.

| Displayed percentage | Recall label |
| --- | --- |
| 100% | Perfect recall |
| 90–99% | Nearly mastered |
| 60–89% | Almost there |
| 0–59% | Needs more practice |

**Play Again** repeats the current difficulty on the frozen source. **Harder Level** starts a fresh attempt on the same source after any completed Easy or Medium result. Hard offers Play Again.

### Saved best

The Foundation-only engine holds the attempt. The app-owned result actor compares completed scores by exact ratio and atomically writes the highest per note across all difficulties to versioned JSON under the validated Notes Dev fixture's `practice` directory. The filename derives from the note ID. The record carries the counts, a SHA-256 hash of the canonical readable body, and extraction and tokenization versions. Edits retain the saved best and its source metadata. Setup displays the saved best, and results display the current attempt.

A higher completed score can show **Saving your progress…** while a write is pending. A failed write leaves the result visible with **Retry Save**. The save task survives closing its window. Equal or lower results reuse the saved best without writing. Practice records live outside note HTML and SQLite.

## Review status

The user confirmed Easy's functional hands-on checks. Layout polish remains deferred until all three difficulties complete hands-on review.

The user subsequently confirmed functional acceptance across all three difficulties and visual acceptance of the final grouped setup in Notes Dev. Live IME and full VoiceOver navigation were outside the recorded checks.
