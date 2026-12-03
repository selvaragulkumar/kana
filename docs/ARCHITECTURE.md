# Architecture

kana is two independent translation pipelines that share one process and one push-to-talk flag. This page explains how audio flows, how the app and the engine talk, why the routing cannot loop, and how the code is tested without a microphone or an API key.

Design history lives in [superpowers/specs/](superpowers/specs/): the engine in `2026-11-12-meet-translate-design.md` and the app in `2026-11-12-menubar-app-design.md`. The JSON protocol reference is [ENGINE.md](ENGINE.md).

## Two directions, four devices

```mermaid
flowchart LR
    subgraph you["You"]
        MIC["Your microphone<br/>(recording device)"]
        EAR["Your earphones<br/>(playback device)"]
    end
    subgraph engine["kana engine"]
        OUT["OUT session<br/>en → ja"]
        IN["IN session<br/>ja → en"]
    end
    subgraph meet["Meeting app (Meet, Zoom, Teams)"]
        MM["Microphone setting"]
        MS["Speaker setting"]
    end
    BH2["BlackHole 2ch<br/>(virtual cable)"]
    BH16["BlackHole 16ch<br/>(virtual cable)"]
    GEM[("Gemini Live API")]

    MIC -- "16 kHz, only while Talk is on" --> OUT
    OUT -- "24 kHz Japanese" --> BH2 --> MM
    MS --> BH16 -- "16 kHz" --> IN
    IN -- "24 kHz English" --> EAR
    OUT <--> GEM
    IN <--> GEM
```

The defaults are shown: you hear English (`--in en`) and the meeting hears Japanese (`--out ja`). Any BCP-47 pair works.

| Device | What writes to it | What reads from it |
|---|---|---|
| Your microphone | your voice | the engine's OUT direction |
| BlackHole 2ch | the engine's OUT direction | the meeting app, as its microphone |
| BlackHole 16ch | the meeting app, as its speaker | the engine's IN direction |
| Your earphones | the engine's IN direction | your ears |

A BlackHole device is a loopback cable: audio played into its output side comes out of its input side. Two separate BlackHole devices give two separate cables.

## Process model

```mermaid
sequenceDiagram
    participant App as kana.app (Swift)
    participant Eng as python -m kana --json
    participant IN as Live session IN
    participant OUT as Live session OUT
    App->>Eng: spawn with --in --out --mic --spk
    Eng-->>App: ready event
    Eng->>IN: connect (WebSocket)
    Eng->>OUT: connect (WebSocket)
    App->>Eng: talk command, on = true
    Eng-->>App: talk event, on = true
    OUT-->>Eng: audio + transcripts
    Eng-->>App: transcript events
    Eng-->>App: audio event every second (cost basis)
    App->>Eng: quit command
    Eng-->>App: bye event
```

- **The app** (`app/`) is a SwiftUI `MenuBarExtra` with no Dock icon. It has no network code. Its only audio of its own is the Setup page's test tone, which it plays into each BlackHole device and listens for, to check the wiring. It starts the engine as a child process, reads JSON lines from its stdout, writes commands to its stdin, and keeps the last few KB of stderr to explain an unexpected exit. It lists devices by running the engine once with `--list-devices --json`.
- **Three app states.** Idle (no child), live (the engine above) and passing through. While the app is open but not live, and the pref "Pass audio through when idle" is on (the default) with both BlackHole drivers and microphone permission present, it runs the engine with `--passthrough`: no key, no network, two local copy loops, BlackHole 16ch → your earphones and your microphone → BlackHole 2ch, so the meeting behaves like a normal call. Only one child runs at a time. Start sends `quit` to the pass-through engine and launches the live engine from its exit, once the devices are released; when the live engine exits (Stop or a failure), pass-through starts again. A pass-through failure shows its error card and leaves the app idle; it never restarts by itself. See [ENGINE.md](ENGINE.md#pass-through).
- **The engine** (`kana/`) is an asyncio program. `__main__.py` resolves devices and starts one `Direction` per enabled direction. `audio.py` captures at 16 kHz mono int16 in 100 ms chunks and plays 24 kHz mono int16, resampling linearly when a device cannot open at that rate. `session.py` holds one Live session per direction. `vad.py` is the energy voice-activity gate. `transcripts.py` saves each call as Markdown and SRT. `events.py` is the JSON protocol. `ptt.py` is the terminal push-to-talk. `paths.py` holds the per-platform data folder (Windows groundwork, see [research/windows.md](research/windows.md)).
- **The JSON lines** are the only interface between the two. Without `--json` the same engine runs in a terminal with plain-text transcripts and space-bar push-to-talk. See [ENGINE.md](ENGINE.md) for every event and command.
- **The Live sessions** are independent. Each has its own model, target language, resumption handle and reconnect loop. A failure in one direction never stops the other. By default both use Live Translate. With `--register business` and Japanese as the meeting language, the outbound session uses `gemini-3.8-live` with a keigo instruction instead; the `ready` event names the model of each direction. See [REGISTER.md](REGISTER.md).
- **Cost** comes from the server, not from a clock. Each session's messages carry `usage_metadata` token deltas, which the engine sums per direction and reports in a `usage` event and in the per-second `audio` event.

Capture never blocks. Each direction's input queue holds at most 50 chunks (5 seconds); when it is full the oldest chunk is dropped. The sender drains the queue all the time and only forwards chunks while a session is connected and, for the outbound direction, while Talk is on. When Talk turns off, the engine sends one end-of-audio marker so the model can finish the half-spoken sentence, then sends nothing.

Between the queue and the session sits the voice-activity gate (`--vad auto`, the default, in both directions). A 100 ms chunk counts as speech when its level is above both `--vad-threshold` and three times the quietest chunk of the previous 5 seconds, so steady background noise is learnt. At speech onset the last 300 ms are released too, so word starts are not clipped. After speech ends, 2 seconds more are sent (the model needs them to finish the sentence), then one end-of-audio marker. Silence in between is not sent and not billed.

The same onsets drive the latency readout and saved transcripts. An utterance runs from a speech onset until the next onset or 1.5 seconds of quiet. When it closes, the engine emits a `latency` event (onset to first translated audio, and source transcript to translated transcript). Transcript rows are paired in `kana/pairing.py` from each transcription chunk as it streams (a translation chunk belongs with the source chunk just before it; rows are cut at English sentence ends), not by sentence order; the app shows them by row id and the same rows are appended to the saved Markdown and SRT files once final. The per-second `audio` event carries the median latency and the seconds the gate held back.

## Why the routing cannot loop

A feedback loop needs a path from one of the engine's outputs back to one of its inputs. List the outputs and follow them.

1. **OUT writes to BlackHole 2ch.** The only reader of BlackHole 2ch is the meeting app's microphone. The engine never opens BlackHole 2ch as an input. So the outbound translation reaches the remote participants and nothing else.
2. **The meeting app writes the remote audio to BlackHole 16ch.** The only reader is the engine's IN direction. The remote participants' audio never reaches your earphones untranslated and never reaches BlackHole 2ch.
3. **IN writes to your earphones.** Earphones are a physical device with no capture side, so no software path leads back from them.
4. **Your microphone feeds only OUT.** The meeting app never sees your real microphone, so your untranslated voice never reaches the meeting.

**Pass-through** (`--passthrough`, the app's idle state) has two outputs: your earphones (fed from BlackHole 16ch) and BlackHole 2ch (fed from your microphone). It never writes to BlackHole 16ch, so the meeting's speaker cable still has exactly one writer, the meeting app. It refuses to start when the earphones are a BlackHole device or a BlackHole sink is also one of its sources. Point 4 does not hold there by design: the meeting hears your real microphone, untranslated and not gated by talk, as it would without kana, and the app says so ("Meet hears your mic directly · mute in Meet").

Because each cable has exactly one writer and one reader, a loop would need a device to be both. The engine checks that at start-up: it exits with an error when both directions would capture the same device, or when the earphones and the meeting microphone are the same device.

Two things are outside the software and are the user's job:

- **Use earphones, not speakers.** If the inbound English plays through laptop speakers, your microphone can pick it up acoustically. While Talk is on, the outbound direction would then translate it and send it to the meeting.
- **Set the meeting app's speaker to BlackHole 16ch.** If it stays on your earphones, you hear the original audio as well as the translation. This is not a loop, but it is confusing.

Same-language speech also stays silent. Both directions set `echo_target_language=False`, so if you speak the meeting's language yourself, the outbound direction produces nothing, and the same holds for inbound speech already in your language.

## Room mode

`--mode room` (spec: `superpowers/specs/2026-11-19-room-mode.md`) is for meetings in person: no meeting app, no BlackHole, three real devices.

| Device | What writes to it | What reads from it |
|---|---|---|
| Room microphone (`--room-mic`) | the room, you included | the router, which feeds both directions |
| Your earphones (`--spk`) | the engine's IN direction | your ears |
| Room speaker (`--room-spk`) | the engine's OUT direction | the room |

- **One capture, a router.** Both directions would capture the same microphone, which meeting mode refuses as a loop. Room mode opens it once and `kana/room.py` time-shares it: every 100 ms chunk goes to the inbound session while listening (talk off), to the outbound session while speaking (talk on), and to neither while settling. The other direction gets a zero chunk of the same length.
- **Half-duplex.** The room speaker is right next to the microphone, and full-duplex would need echo cancellation against the Mac's own output. Instead, after talk is released the microphone goes nowhere until the room speaker has played its last translated sample plus `--room-tail` (500 ms), so the Mac never translates its own Japanese back into your ear. Translated audio that arrives later starts settling again. The room waits for the Mac to finish, like a phone translator.
- **Why zeros.** Feeding zeros rather than nothing keeps every downstream rule as it is: the voice gate closes an open utterance by its hangover, the keepalive clock runs, and nothing has to learn about missing audio.
- **Gates.** The outbound talk gate is unchanged; the inbound direction is muted outside listening. So your microphone reaches the outbound session only while talk is on, as in meeting mode, and the room reaches the inbound session only while nothing is playing from the room speaker.
- **Loop guard.** The earphones must differ from the room speaker (or the room would hear your English) and must not be a virtual cable; both are fatal at start-up, before `ready`. Pass-through does not apply (there is no meeting to pass).

The device watcher reopens the room microphone, earphones and room speaker like any other stream.

## The translation check and the meeting-devices warning

Both are side emitters: they read what the engine already has and only send events, so they can
never change audio, rows or pairing. The translation check (`kana/check.py`, `--check on` by
default) hangs off the pairer's sealed-row callback: when `Pairer.seal` hands a row to
`Direction.row_sealed`, the row is saved first, then a per-direction `RowChecker` reads its two
sides for numbers and negation polarity and, on a mismatch, the direction emits one `check`
event (and an events-log line, a terminal line, a note under the row in the `.md`). A sealed row
cannot grow any more, so each row is judged once on its final text; echo rows and rows without a
translation are skipped. The meeting-devices warning is the outbound mirror of the inbound echo
check: `Direction` decides per utterance whether the microphone hears the meeting's language and
passes each decision to a `MeetDevicesWatch` built by `amain` in meeting mode only, which sends
one `warn` event. Room mode builds no watch, because one microphone hearing everyone is the design
there.

## Session lifetime

A meeting lasts longer than a Live connection. Each `Direction.run()` loop handles that.

| Limit or signal | What the engine does |
|---|---|
| A single WebSocket connection lasts about 10 minutes. | The server sends `go_away` with the time left. The engine reconnects at once with the latest resumption handle. The app sees `session` `reconnecting` with detail `go_away`, then `connected`. |
| Audio-only sessions are capped at 15 minutes of context. | `context_window_compression` with a sliding window is set on every connection, so old context is dropped instead of the session ending. |
| Session state across connections | `session_resumption` is set on every connection. Each `session_resumption_update` with a new handle replaces the stored handle. The next connect passes it, so the model keeps the conversation. |
| Network error, server error, unexpected close | Reconnect after 1 s, 2 s, then 4 s for every further try. The counter resets once a message arrives. The app sees `session` `reconnecting` with detail `error: ...`. |
| Partial sentences at a disconnect | Pending transcript text is flushed before reconnecting, so nothing already heard is lost from the transcript. |

Audio that arrives while a direction is reconnecting is dropped, not queued. You may miss up to a second or two of speech during a reconnect.

The audio devices have a lifetime of their own. A meeting app that drops and rejoins, a Bluetooth headset switching profile when the meeting app takes its microphone, or a sample-rate change can stop a PortAudio stream mid-call. Before 2026-11-16 nothing noticed: the stream simply stopped delivering and the engine went deaf, or mute, for the rest of the meeting.

| Device event | What the engine does |
|---|---|
| A capture or playback stream stops: PortAudio ends it (its finished callback fires without the engine asking), the callback raises, the stream is no longer active, or its callback has not run for 2 s | `audio.watch_streams` (every 0.5 s) sends a non-fatal `error` naming the device ("BlackHole 16ch stopped; reopening"), closes all streams, re-reads the device list (PortAudio enumerates devices only when it starts, so a device that came back is found only after this) and reopens every stream by device name. The Live sessions are not touched; the outbound and inbound connections stay up and send their silence keepalives. |
| The device is still missing | Retries after 0.5, 1, 2, 4 s, then every 5 s. Audio captured meanwhile does not exist; translated audio for the earphones is dropped, not queued. |
| It comes back | Another non-fatal `error`, "… reopened after N s; translation continues". |
| Still gone about 60 s after it stopped | The run ends with a fatal `error` ("… stopped and could not be reopened for 60 s …"), exit code 2. |
| Input overflow, output underflow | Counted (`xruns` in the events log), never a reason to reopen. |

Every step is a `device` line in the call's events log. A device missing at start-up is still an immediate fatal error: that is a setup problem, not a dropout.

## Test seams

Nothing in the default test run needs a microphone, a BlackHole device, a network or an API key.

| Seam | Where | What it replaces |
|---|---|---|
| `connect=` injection | `Direction(..., connect=...)` in `kana/session.py` | The real `client.aio.live.connect`. Unit tests pass a fake session that yields scripted server messages, `go_away` and errors. |
| WAV injection | `--in-file`, `--out-file` | The meeting capture and your microphone. The WAV is fed in real time in 100 ms chunks, then silence. |
| Audio dumps | `--dump-in`, `--dump-out` | Nothing; they also write the translated audio to a WAV so you can listen to it. |
| One direction | `--only in`, `--only out` | Runs a single pipeline. |
| Command stream | `amain(..., emit=..., commands=...)` in `kana/__main__.py` | stdout and stdin of the JSON protocol. |
| Fake engine | `app/fake_engine.py` | The whole Python engine, for testing the app. It speaks the JSON protocol with canned transcripts, a reconnect, a non-fatal error and cost ticks, and `FAKE_ENGINE_FATAL=1` adds a fatal error. With `--passthrough` it sends the pass-through `ready` and waits for `quit`. |
| Pass-through streams | `audio.Passthrough(..., sd=...)`, `run_passthrough(..., make=...)` | sounddevice and the copy loops, so routing, resampling, drift drops and the protocol are tested without devices. |
| Talk key logic | `TalkKeyLogic` in `app/Sources/Kana/TalkKeyLogic.swift`, `app/check_talk_key.sh` | NSEvent: tap, hold and second-tap decisions are plain function calls with timestamps. |
| UI strings | `L10n` in `app/Sources/Kana/L10n.swift`, `app/check_l10n.sh`, `kana --render-setup <dir> --lang ja` | The macOS language: `L10n.resolve(_:preferred:)` takes the preferred languages as an argument, the tables are checked for every key in the sources, and `--lang` (or `KANA_LANG`) renders either UI offscreen. |
| Fake clock | `Direction(..., clock=...)` | `time.monotonic`, so utterance, latency and reconnect tests run without waiting. |
| Register evaluation | `tests/register_eval.py` | Nothing; it runs 12 English utterances through the outbound direction against the real API and writes the Japanese for grading. Costs a few cents. |
| Live test | `tests/test_live.py`, `pytest -m live` | Nothing; it sends a `say`-generated Japanese WAV to the real API and checks the English transcript. Skipped without `GEMINI_API_KEY`. |
