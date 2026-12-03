# Translation check: measurement before merge (2026-11-30)

The spec (`docs/superpowers/specs/2026-11-30-translation-check-and-meet-devices.md`, "Measurement
before merge") asks for the 2026-11-16 call to be replayed through the check, the nine known
errors located and every report read privately. This file holds counts and rule changes only:
no call text, names, prices or companies. The private files were read in place and not copied.

## What could be measured

- **The 2026-11-16 call has no events log.** The per-call `.events.jsonl` was built after that
  call (it is the first action in its analysis), so `kana.replay` cannot replay it. What exists is
  the saved transcript: 837 rows paired by pairing v1, which the call analysis estimated put the
  right source beside the right translation in only about 35–40 % of inbound rows.
- So the check was run on the saved rows as they are (`kana.check.RowChecker`, the same code the
  sealed-row hook calls), inbound Japanese → English. The 18 outbound rows have no translation
  and are not checked. Rows that the live engine would mark `echo` (decided with
  `own_language_checker`, as `kana.replay --check` does) were skipped: 20.
- Every report was read and put in one of three classes: **true** (the translation really
  differs from the source in that respect), **false** (both sides of the row are the same speech
  and the check is wrong) and **misaligned** (the row's two sides are different speech, or one
  side is cut off: a v1 pairing artefact, not something the check can judge).
- Four known errors sit in v1 rows whose source and translation were saved in different rows. For
  them the source was paired with the translation row(s) it belongs to, cut where the English
  sentence ends, which is how pairing v2 forms a row.
- As a second, non-private set, the four synthetic recordings in `tests/data/` (real model, TTS
  speech, pairing v2) were replayed with `python -m kana.replay <file> --dir in --check`.

## Counts (final rules)

2026-11-16 call, saved rows, inbound: **439 rows checked** (both sides, not echo).

| Kind | Reports | True | False | Misaligned (v1) | False per checked row |
|---|---|---|---|---|---|
| `magnitude` | 1 | 1 | 0 | 0 | 0 / 439 |
| `number` | 4 | 0 | 1 | 3 | 1 / 439 (1 per 439) |
| `negation` | 28 | 6 | 6 | 16 | 6 / 439 (1 per 73) |

The bar (false reports under one per fifty checked rows per kind) holds for every kind. Counting
the misaligned reports as false as well, `negation` is 22 / 439 (1 per 20) and `number` 4 / 439;
those come from rows whose source is not beside its own translation, which pairing v2 fixed.

The one false `number` report is a source number the speech recogniser split into two (a
mishearing in the source column; the English was right). The six false `negation` reports:
four rows with several clauses where one side expresses the negation twice or once more than the
other (the parity flips), one rhetorical question, one hedge. Of the six true negation reports,
four are known errors and two are real errors the accuracy report did not list as negation flips
(one lost negation, one statement turned into a negative suggestion).

**Known errors: 8 of 9 reported.**

| Known error | Reported |
|---|---|
| 2 hundred-fold errors on 万 / 億 | 2 of 2, kind `magnitude` (one on a re-paired row) |
| 7 negation flips | 6 of 7, kind `negation` (three on re-paired rows) |

The miss: the English kept a "not" but attached it to another predicate, so both sides have one
negation and the polarities agree. A marker count cannot see this; it would need clause alignment,
which the spec leaves out. One of the six found is reported with `expect: affirmative` on its
saved v1 row (two negations in the long Japanese row, one in the cut English) and with
`expect: negative`, correctly, on the re-paired row.

Synthetic recordings (`tests/data/`, pairing v2): **65 rows checked**, 2 reports, both `negation`,
both false: the English said the negation with a word that is no marker ("pending", "having
trouble deciding"). 2 / 65 is above one per fifty on this small set; no list change fixes it
without reading meaning.

## Rules that had to change

Each change was kept only if it lowered false reports on the saved rows without losing a known
error. All keep the spec's semantics; they are listed in the code as `*_MEASURED` or marked
"measured 2026-11-30".

Numbers:

1. A lone 1 on the source side (1つ, 一回, 一人, 1個: English says "one", "a", "once", "alone")
   is not read; 1月, 1時, 1日, 1年 and 1 with a scale word (1億) still are. (1 false `magnitude`
   report.)
2. English "one" with no scale word after it is not read on the source side (it is a pronoun more
   often than a count); on the translation side "one", "a", "an", "once", "single" only match a
   source value, they never trigger a report or count as the translation having values.
   (2 false `number` reports.)
3. 割 is read with its percentage too: 9割 matches 90 %. (Needed for a known error to reach the
   negation check: the number check runs first.)

Negation:

4. しか … ない within one clause is "only" (しか届かない, だけしか … ない), like しかない; しか in
   もしかすると, たしか, しかし, しかも does not count. (1 false report; and one known error that
   was hidden by an extra negation in the same row is now reported.)
5. なし (在庫なし, 説明なし) is a negation marker: the counterpart of English "no" / "without".
   (2 false reports.)
6. Not counted: ないし ("or"), なくなる / なくなった ("disappear", "run out"). (2 false reports.)
7. English question tags (isn't it?, don't you think) are not counted, the mirror of
   じゃないですか. (1 false report.)
8. ないと counts as obligation only before いけない / いけません / だめ: ないと思う ("I don't think")
   is a negation. Taking ないと as obligation everywhere was measured: 5 more false reports, 1 fewer.
   なければ likewise counts as obligation before ならない / いけない / だめ or at a clause end; a
   conditional なければ ("if not") is a negation.
9. English "unless" is a negation marker, the counterpart of ない限り (from the synthetic set).

Written in before the measurement, as part of the spec's lists: すみません / すいません / 申し訳
ありません (apology), 少ない / 危ない / 間もなく / 何となく (words containing ない or なく), まず /
はず / わずか / ずつ / ずっと (words containing ず), ず / ぬ / ん counted only after the verb forms
they negate, and a list of words with kanji numerals that are not numbers (一緒, 十分, 統一, 万全, …).

## Reproduce

```sh
.venv/bin/python -m kana.replay tests/data/2026-11-16-tts-clean.events.jsonl --dir in --check
```

For a call recorded with 0.2.0 or later, `python -m kana.replay <file>.events.jsonl --dir in --check`
(and `--dir out`) prints the counts and every `check` event.
