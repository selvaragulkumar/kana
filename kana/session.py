"""One translation direction = one Gemini Live session, kept alive across
go_away, errors and closes with the latest session-resumption handle."""
from __future__ import annotations

import asyncio
import contextlib
import re
import statistics
import time
from dataclasses import dataclass, field

from google.genai import types

from .pairing import Pairer
from .vad import VAD, audible

DEFAULT_MODEL = "gemini-3.5-live-translate-preview"
FALLBACK_MODEL = "gemini-3.8-live"
# Business register for Japanese output (fallback model only; see docs/REGISTER.md).
KEIGO_INSTRUCTION = ("あなたは同時通訳者です。聞こえた発話を日本語のビジネス敬語に翻訳してください。"
                     "必ずです・ます調を使い、謙譲語・尊敬語を適切に使い分けてください。"
                     "タメ口や砕けた表現は禁止です。翻訳のみを出力し、説明・挨拶・返答は一切しないでください。"
                     "発話がすでに日本語の場合は何も出力しないでください。")
LANG_NAMES = {"ja": "Japanese", "en": "English", "zh": "Chinese", "ko": "Korean",
              "es": "Spanish", "fr": "French", "de": "German", "hi": "Hindi", "ta": "Tamil"}
SENTENCE_END = tuple(".?!。？！")


def lang_name(code: str) -> str:
    return LANG_NAMES.get(code.split("-")[0].lower(), code)


def build_config(model: str, target: str, handle: str | None,
                 instruction: str | None = None, extra: dict | None = None) -> types.LiveConnectConfig:
    """`instruction` replaces the generic translator prompt on non-translate
    models. On a translate model it is added next to translation_config (an
    experiment: Live Translate documents no system instruction). `extra` adds
    LiveConnectConfig fields (e.g. realtime_input_config) for experiments."""
    kw = dict(
        response_modalities=["AUDIO"],
        input_audio_transcription=types.AudioTranscriptionConfig(),
        output_audio_transcription=types.AudioTranscriptionConfig(),
        context_window_compression=types.ContextWindowCompressionConfig(sliding_window=types.SlidingWindow()),
        session_resumption=types.SessionResumptionConfig(handle=handle),
    )
    if "translate" in model:
        kw["translation_config"] = types.TranslationConfig(target_language_code=target, echo_target_language=False)
        if instruction:
            kw["system_instruction"] = instruction
    elif instruction:
        kw["system_instruction"] = instruction
    else:
        name = lang_name(target)
        kw["system_instruction"] = (f"You are a translator. Translate everything you hear into {name}. "
                                    f"Output only the translation, nothing else. "
                                    f"If the speech is already in {name}, stay silent.")
    kw.update(extra or {})
    return types.LiveConnectConfig(**kw)


# USD per 1M audio tokens (input, output), by model. The one place prices live.
AUDIO_RATES_PER_M = {
    "gemini-3.5-live-translate-preview": (3.50, 21.00),
    "gemini-3.8-live": (3.00, 12.00),
}
# USD per minute of audio sent, by model, for models billed by audio duration
# (OpenAI realtime translation reports no token counts; docs/ENGINE.md "Cost").
AUDIO_RATES_PER_MIN = {
    "gpt-realtime-translate": 0.034,
}


def audio_rates(model: str) -> tuple[tuple[float, float], bool]:
    """((in, out) USD per 1M audio tokens, known). Unknown models are priced
    as Live Translate."""
    if model in AUDIO_RATES_PER_M:
        return AUDIO_RATES_PER_M[model], True
    return AUDIO_RATES_PER_M[DEFAULT_MODEL], False


def modality_counts(details) -> dict:
    out = {}
    for d in details or []:
        m = str(getattr(d, "modality", "")).split(".")[-1].upper()
        out[m] = out.get(m, 0) + (getattr(d, "token_count", 0) or 0)
    return out


# While the voice gate is closed nothing is sent, and on 2026-11-13 Gemini closed an inbound
# session after about 4 min of that with APIError 1008 "Session closed due to client
# inactivity". The Live API docs (session management and capabilities pages, checked
# 2026-11-13) document no inactivity window and no keepalive, only the 15 min session /
# ~10 min connection limits, so the window is unknown. Every KEEPALIVE_S of nothing sent,
# the pump sends one 100 ms chunk of PCM16 silence: 0.1 s per 20 s, about 0.5 % of the
# audio a closed gate would have sent, billed like any input audio.
KEEPALIVE_S = 20.0
KEEPALIVE_CHUNK = bytes(3200)  # 100 ms of 16 kHz mono int16 zeros

# LiveServerMessage fields logged by name only (kana/eventlog.py); the rest are logged with fields.
OTHER_MESSAGE_KINDS = ("setup_complete", "voice_activity", "voice_activity_detection_signal", "tool_call")

# --- the listener's own language coming back (inbound echo) -----------------------
# Speech in the room can reach the remote microphone and come back on the meeting
# audio; Live Translate then re-voices it in the same language. An inbound utterance
# whose first transcription is clearly already the listener's language is still
# transcribed and paired, but its audio is not played (unless --voice-own-language on).
ECHO_MIN_WORDS = 3
ECHO_CLEAR_LETTERS = 6  # this many letters of another script, outweighing the Latin words: the meeting's language
_LATIN_WORD = re.compile(r"[A-Za-zÀ-ɏ][A-Za-zÀ-ɏ'’-]*")
LATIN_LANGS = {"en", "es", "fr", "de", "it", "pt", "nl", "sv", "da", "no", "nb", "fi", "pl", "cs", "ro", "hu",
               "tr", "id", "ms", "vi", "tl", "ca"}


def _non_latin_letters(text: str) -> int:
    return sum(1 for ch in text if ch.isalpha() and ord(ch) > 0x24F)


def own_language_checker(listener: str, meeting: str):
    """A function text -> True (clearly the listener's language) / False (clearly not) /
    None (not enough yet), or None when the check cannot tell the two languages apart by
    script: only a Latin-script listener language against a meeting language written in
    another script (ja, zh, ko, hi, ...) is checked."""
    lst, mtg = listener.split("-")[0].lower(), meeting.split("-")[0].lower()
    if lst not in LATIN_LANGS or mtg in LATIN_LANGS:
        return None

    def check(text: str) -> bool | None:
        # Measured (docs/ENGINE.md): the Japanese ASR often writes the first English word in
        # kana ("Okay" as オッケー, "Sorry" as さり), so a few such letters do not count against it.
        words, other = len(_LATIN_WORD.findall(text)), _non_latin_letters(text)
        if other >= ECHO_CLEAR_LETTERS and other > 2 * words:
            return False
        if words >= ECHO_MIN_WORDS and 2 * words >= other:
            return True
        return None
    return check


def meeting_language_checker(listener: str, meeting: str):
    """The mirror of own_language_checker for the outbound direction (the microphone path):
    text -> True (clearly the *meeting's* language) / False / None (not enough yet), with the
    same thresholds, or None when script cannot tell the two languages apart."""
    own = own_language_checker(listener, meeting)
    if own is None:
        return None

    def check(text: str) -> bool | None:
        v = own(text)
        return None if v is None else not v
    return check


# --- the meeting app's devices not on the virtual cables ---------------------------
# On 2026-11-16 the meeting app's devices were not the BlackHole pair for the first 3.5 min:
# the other side's Japanese reached the microphone path and was shown untranslated. The
# meeting's language on the microphone early in a meeting-mode session means exactly that.
MEET_DEVICES_FIRST = 6  # only the first six outbound utterances are looked at (no wall clock)
MEET_DEVICES_HITS = 2   # ... two of them in the meeting's language: warn
WARN_LANG_NAMES = {"en": "English", "ja": "Japanese", "zh": "Chinese", "ko": "Korean", "hi": "Hindi",
                   "es": "Spanish", "fr": "French", "de": "German", "pt": "Portuguese"}


class MeetDevicesWatch:
    """Counts outbound utterances decided as the meeting's language among the first
    MEET_DEVICES_FIRST and warns once at the MEET_DEVICES_HITS-th. Changes nothing."""

    def __init__(self, lang: str, meet_mic: str, meet_spk: str, warn, inbound_silent=lambda: True):
        self.lang, self.meet_mic, self.meet_spk = lang, meet_mic, meet_spk
        self.warn = warn                      # (fields) once
        self.inbound_silent = inbound_silent  # () -> the inbound voice gate has never opened
        self.hits = 0
        self.fired = False

    def decided(self, seq: int, meeting: bool) -> None:
        if self.fired or seq > MEET_DEVICES_FIRST or not meeting:
            return
        self.hits += 1
        if self.hits >= MEET_DEVICES_HITS:
            self.fired = True
            self.warn(self.fields())

    def fields(self) -> dict:
        code = self.lang.split("-")[0].lower()
        name = WARN_LANG_NAMES.get(code, self.lang)
        text = (f"The meeting's {name} is reaching your microphone, not kana's capture. In the meeting app set "
                f"Microphone to \"{self.meet_mic}\" and Speakers to \"{self.meet_spk}\".")
        return {"kind": "meet_devices", "dir": "out", "lang": self.lang, "meet_mic": self.meet_mic,
                "meet_spk": self.meet_spk, "inbound_silent": bool(self.inbound_silent()), "text": text}


UTTERANCE_QUIET_S = 1.5  # close an utterance this long after its last event, once speech has ended


@dataclass
class Utterance:
    """One spoken turn: from VAD onset (or the first transcript when there was
    none) until the next onset or UTTERANCE_QUIET_S of quiet. Times are on the
    Direction clock (monotonic)."""
    onset: float | None
    first: float
    last: float
    audio_at: float | None = None
    src_final_at: float | None = None
    dst_final_at: float | None = None
    src: list[str] = field(default_factory=list)
    dst: list[str] = field(default_factory=list)
    seq: int = 0  # numbers utterances within a direction; pairing never folds text across them
    echo: bool | None = None  # already the listener's language (None: not decided yet)
    meeting: bool | None = None  # outbound: the meeting's language on the microphone (None: not decided)
    heard_mic: str = ""          # its input transcription so far, for that decision
    heard: str = ""           # its input transcription so far, for the echo decision

    def touch(self, now: float) -> None:
        self.last = max(self.last, now)

    def latency(self) -> dict:
        o2a = None if self.onset is None or self.audio_at is None else round((self.audio_at - self.onset) * 1000)
        s2d = None
        if self.src_final_at is not None and self.dst_final_at is not None and self.dst_final_at >= self.src_final_at:
            s2d = round((self.dst_final_at - self.src_final_at) * 1000)
        return {"onset_to_audio_ms": o2a, "src_final_to_dst_final_ms": s2d}

    @property
    def has_content(self) -> bool:
        return bool(self.src or self.dst or self.audio_at is not None)


class Direction:
    """Pumps 16 kHz chunks from in_q into the session and puts 24 kHz audio
    bytes from the model on out_q. `connect(model=, config=)` must return an
    async context manager yielding a session (client.aio.live.connect)."""

    def __init__(self, label, src, dst, model, in_q, out_q=None, *, connect,
                 is_muted=lambda: False, out=print, dump=None, backoff=(1, 2, 4), emit=None,
                 vad: VAD | None = None, on_utterance=None, clock=time.monotonic, instruction=None,
                 on_row=None, live_options: dict | None = None, keepalive_s: float = KEEPALIVE_S,
                 log=None, own_language=None, voice_own_language: bool = False,
                 meeting_language=None, on_mic_language=None, check=None, on_check=None):
        self.label, self.src, self.dst, self.model = label, src, dst, model
        self.in_q, self.out_q, self.connect = in_q, out_q, connect
        self.is_muted, self.out, self.dump, self.backoff = is_muted, out, dump, backoff
        self.instruction = instruction
        self.live_options = live_options  # extra LiveConnectConfig fields
        self.emit = emit  # JSON mode: structured events replace the plain lines
        # Raw events log (kana/eventlog.py), a callable (ev, **fields) bound to this direction.
        self.elog = log if log is not None else (lambda ev, **fields: None)
        # Inbound echo: own_language(text) -> True/False/None (own_language_checker), None = off.
        self.own_language = own_language
        self.voice_own_language = voice_own_language
        self.echo_rows: dict[int, bool] = {}  # row -> echo flag sent with its transcript events
        self.echo_dropped_bytes = 0           # model audio not played because it was an echo
        # Outbound: meeting_language(text) -> True/False/None (meeting_language_checker), None = off;
        # on_mic_language(seq, meeting) gets each decision (MeetDevicesWatch.decided).
        self.meeting_language = meeting_language
        self.on_mic_language = on_mic_language
        # The translation check (kana/check.py): check(row_id, src, dst, echo=) -> Finding | None,
        # run on each sealed row; on_check(dir, Row, Finding) for the saved transcript.
        self.check = check
        self.on_check = on_check
        self.onsets = 0  # voice-activity onsets so far: 0 = the voice gate never opened
        self.vad = vad if vad is not None else VAD(gate=False)
        self.on_utterance = on_utterance  # (dir, Utterance) when an utterance closes
        self.clock = clock
        self.keepalive_s = keepalive_s
        self.keepalives = 0  # silence chunks sent to keep an idle session open (also in bytes_sent)
        self._last_send: float | None = None  # clock() of the last audio sent on this session
        self._idle_session = None
        self.utt: Utterance | None = None
        self._utt_seq = 0
        # Source/translation rows (kana/pairing.py, v2: fed every transcription chunk as it
        # arrives); on_row(dir, Row) receives each row once it can no longer change (saved
        # transcripts). A pairer without `chunks` (kana/pairing_v1.py) is fed whole sentences.
        self.on_row = on_row
        self.pairer = Pairer(on_row=self.row_sealed)
        self.latencies: list[int] = []
        # Server-reported tokens. Every usage_metadata message is a delta: Live
        # Translate reports each 1-2 s of streaming, the general model each turn
        # (verified 2026-11-12, docs/ENGINE.md "Cost").
        self.tokens = {"in_audio": 0, "out_audio": 0, "in_text": 0, "out_text": 0}
        self.rates, self._rate_known = audio_rates(model)
        self._rate_warned = False
        self.prefix = f"[{label} {src}->{dst}]"
        self.handle: str | None = None
        self.session = None
        self.connects = 0
        self.chunks_sent = 0
        self.bytes_sent = 0
        self.audio_bytes = 0
        self.in_text: list[str] = []
        self.out_text: list[str] = []
        self._buf = {"in": "", "out": ""}
        self._fails = 0

    def log(self, msg: str) -> None:
        if self.emit is None:
            self.out(f"{self.prefix} ({msg})")

    def _session(self, state: str, detail: str = "") -> None:
        if self.emit is not None:
            self.emit("session", dir=self.label.lower(), state=state, detail=detail)

    async def run(self) -> None:
        pump = asyncio.create_task(self._pump())
        try:
            while True:
                reason = "closed"
                try:
                    config = self._config()
                    async with self.connect(model=self.model, config=config) as s:
                        self.connects += 1
                        if self.connects > 1:
                            self.log("reconnected" + (" (resumed)" if self.handle else ""))
                        self.session = s
                        self.elog("connected", n=self.connects, resumed=bool(self.handle))
                        self._session("connected")
                        reason = await self._receive(s)
                except asyncio.CancelledError:
                    reason = "stopped"
                    raise
                except Exception as e:  # network, server, auth: retry with backoff
                    reason = f"error: {e!r}"[:200]
                finally:
                    self.session = None
                    self.elog("closed", reason=reason)
                    self._flush()
                if reason == "go_away":
                    self.elog("reconnecting", reason="go_away", delay=0)
                    self._session("reconnecting", "go_away")
                    continue  # reconnect at once with the latest handle
                delay = self.backoff[min(self._fails, len(self.backoff) - 1)]
                self._fails += 1
                self.elog("reconnecting", reason=reason, delay=delay)
                self.log(f"{reason}; reconnecting in {delay}s")
                self._session("reconnecting", reason if reason.startswith("error") else "")
                await asyncio.sleep(delay)
        finally:
            self.elog("stopped")
            self._session("closed")
            pump.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await pump
            self._flush()
            self.close_utterance()
            self._seal(force=True)

    def _config(self):
        """What connect(config=) gets for the next connection. A subclass for another
        provider returns its own (kana/openai_session.py)."""
        return build_config(self.model, self.dst, self.handle, self.instruction, self.live_options)

    def _on_sent(self) -> None:
        """Called after audio was sent; a subclass that prices sent audio reports here."""

    async def _pump(self) -> None:
        """Always drains in_q so capture never blocks; only sends while a
        session is up and the direction is not muted."""
        was_muted = False
        while True:
            chunk = await self.in_q.get()
            muted, s = self.is_muted(), self.session
            self.maybe_close_utterance()
            if muted:
                self.vad.reset()  # muted chunks are neither gated nor speech
                if s is not None and not was_muted:  # let the model finish the half-said sentence
                    with contextlib.suppress(Exception):
                        await s.send_realtime_input(audio_stream_end=True)
                        self.elog("stream_end", why="mute")
                was_muted = muted
                if s is not None:  # idle clock runs while muted too: the server closes idle sessions
                    now = self.clock()  # and the keepalive is zeros, never the microphone
                    if self._last_send is None or s is not self._idle_session:
                        self._idle_session, self._last_send = s, now
                    if now - self._last_send >= self.keepalive_s:
                        with contextlib.suppress(Exception):
                            await self._keepalive(s, now)
                continue
            was_muted = muted
            dec = self.vad.push(chunk)
            if s is None:
                self._last_send = None
                continue  # drained, never queued for later: no chunk is sent twice
            now = self.clock()
            if self._last_send is None or s is not self._idle_session:
                self._idle_session, self._last_send = s, now  # a new session starts its idle clock
            if dec.onset:
                self._onset()
            try:
                for c in dec.send:
                    await s.send_realtime_input(audio=types.Blob(data=c, mime_type="audio/pcm;rate=16000"))
                    self.chunks_sent += 1
                    self.bytes_sent += len(c)
                if dec.send:
                    self._last_send = now
                    self._on_sent()
                if dec.end:
                    await s.send_realtime_input(audio_stream_end=True)
                    self.elog("stream_end", why="vad")
                if not dec.send and now - self._last_send >= self.keepalive_s:
                    await self._keepalive(s, now)
            except Exception:
                pass  # the receiver sees the broken connection and reconnects

    async def _keepalive(self, s, now: float) -> None:
        """One 100 ms chunk of silence so the server does not close an idle session
        (KEEPALIVE_S). Billed, so counted in bytes_sent; never speech: no onset, no utterance."""
        self._last_send = now
        await s.send_realtime_input(audio=types.Blob(data=KEEPALIVE_CHUNK, mime_type="audio/pcm;rate=16000"))
        self.keepalives += 1
        self.chunks_sent += 1
        self.bytes_sent += len(KEEPALIVE_CHUNK)
        self.elog("keepalive")
        self._on_sent()

    # --- utterances: latency and saved transcripts ---------------------------

    def _onset(self) -> None:
        now = self.clock()
        self.onsets += 1
        self.close_utterance()
        self._utt_seq += 1
        self.utt = Utterance(onset=now, first=now, last=now, seq=self._utt_seq)
        self.elog("utterance_open", seq=self._utt_seq, onset=True)

    def _current(self) -> Utterance:
        if self.utt is None:  # a transcript or audio with no onset seen (e.g. right after a reconnect)
            now = self.clock()
            self._utt_seq += 1
            self.utt = Utterance(onset=None, first=now, last=now, seq=self._utt_seq)
            self.elog("utterance_open", seq=self._utt_seq, onset=False)
        return self.utt

    def maybe_close_utterance(self) -> None:
        u = self.utt
        if u is not None and not self.vad.speaking and self.clock() - u.last >= UTTERANCE_QUIET_S:
            self._flush()  # text without a sentence end still belongs to this utterance
            self.close_utterance(quiet=True)
        self._seal()

    def _seal(self, force: bool = False) -> None:
        for op in self.pairer.seal(self.clock(), force=force):
            self._emit_transcript(op)

    def _emit_transcript(self, op: dict) -> None:
        if op.get("row") in self.echo_rows:
            op = {**op, "echo": self.echo_rows[op["row"]]}
        self.elog("transcript", **op)
        if self.emit is not None:
            self.emit("transcript", dir=self.label.lower(), **op, final=True)

    def _decide_echo(self, u: Utterance, text: str) -> None:
        """Decides from the utterance's first input chunks whether it is already the
        listener's language. A later chunk in the meeting's script reverts it."""
        if self.own_language is None or u.echo is False:
            return
        u.heard += text
        verdict = self.own_language(u.heard if u.echo is None else text)  # after a yes: each new chunk alone
        if verdict is None or verdict == u.echo:
            return
        if u.echo is True and verdict is False:
            u.echo = False
            self.elog("echo", seq=u.seq, echo=False, play=True, why="meeting language followed")
            return
        if u.echo is None:
            u.echo = verdict
            self.elog("echo", seq=u.seq, echo=verdict, play=not verdict or self.voice_own_language,
                      words=len(_LATIN_WORD.findall(u.heard)))

    def _decide_meeting(self, u: Utterance, text: str) -> None:
        """Outbound: decides once per utterance, from its first input chunks, whether the
        microphone path is hearing the meeting's language (the meeting app's devices are not
        the virtual cables). Only the first MEET_DEVICES_FIRST utterances; nothing is muted."""
        if self.meeting_language is None or u.meeting is not None or u.seq > MEET_DEVICES_FIRST:
            return
        u.heard_mic += text
        verdict = self.meeting_language(u.heard_mic)
        if verdict is None:
            return
        u.meeting = verdict
        self.elog("mic_language", seq=u.seq, meeting=verdict)
        if self.on_mic_language is not None:
            self.on_mic_language(u.seq, verdict)

    def row_sealed(self, r) -> None:
        """A row can no longer change: it is saved, then checked (kana/check.py)."""
        if self.on_row is not None:
            self.on_row(self.label.lower(), r)
        if self.check is None:
            return
        f = self.check(r.id, r.src_text, r.dst_text, echo=self.echo_rows.get(r.id, False))
        if f is None:
            return
        d = self.label.lower()
        self.elog("check", row=r.id, **f.fields())
        if self.emit is not None:
            self.emit("check", dir=d, row=r.id, **f.fields())
        else:
            dst = f" → {f.dst}" if f.dst else ""
            self.out(f"[check] {d}#{r.id} {f.kind}: {f.src}{dst} (expect {f.expect})")
        if self.on_check is not None:
            self.on_check(d, r, f)

    def _mark_rows(self, u: Utterance, ops: list[dict]) -> None:
        if u.echo:
            for op in ops:
                self.echo_rows[op["row"]] = True
        elif u.echo is False:
            for op in ops:  # a row that started as an echo and turned out to be the meeting's language
                if op["row"] in self.echo_rows:
                    self.echo_rows[op["row"]] = False

    def close_utterance(self, quiet: bool = False) -> None:
        """`quiet`: closed after UTTERANCE_QUIET_S with no transcript or audible model audio,
        so the model has finished answering it (a close by a new onset may not have)."""
        u, self.utt = self.utt, None
        if u is not None:
            self.elog("utterance_close", seq=u.seq, quiet=quiet)
        if u is None or not u.has_content:
            return
        if quiet and self.emit is not None:
            # Rows of this utterance whose source is final and that got no translation:
            # the model said nothing for them (e.g. speech already in the target language).
            # The app stops showing them as pending. A late translation still fills the row.
            for r in self.pairer.rows:
                if r.utt == u.seq and r.waiting:
                    self.elog("untranslated", row=r.id)
                    self.emit("untranslated", dir=self.label.lower(), row=r.id)
        lat = u.latency()
        if lat["onset_to_audio_ms"] is not None:
            self.latencies.append(lat["onset_to_audio_ms"])
        if self.emit is not None:
            self.emit("latency", dir=self.label.lower(), **lat)
        if self.on_utterance is not None:
            self.on_utterance(self.label.lower(), u)

    def latency_ms(self) -> int | None:
        return round(statistics.median(self.latencies)) if self.latencies else None

    async def _receive(self, s) -> str:
        while True:  # receive() ends after each model turn
            got = False
            async for r in s.receive():
                got = True
                self._fails = 0
                upd = getattr(r, "session_resumption_update", None)
                if upd:
                    self.elog("session_resumption_update", resumable=bool(upd.resumable),
                              handle=bool(upd.new_handle))  # never the handle itself
                if upd and upd.resumable and upd.new_handle:
                    self.handle = upd.new_handle
                for name in OTHER_MESSAGE_KINDS:
                    if getattr(r, name, None):
                        self.elog(name)
                ga = getattr(r, "go_away", None)
                if ga:
                    self.elog("go_away", time_left=str(ga.time_left))
                    self.log(f"go_away, time left {ga.time_left}; reconnecting")
                    return "go_away"
                um = getattr(r, "usage_metadata", None)
                if um:
                    self.elog("usage", prompt=um.prompt_token_count, response=um.response_token_count,
                              total=getattr(um, "total_token_count", None))
                    self._usage(um)
                sc = getattr(r, "server_content", None)
                if sc:
                    self._server_content(sc)
            if not got:
                return "session closed"

    def _usage(self, um) -> None:
        p, q = modality_counts(um.prompt_tokens_details), modality_counts(um.response_tokens_details)
        if not p and um.prompt_token_count:  # no breakdown: count it as audio (the billed worst case)
            p = {"AUDIO": um.prompt_token_count}
        if not q and um.response_token_count:
            q = {"AUDIO": um.response_token_count}
        add = {"in_audio": p.get("AUDIO", 0), "out_audio": q.get("AUDIO", 0),
               "in_text": p.get("TEXT", 0), "out_text": q.get("TEXT", 0)}
        if not any(add.values()):
            return
        for k, v in add.items():
            self.tokens[k] += v
        if self.emit is not None:
            if not self._rate_known and not self._rate_warned:
                self._rate_warned = True
                self.emit("error", fatal=False,
                          text=f"no audio token rate for model {self.model}; assuming {DEFAULT_MODEL} rates "
                               f"(${self.rates[0]:.2f} in / ${self.rates[1]:.2f} out per 1M)")
            self.emit("usage", dir=self.label.lower(), model=self.model, in_audio_tokens=self.tokens["in_audio"],
                      out_audio_tokens=self.tokens["out_audio"], usd=self.usd(),
                      in_text_tokens=self.tokens["in_text"])

    def usd(self) -> float:
        rate_in, rate_out = self.rates
        return round((self.tokens["in_audio"] * rate_in + self.tokens["out_audio"] * rate_out) / 1e6, 6)

    def _server_content(self, sc) -> None:
        for name in ("input_transcription", "output_transcription"):
            tr = getattr(sc, name, None)
            if tr and (tr.text or getattr(tr, "finished", None)):
                self.elog(name, text=tr.text or "", fin=getattr(tr, "finished", None))
        it = getattr(sc, "interim_input_transcription", None)
        if it and getattr(it, "text", None):
            self.elog("interim_input_transcription", text=it.text)
        if sc.input_transcription and sc.input_transcription.text:
            self._add("in", sc.input_transcription.text)
        if sc.output_transcription and sc.output_transcription.text:
            self._add("out", sc.output_transcription.text)
        if sc.model_turn:
            for p in sc.model_turn.parts or []:
                if p.inline_data and p.inline_data.data:
                    data = p.inline_data.data
                    self.audio_bytes += len(data)  # all of it: the billing basis
                    loud = audible(data)
                    self.elog("audio", bytes=len(data), audible=loud)
                    if loud:  # the model streams silence between turns
                        u, now = self._current(), self.clock()
                        if u.audio_at is None:
                            u.audio_at = now
                        u.touch(now)
                    if self.utt is not None and self.utt.echo and not self.voice_own_language:
                        self.echo_dropped_bytes += len(data)  # the listener's own language: not re-voiced
                    elif self.out_q is not None:
                        self.out_q.put_nowait(data)
                    if self.dump is not None:
                        self.dump.writeframes(data)
        for name in ("generation_complete", "interrupted", "waiting_for_input"):
            if getattr(sc, name, None):
                self.elog(name)
        if getattr(sc, "turn_complete", False):
            reason = getattr(sc, "turn_complete_reason", None)
            self.elog("turn_complete", reason=None if reason is None else str(reason).split(".")[-1])
            self._flush()

    def _add(self, kind: str, text: str) -> None:
        (self.in_text if kind == "in" else self.out_text).append(text)
        self._buf[kind] += text
        if kind == "in":
            self._decide_echo(self._current(), text)
            self._decide_meeting(self._current(), text)
        if getattr(self.pairer, "chunks", False):
            u, now = self._current(), self.clock()
            u.touch(now)
            pair = self.pairer.src if kind == "in" else self.pairer.dst
            ops = pair(text, now, u.seq)
            self._mark_rows(u, ops)
            for op in ops:
                self._emit_transcript(op)
        if self._buf[kind].rstrip().endswith(SENTENCE_END):
            self._flush(kind)

    def _flush(self, *kinds: str) -> None:
        for kind in kinds or ("in", "out"):
            text = self._buf[kind].strip()
            self._buf[kind] = ""
            if not text:
                continue
            u, now = self._current(), self.clock()
            u.touch(now)
            if kind == "in":
                u.src.append(text)
                u.src_final_at = now
            else:
                u.dst.append(text)
                u.dst_final_at = now
            if not getattr(self.pairer, "chunks", False):  # a sentence-level pairer (v1)
                pair = self.pairer.src if kind == "in" else self.pairer.dst
                ops = pair(text, now, u.seq)
                self._mark_rows(u, ops)
                for op in ops:
                    self._emit_transcript(op)
            if self.emit is None:
                self.out(f"{self.prefix} {'=> ' if kind == 'out' else ''}{text}")

    def transcript(self, kind: str) -> str:
        return "".join(self.in_text if kind == "in" else self.out_text)
