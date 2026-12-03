# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.1] - 2026-12-03

### Added

- **Room mode (in person).** `--mode room` makes kana work with no meeting app and no BlackHole: one room microphone (`--room-mic`, the iPhone Continuity microphone works), your earphones (`--spk`) and a room speaker (`--room-spk`, the Mac's speakers by default). The talk key decides where the microphone goes: talk off, the room is translated into your earphones; talk on, your speech is translated and played for the room; after talk is released the microphone goes nowhere until the room speaker has finished plus `--room-tail` ms (500), so the Mac never translates its own Japanese back to you. One capture is shared by a router (`kana/room.py`) that feeds the other direction zeros; both sessions stay open on fixed devices. Earphones equal to the room speaker, or a virtual cable as earphones, are refused at start-up; `--passthrough` with room mode is refused. Spec: docs/superpowers/specs/2026-11-19-room-mode.md; docs/ENGINE.md, "Room mode".
- A `room` event (`listening` / `speaking` / `settling`) right after `ready` and on every change in room mode, `room` lines in the events log (with `queued_ms` while settling), and `[room] <state>` in terminal mode.
- `audio.Playback.queued_ms()` and `played()`: how much audio a playback device still holds and has played.
- **Online | In person switch (app).** A 112 × 28 pt slider in the panel header, between the state dot and EN | JP, with the kana mark as its knob: it springs across in about 420 ms and turns 180° on the way, so In person shows the mark flipped (red bracket top-left), also on the header mark and the mini bar mark (not the menu-bar icon). The chrome accent crossfades from the brand red to #7C8CFF (slider, talk bar highlight, live dot ring, room state chip); the language card re-labels "Meet hears" → "The room hears" and the device rows swap with a short slide-and-fade. Reduce Motion: a 150 ms crossfade, no slide or turn. Locked while a session is live ("Stop to switch"); saved as `Prefs.mode` (`meeting` | `room`). Spec: docs/superpowers/specs/2026-11-19-room-mode.md.
- **In person devices.** Three pickers, remembered apart from the Online pair: **Room microphone** (default the Mac's built-in microphone), **Your earphones** (the room speaker is left out of the list) and **Room speaker** (default the Mac's speakers). Start refuses in the panel when the earphones and the room speaker are one device, before launching the engine, which then runs with `--mode room --room-mic … --spk … --room-spk …`. No pass-through in person; the ••• (and right-click) "Keep Meet audio on…" toggle is hidden there.
- **Talk bar in person.** "Hold ⌥ right to speak to the room" over "Listening pauses while your Japanese plays", and a state word from the engine's `room` events: Listening / Speaking / Settling… (聞いています / 話しています / 待機中…). The transcript legend reads "↓ from the room".
- **Setup in person.** Step 1 shows "Not needed in person" with a muted tick instead of the BlackHole checks and the install button, counts as done, and the Meet settings are hidden.
- **`app/fake_engine.py --mode room`.** `ready` with `"mode": "room"` and room device names, a `room` event `listening` after ready, `speaking` on talk on, `settling` for 1.5 s after talk off, then `listening`; inbound rows only while listening. Same-device earphones and `--passthrough` are fatal as in the engine. Meeting output unchanged.
- `kana --render-mode <dir>` (with `--lang ja`): offscreen stills of the panel Online, In person and 40 % through the switch, and the mini bar In person; `docs/images/mode-*.png` come from it. The mode is not saved and the device pickers read a scratch defaults domain, so the stills never show this Mac's devices.
- **Translation check (engine).** Once a row is final, `kana/check.py` compares the numbers (Japanese and English readers: digits, kanji numerals, 万/億/兆, scale words, magnitude-only 数百億 / "tens of billions", months, hours) and the negation polarity of its source and translation, in both directions and both modes, Japanese ↔ English. A mismatch is one `check` event (`kind` `magnitude` / `number` / `negation`, `src`, `dst`, `expect`), a `check` line in the events log, `[check] …` in terminal mode and an italic `— check: …` line under the row in the saved `.md` (the `.srt` is unchanged). Echo rows and rows without a translation are skipped; audio, rows and pairing are never touched. `--check on|off`, default on. Measured on the 2026-11-16 call: 8 of the 9 known errors reported, false reports under one per fifty checked rows for every kind (docs/research/2026-11-30-translation-check.md). Spec: docs/superpowers/specs/2026-11-30-translation-check-and-meet-devices.md; docs/ENGINE.md, "Translation check".
- **Meeting-devices warning (engine).** In meeting mode the outbound direction decides for each of its first six utterances whether the microphone is hearing the meeting's language (`mic_language` lines in the events log); at the second such utterance the engine sends one `warn` event, kind `meet_devices`, with `lang`, `meet_mic`, `meet_spk`, `inbound_silent` and an English `text`, and prints `[warn] …` in terminal mode. Never in room mode; nothing is muted. `warn` is a new, additive event kind for future warnings. docs/ENGINE.md, "Meeting devices".
- `python -m kana.replay <events> --dir in|out --check`: the translation check on a replayed call, its counts and every `check` event (`Result.checks`).
- **Translation check note (app).** When the engine reports a `check`, the translation gets a small amber line under it, "Source says 3億円 (300,000,000)" or "Source is negative" / 「原文は否定」, with a tooltip saying the audio was not changed. Panel only; the mini bar captions leave it out.
- **Meeting-devices warning (app).** A `warn` event shows a dismissable card above the transcript; for `meet_devices` the app writes its own English or Japanese text naming the microphone and speaker to set in the meeting app, and shows the engine's `text` for any other kind. Never shown In person; cleared at Stop; does not change the mark or the dot.
- `kana --render-check <dir>` (with `--lang ja`) draws the check note and the warning card offscreen; `docs/images/check-note*.png` and `meet-devices*.png` come from it.
- **`app/fake_engine.py`**: the meeting script has a hundred-fold error row and a flipped-negative row, each followed by a `check` event; `FAKE_ENGINE_WARN=meet_devices` sends the `warn` event 3 s after `ready`. Room mode output is unchanged.

### Changed

- `ready` now always carries `mode`: `"meeting"` or `"room"` (pass-through keeps `"passthrough"`). Before, a live `ready` had no `mode`.
- The panel header drops the "kana" wordmark to fit the mode switch on one row with EN | JP and the actions (the mark is the logo; its tooltip says kana). The icon buttons are 26 pt wide instead of 28.

## [0.2.0] - 2026-11-16

### Fixed

- **The engine survives audio device dropouts.** When a capture or playback stream stops mid-call (the meeting app drops and rejoins, a headset switches profile, a device goes away for a moment), the engine used to keep running deaf or mute until it was restarted; on the 2026-11-16 call translation stopped at 10:57:54 while the meeting went on. Now it notices within about 2 s, says "<device> stopped; reopening" (non-fatal), re-reads the device list and reopens all streams by name with backoff while the translation sessions stay connected, and exits fatally only if the device is still gone after about 60 s. Each step is a `device` line in the events log (docs/ENGINE.md, "Audio device dropouts").
- **Transcript rows pair the right source with the right translation.** On the 2026-11-16 call only about 35–40 % of inbound rows did: run-on Japanese reached the pairer only at its next 。, 20–30 s after its translation, and took the translation that came next, which shifted every later row. Measured on the real model, Live Translate streams the source a chunk a second, each about 0.3 s ahead of its translation, and sends no turn signals (docs/research/transcription-timing.md). Pairing v2 (`kana/pairing.py`, spec docs/superpowers/specs/2026-11-16-pairing-v2.md) takes every chunk as it arrives and cuts rows where the English ends a sentence and the Japanese reaches a clause end; a row may hold one long turn and several English sentences, but a source is never shown beside a translation that is not its own. Both sides now appear as they are spoken instead of a sentence at a time. On three recorded sessions every checked pair is right (v1: about half).

### Changed

- A `transcript` event now carries one transcription chunk (or the part of one that went to its row) as it arrives, not a finished sentence. The fields are unchanged and `row_text` is still the whole side of the row, which is all the app uses; `app/fake_engine.py` streams rows the same way. The sentence-level pairer is kept as `kana/pairing_v1.py` for replay comparisons.
- A saved row without its source yet is written after 30 s instead of 12 s, so a late source can still fill it.

- **The mini bar carries the captions.** Minimised, kana is one 640 × 108 pt bar: the newest line you heard at 20 pt (two lines at most; a long turn scrolls up instead of being cut mid-sentence) with the previous line smaller and dimmed above it. Still hidden from screen sharing, draggable, and back where you left it; a spot saved for the old, smaller bar is moved fully onto the screen. Expand and close appear in place of the session dots on hover.
- **Mic in the mini bar is a button.** It toggles talk like a tap of the talk key or a click on the panel's talk bar, and turns orange while you talk; disabled until a session is live. The mark is still Start / Stop and breathes while live.

### Added

- **English from the room is not re-voiced in your ears.** When an inbound utterance is clearly already the language you hear (for `--in en` against a non-Latin meeting language: at least 3 Latin words in its first chunks, outweighing any kana the Japanese transcriber wrote for the first word), it is still transcribed and paired but its audio is not played, and its `transcript` events carry `"echo": true` so the app can grey the row later. `--voice-own-language on` plays it as before. Each decision is logged in the events log (docs/ENGINE.md, "Own language coming back").
- **Raw events log per call.** Next to the saved .md and .srt, `YYYY-MM-DD-HHMM.events.jsonl` records every server message kind (transcription chunks, turn signals, audio, usage, go_away, resumption), the session lifecycle with close reasons, utterances, keepalives, every transcript op and the engine's exit reason (docs/ENGINE.md, "Events log"). Not written with `--no-save`; no audio, handles or keys.
- **Offline pairing replay.** `python -m kana.replay <file>.events.jsonl` re-feeds a call through the engine's text path and pairer and prints the rows (`--logged`: the rows the app showed). The pairing tests replay three recorded sessions.
- **`tools/replay_tts.py`.** Synthesises a Japanese meeting with two `say` voices, runs the real engine on it silently (output to BlackHole 2ch) and reports when the transcriptions arrived.


- `kana --render-minibar <dir>` (with `--lang ja`): offscreen stills of the mini bar idle, live, talking, on hover and with a long caption. `docs/images/minibar-*.png` come from it.

### Removed

- **The separate caption strip** and its **Captions** switch (••• menu and the menu-bar right-click menu). With the panel open the transcript is on screen; minimised, the mini bar shows the captions.


## [0.1.1] - 2026-11-13

Same day as 0.1.0, after the first real call and a design pass on the panel.

### Added

- **Language switch.** EN | JP in the panel header and in Setup, applied live; on first run Setup asks for the language before the steps. Japanese strings proofread.
- **Credit line.** "powered by zag" with the ZAG wordmark under the panel footer and at the end of Setup, in English and Japanese; click opens withzag.com. Trademark note in docs/BRAND.md and the READMEs.


### Changed

- **Panel header and footer redesigned.** The state is one dot after the wordmark (orange with a ping while live, green while audio passes through untranslated, grey idle; the word is the tooltip). The footer is one row: a yen chip on the left (time, dollars and skipped silence in the tooltip), "powered by zag" in the middle, and ↓ ↑ per direction on the right, coloured by state. The Quit button is gone; × and ⌘Q quit.
- **Plainer words.** The idle state is "Not translating" (通訳オフ), the toggle "Keep Meet audio on when not translating"; "Pass-through" no longer appears in the UI.
- **Japanese proofread.** Fourteen strings reworded; "live" and "connecting" no longer share 接続中.

## [0.1.0] - 2026-11-13

First public release. Built and used on the author's Mac (Apple silicon); the first real Google Meet call is logged in docs/VERIFICATION.md. Not notarised: see the Gatekeeper steps in the README.

### Added

- **Japanese UI.** The whole app (panel, mini bar, captions hint, ••• and menu-bar menus, Setup, tooltips, error headings and the app's own error messages) is available in Japanese. It follows the macOS language (Japanese when the first preferred language is Japanese) and ••• › Language overrides it with System / English / 日本語, applied live. Strings live in `app/Resources/{en,ja}.lproj/Kana.strings` behind a small `L10n` helper; `app/check_l10n.sh` checks that every string has both languages. The microphone prompt is translated too. Engine messages, product and device names stay in English. Offscreen renders take `--lang ja`.

- **OpenAI as a second engine (opt-in).** `--provider openai` (or `--model gpt-realtime-translate`) runs both directions on OpenAI's realtime translation model over its websocket, with the same voice gate, transcripts, pairing, latency events and playback. It needs `OPENAI_API_KEY` (a missing key is one fatal error); `--env-file` reads keys from another `.env`. Cost is priced at $0.034 per minute of audio sent and marked `est: true` on `usage` and `audio` events, because the endpoint reports no usage. No register control: `--register business` is refused on it. Gemini stays the default and is unchanged.
- `tools/latency_bench.py --provider openai` measures it on the same clips.
- App: ••• › Engine (Gemini / OpenAI), persisted; an optional OpenAI key card in Setup, stored in the login Keychain (account `OPENAI_API_KEY`); Business keigo is disabled while OpenAI is chosen, and the cost shows "est.".
- **Pass-through when idle.** While the app is open but not live, `--passthrough` copies BlackHole 16ch to your earphones and your microphone to BlackHole 2ch, untranslated, at the devices' native rate (no key, no network), so Meet works as a normal call between sessions. Start swaps in the interpreter, Stop swaps it back. The pill reads "Passing through" and the talk bar "Meet hears your mic directly · mute in Meet": the microphone is not gated by talk there. It refuses a BlackHole earphone and never writes to BlackHole 16ch. `ready` carries `mode: "passthrough"`. Toggle: ••• › Pass audio through when idle (on by default).
- **Talk key: hold Right ⌥ to talk, tap to toggle.** The default talk key is Right ⌥ (hold = push-to-talk, a tap under 350 ms latches, a second tap stops). ••• › Talk key and Setup › Permissions offer Right ⌘, Fn/🌐 and the old ⌃⌥Space. The pill and tooltips show the chosen key.
- **Mini bar Start/Stop.** Clicking the mark in the minimized bar starts a session with the saved devices and languages, or stops it; the mark breathes while live (opacity only under Reduce Motion).

- **Windows groundwork in the engine (not yet run on Windows).** A per-platform data folder (`%LOCALAPPDATA%\kana` on Windows), `--host-api` (WASAPI on Windows by default, no filter on macOS), VB-Audio cable names (`CABLE-A`/`CABLE-B` defaults on Windows, either end of a cable, MME's 31-character names), cable-aware pass-through checks, UTF-8 stdio and console push-to-talk on Windows. macOS behaviour is unchanged. Audit and design: `docs/research/windows.md`, `docs/superpowers/specs/2026-11-13-windows-design.md`.

Engine (`python -m kana`):

- **Two directions at once.** Inbound: meeting audio from BlackHole 16ch is interpreted and spoken into your earphones. Outbound: your microphone is interpreted and spoken into BlackHole 2ch, which the meeting app uses as its microphone. Each direction runs its own Gemini Live session.
- **Default model** `gemini-3.5-live-translate-preview` (Gemini Live Translate, voice-preserving speech-to-speech), with `--model gemini-3.8-live` as a stable fallback driven by a translate-only system instruction.
- **Register control.** `--register default` keeps Live Translate in both directions, with your voice and your register. `--register business` moves outbound Japanese to `gemini-3.8-live` with a keigo instruction, which guarantees です・ます and keigo in a stock voice. The evaluation is in `docs/REGISTER.md`.
- **Any language pair** through `--in` and `--out` (BCP-47 codes). Defaults: you hear English, the meeting hears Japanese. Same-language speech is not echoed.
- **Push-to-talk.** Outbound starts muted. Space toggles it in the terminal.
- **Long calls.** Session resumption handles, context window compression, `go_away` handling and reconnect with 1 s / 2 s / 4 s backoff keep each direction alive past the per-connection and per-session limits.
- **Voice-activity gating** (`--vad auto`, the default) in both directions: an energy gate with a learnt noise floor, 300 ms pre-roll and a measured 2 s hangover. Silence is not sent and not billed. `--vad off`, `--vad-threshold` and `--vad-hangover` tune it.
- **Cost from the API's own counts.** A `usage` event reports the audio and text tokens Google counted for each direction and their price. The per-second `audio` event carries the running cost.
- **Latency readout.** A `latency` event per utterance (speech onset to first audible translated audio, and source to translated transcript), and the running median in each `audio` event.
- **Saved transcripts.** Each run writes a Markdown table and an SRT file to `~/Library/Application Support/kana/transcripts/`. `--no-save` and `--save-dir` control it.
- **JSON-lines protocol** (`--json`): events on stdout (`ready`, `saved`, `talk`, `session`, `transcript`, `latency`, `audio`, `usage`, `error`, `bye`), commands on stdin (`talk`, `quit`), and `--list-devices --json`. The `ready` event names the register and the model each direction uses. The reference is `docs/ENGINE.md`.
- **Loop guard.** The engine refuses to start when both directions would capture the same device or when the earphones and the meeting microphone are the same device.
- **Test seams.** `--in-file` / `--out-file` WAV injection (playback starts once the session connects), `--dump-in` / `--dump-out`, `--only in|out`, unit tests including a reconnect chaos test, a register evaluation script, and one opt-in live test.

App (`kana.app`, SwiftUI, macOS 14+):

- **Menu-bar panel** with Start/Stop, a Talk toggle, ⌃⌥Space from any app, mic and earphone pickers, a live two-column transcript and per-direction session state. Engine errors are shown, never swallowed.
- **Language cards** ("You hear …", "Meet hears …") with a swap button and presets pairing English with Japanese, Chinese, Korean, Spanish, French, German, Hindi or Tamil, plus a custom BCP-47 pair.
- **Business keigo switch** under the language cards when the meeting hears Japanese. It passes `--register business`; off by default. The stock-voice trade-off is in its tooltip.
- **Floating captions**, off by default. A small click-through strip at the bottom of the screen with the newest inbound line and the one before it, above other apps.
- **Hidden from screen sharing** by default. The panel and the caption strip stay out of shares, recordings and screenshots unless you turn on "Visible in screen share".
- **Setup doctor** (••• › Setup…, and automatically after a start fails with a device or key error). Checks both BlackHole devices, microphone and Accessibility access, the key and the meeting settings, shows the install line, and plays a test tone through each BlackHole device to confirm it is wired.
- **API key in the Keychain.** The key is stored in the login Keychain and passed to the engine in its environment, never on the command line. A `.env` file still works as a fallback.
- **Latency badge and cost meter** in the footer: median delay for each direction, running cost in USD and approximate yen from the engine's token-based figure, and the silence the voice gate skipped.
- **Transcripts menu.** A "Save transcripts" toggle, "Open Last Transcript" and "Transcripts Folder".
- **Fake engine** (`app/fake_engine.py`) for testing the app without audio, a key or a network.
- Built with `app/build.sh` and the Command Line Tools only.

- **One-shot install.** `app/release.sh` builds a DMG with the Python engine bundled inside `kana.app` (`app/bundle_engine.sh`, a pinned relocatable Python 3.13), so no Homebrew, Python or terminal is needed. First launch runs a Setup flow: one click downloads and installs both BlackHole drivers with a single administrator prompt (installer SHA-256 and signer checked), then the Gemini key, then microphone and Accessibility access. `kana --driver-install-dry-run` prints the admin command without installing.
- **Playback catch-up** (`--catch-up on`, the default). While playback is behind the model, its streamed silence is skipped, so the first translated audio arrives sooner: median speech onset to audio 1954 → 1632 ms (en→ja) and 2360 → 1961 ms (ja→en) in the benchmark. `tools/latency_bench.py` and `docs/LATENCY.md` hold the method, every candidate tried and the numbers.
- **Faster meeting capture** (`--capture-latency low`, the default). The BlackHole 16ch input opens at PortAudio latency `low` with 10 ms blocks, collected into 100 ms chunks, so each chunk of meeting audio reaches the model about 60 ms sooner (67 → 7 ms after its last sample, measured on the BlackHole loopback with `tools/capture_latency.py`). Microphones keep the defaults. `--capture-latency default` restores the old capture.
- **`--backend developer|vertex`** (default `developer`). `vertex` runs the same Live Translate sessions on Vertex AI at location `global` with Google Cloud application-default credentials and `--gcp-project`; `ready` reports the models with an `@vertex` suffix. Measured against the Developer API in `docs/LATENCY.md`.
- **Transcript rows paired by timing**, not order, so a short tag the model folds into the previous sentence no longer shifts every later row.
- **App polish.** Opening animation from the design handoff (brackets trace in, once per launch), eased connecting spin, flicker-free minimize and expand, panel stays open until ×, launching kana again opens the panel, and builds sign with a stable local identity so macOS keeps the Accessibility grant across rebuilds.

### Changed

- **The panel's × quits kana**, stopping a live session or pass-through cleanly first (the same path as ••• › Quit kana). Reopen kana from Applications or Spotlight.

- Renamed from meet-translate to kana. The Python package is now `kana` (`python -m kana`, console script `kana`), and the app is `kana.app` with the bundle id `com.selvaragulkumar.kana`.


### Fixed

- **An idle direction no longer gets closed by the server.** With the voice gate closed nothing was sent, and after about 4 minutes of a silent meeting Gemini closed the inbound session ("1008 Session closed due to client inactivity"); the reconnect lost a second or two of speech and showed a warning. While a session is up, muted or not, the engine now sends 100 ms of zero-filled silence after every 20 s with nothing sent (never microphone audio while muted) (about 0.5 % of the gated audio, billed and counted in `sent_s`). It never counts as speech.
- **Rows the model never translates no longer show typing dots forever.** When an utterance closes after 1.5 s of quiet with a row whose source is final and no translation, the engine sends a new `untranslated` event (`dir`, `row`), and the app shows a quiet grey "—" (tooltip "No translation") in place of the dots. This happened when the other person's Japanese reached the microphone on the outbound direction. As a backstop, the app settles a row the same way 10 s after its source was last updated once a newer row exists in that direction. A late translation still fills the row.

[Unreleased]: https://github.com/selvaragulkumar/kana/compare/v0.2.1...HEAD
[0.2.1]: https://github.com/selvaragulkumar/kana/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/selvaragulkumar/kana/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/selvaragulkumar/kana/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/selvaragulkumar/kana/releases/tag/v0.1.0
