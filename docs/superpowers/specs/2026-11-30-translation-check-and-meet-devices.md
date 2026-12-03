# 0.2.1: the translation check (numbers and negatives) and the meeting-devices warning

Date: 2026-11-30. Status: owner away since 2026-11-19; built as the recommended default from
the 2026-11-16 call analysis (docs/ROADMAP.md, "Number and negation guard" and "Translate
Japanese whichever side hears it"). The release itself waits for Rahul.

## Why

The 2026-11-16 accuracy check scored 157 passages of a real 85-minute call against an
independent transcript. Fourteen errors had a correct source and a wrong translation: seven
negations flipped in the English, two hundred-fold errors on 万 / 億 (ten thousand / a hundred
million), the rest dropped or changed digits. These are the errors a listener cannot notice from
the English alone. A per-row check between what was heard and what the model said, shown as a
small note under the row, lets the listener ask again at the right moment. It changes no audio.

Separately, for the first 3.5 minutes of that call the meeting app's devices were not the
BlackHole pair, so the other side's Japanese reached kana's microphone path and was shown
untranslated. kana can tell: Japanese on the microphone path at the start of a meeting-mode
session means the meeting app is not set up as Setup says.

## Engine

### The translation check (`kana/check.py`)

Runs in both directions, in meeting and room mode, when `--check on` (the default; `--check off`
turns it off). A row is checked once the pairer has sealed it (no more text can join it) and it
has both a source and a translation; a row is never reported twice with the same result. Rows
with `echo: true` and rows with no translation are not checked. The check never touches audio,
rows or pairing: it only emits.

**Numbers.** Values are read from both sides:

- Japanese side: Arabic digits half- and full-width with `,` and `.`; kanji digits 〇一二三四五六七八九;
  十 百 千 as multipliers; 万 (10^4) 億 (10^8) 兆 (10^12) as scale words, mixed forms such as
  3万5千 (35,000), 1.5億 (150,000,000), 三十 (30). 数 before a scale word (数百億 = several tens of
  billions) gives a *magnitude-only* value: the scale, with the mantissa unknown. Counters and
  units after a number (円 個 人 件 回 社 名 台 分 時 日 月 年 % ％ パーセント) are stripped; `N時` and
  `N月` keep the number (hour, month). A number immediately followed by `時` or a `:` time keeps the
  hour only (10:30 → 10).
- English side: digits with `,` and `.`; `k`/`K` (10^3); `hundred` `thousand` `million`
  `billion` `trillion` as scale words including `a hundred` / `a thousand`; number words from `one`
  to `ninety-nine` and compounds (`twenty-two`, `two hundred`). `several`/`a few`/`tens of`/
  `hundreds of` before a scale word gives a magnitude-only value. Month names map to their
  number (November = 11) so `11月` and `November` match. Ordinals (`3rd`) are the number.
  `hh:mm` times keep the hour.

Matching: two values match when they are equal to three significant figures, or when one is
magnitude-only and the other is within the same power of ten. The check reports when **both
sides have at least one value** and some source value has no match on the translation side:

- if a translation value differs from that source value by a factor of exactly 10^k for
  k ≥ 2 (allowing the three-figure rounding), kind `magnitude`;
- otherwise kind `number`.

A translation side with no values at all ("a few", "many") is not reported. Translation values
with no source counterpart are not reported on their own (the model expanding "a dozen" is not a
mistake a listener needs). Years (1900–2099) match as plain numbers.

**Negatives.** Each side gets a polarity from predicate-level negation markers, counting markers
and taking odd = negative, even = affirmative, so a double negative is affirmative:

- Japanese markers: ない 無い ません なかった ませんでした なく なくて ず ずに ぬ じゃない ではない できない
  できません いない しない and the ん contraction (わからん). Not counted (they are not negations in
  meaning): なければ / なきゃ / ないと / なくては / ねば (obligation), しかない / だけしか (only),
  かもしれない (might), に違いない (surely), じゃないですか / ではないでしょうか / じゃん / ではないか at the
  end of a clause (rhetorical or suggestion), なくても (even if not).
- English markers: not, n't, no (determiner), never, none, nothing, nobody, nowhere, neither, nor,
  without, cannot, lack / lacks / lacking, unable, fail(s/ed) to. Not counted: "not only", "not just",
  "no doubt", "no problem", "nothing but".

The check reports kind `negation` when the two polarities differ. Both sides are compared per
row (after pairing v2 a row is about one sentence).

**The event.** One `check` event per reported row:

```json
{"t": 1794481320.114, "ev": "check", "dir": "in", "row": 12, "kind": "magnitude", "src": "数百億円", "dst": "several hundred million yen", "expect": "tens of billions"}
{"t": 1794481330.114, "ev": "check", "dir": "in", "row": 15, "kind": "number", "src": "22人", "dst": "20 members", "expect": "22"}
{"t": 1794481340.114, "ev": "check", "dir": "in", "row": 19, "kind": "negation", "src": "開かない", "dst": "", "expect": "negative"}
```

`src` is the triggering source fragment (the number with its counter, or the clause with the
negation), `dst` the translation fragment it was compared with or `""`, `expect` how the source
value reads in the translation's language: the formatted number (`"30,000"`, digits grouped by
thousands for English, `3万` style for a Japanese translation of an English number), a magnitude
phrase (`"tens of billions"` / 「数百億」), or `"negative"` / `"affirmative"` for the source's polarity.
The events log gets a `check` line with the same fields. Terminal mode prints
`[check] in#12 magnitude: 数百億円 → several hundred million yen (expect tens of billions)`. The
saved `.md` transcript gets an italic line under the row: `— check: 数百億円 → tens of billions`
(`— check: source is negative`); the `.srt` is unchanged.

**Measurement before merge.** Replay the 2026-11-16 events log (private, in
`~/Library/Application Support/kana/transcripts/`; the file is never copied, quoted or committed)
through `kana.replay` with the check enabled, for both directions. The accuracy report next to it
names the seven negation flips and the two hundred-fold errors in English paraphrase; find their
rows and confirm the check reports them. Then read every reported row privately and count true and
false reports per kind. Bar: the nine known errors are reported; false reports stay under one per
fifty checked rows per kind; otherwise tighten the lists until they do. Write the counts only
(rows checked, reports per kind, true/false per kind, the rules that had to change) to
`docs/research/2026-11-30-translation-check.md`. No call text, names, prices or companies in it.

### The meeting-devices warning

Meeting mode only (room mode shares one microphone by design). The outbound direction gets the
mirror of the inbound echo check: `meeting_language_checker(in_lang, out_lang)` decides from an
outbound utterance's first input-transcription chunks whether it is clearly the *meeting's*
language (6 or more letters of the meeting's script and more than twice as many as Latin words;
the same thresholds as `own_language_checker`, only the verdict is inverted). It runs only when the
two languages differ by script, like the inbound check. Each decision is a `mic_language` line in
the events log (`seq`, `meeting: true|false`). Nothing is muted or changed.

Among the **first six outbound utterances** of the session (no wall clock: the listener may not
press Talk for a while), when **two** are decided as the meeting's language, the engine emits once:

```json
{"t": 1794481420.0, "ev": "warn", "kind": "meet_devices", "dir": "out", "lang": "ja", "meet_mic": "BlackHole 2ch", "meet_spk": "BlackHole 16ch", "inbound_silent": true, "text": "The meeting's Japanese is reaching your microphone, not kana's capture. In the meeting app set Microphone to \"BlackHole 2ch\" and Speakers to \"BlackHole 16ch\"."}
```

`lang` is `--out`, `meet_mic` / `meet_spk` are the `--meet-mic` / `--meet-spk` values,
`inbound_silent` is true when the inbound voice gate has not opened once so far (the capture
side hears nothing, which is what a wrong speaker setting looks like). `text` is English, for
terminal mode and older apps (language names for the text: en English, ja Japanese, zh Chinese,
ko Korean, hi Hindi, es Spanish, fr French, de German, pt Portuguese, otherwise the code). The
event is sent at most once per session; the events log gets a `warn` line; terminal mode prints
`[warn] ` + text. After the sixth outbound utterance the detector stops (a late Japanese on the
microphone path is the room's own speaker leaking, which is normal).

`warn` is a new event kind, additive. Future warnings reuse it with another `kind`; an app that does
not know a kind shows `text`.

### Tests

- `tests/test_check.py`: Japanese and English number reading (each form above, full-width digits,
  counters, times, months, magnitude-only), matching and the three kinds, the negation lists and
  every exclusion, double negatives, rows with no translation values, echo rows skipped, one
  report per row, `--check off`.
- `tests/test_events.py`: the `check` and `warn` shapes encode.
- `tests/test_session.py` or a new test: the outbound detector over a fake session, warn after
  the second meeting-language utterance among the first six, never twice, never in room mode,
  never after the sixth utterance, `inbound_silent` both ways.
- Replay: `kana.replay` collects `check` events in its `Result` so the measurement above is a
  command (`python -m kana.replay <events> --dir in --check`).
- The suite stays green (207 tests before this change).

### Docs

`docs/ENGINE.md`: `--check` in the flags table; `check` and `warn` in the events list with the
examples above; a "Translation check" section (what is read, how it matches, what is not
reported, the measurement) and a "Meeting devices" paragraph under the own-language section.
`docs/ARCHITECTURE.md`: a paragraph on the check being a side emitter off the sealed pairer.
`CHANGELOG.md` under Unreleased (engine side; the app side is added at merge time to avoid a
second conflict on that file). `docs/ROADMAP.md`: the "Number and negation guard" and "Translate
Japanese whichever side hears it" items get a status line like the room-mode item.

## App

### The check note

`EngineEvent` gains `expect`, `src`, `dst` (strings) and the `warn` fields (`lang`, `meet_mic`,
`meet_spk`, `inbound_silent`). `TranscriptRow` gains `check: RowCheck?` (`kind`, `src`, `expect`).
On a `check` event the row with that `dir` and `key` gets it (a later event for the same row
replaces it).

`TranscriptRowView` shows, under the translation text in the translation column, one line at 11 pt
in a warm amber (`Theme.noteAmber = #F5C518` at 0.9 alpha on the dark surface; add it to Theme),
with a small `exclamationmark.circle` glyph before it:

- `number` / `magnitude`: "Source says 数百億円 (tens of billions)" — format `Source says %@ (%@)` with
  `src` and `expect`. Japanese UI: 「原文は 数百億円（tens of billions）」 (`原文は %@（%@）`).
- `negation`: `expect == "negative"` → "Source is negative" / 「原文は否定」;
  `"affirmative"` → "Source is affirmative" / 「原文は肯定」.

Tooltip on the note: "kana checked the numbers and negatives in this row against what was heard.
The audio was not changed." / 「kana がこの行の数字と否定を原文と照合しました。音声は変えていません。」
The mini bar captions do not show the note (stability). Rows copy as before.

### The warning card

A `warn` event sets `engine.lastWarning` (text + kind + fields), shown with the existing non-fatal
error card styling (triangle glyph, dismiss ×) directly above the transcript, and cleared at Stop
or on dismiss. For `kind == "meet_devices"` the app renders its own localised text from the fields
(so Japanese UI gets Japanese), falling back to `text` for unknown kinds:

- EN: `The meeting's %@ is reaching your microphone, not kana's capture. In the meeting app set Microphone to "%@" and Speakers to "%@".` with the language name (ja → Japanese, from the existing language tables), `meet_mic`, `meet_spk`.
- JA: 「相手の%@がkanaの取り込みではなくマイクに入っています。会議アプリでマイクを「%@」、スピーカーを「%@」にしてください。」

The card does not appear in room mode (the engine never sends it there). A new warning replaces
the old one. It does not change the mark state or the dot.

### fake_engine

- `app/fake_engine.py`: the meeting-mode script gains one inbound row whose translation has a
  hundred-fold error and emits a `check` event (`magnitude`) for it after the row, and one row
  with a `negation` check; `FAKE_ENGINE_WARN=meet_devices` (env) emits the `warn` event 3 s after
  `ready` with the fake device names. Room mode unchanged.

### Renders and checks

`kana --render-check <dir>` (with `--lang ja`), following `--render-mode`: the panel with a
transcript holding a `magnitude` note and a `negation` note, and the panel with the meeting-devices
warning card. Save as `docs/images/check-note{,-ja}.png` and `docs/images/meet-devices{,-ja}.png`.
Device names in the renders are the fake ones; the renders never show this Mac's devices.
`app/build.sh`, `app/check_l10n.sh`, `app/check_talk_key.sh` must pass.

### Docs

README.md and README.ja.md: one bullet in the features list for the check ("kana compares the
numbers and negatives in each translation with what was heard and notes a mismatch under the row;
the audio is unchanged") and one line in the Setup/Meet section for the warning. The app side's
CHANGELOG lines are handed over in the report, not committed (see Engine › Docs).

## Out of scope

Correcting the audio or re-asking the model; a glossary (needs its own measurement, ROADMAP);
names; question marks lost in translation; checks on the mini bar.

## Edit log

- 2026-11-30 kana session: written as the owner-away default after a week with no word on the room-mode build; from the ROADMAP items and the 2026-11-16 accuracy report (counts only).
