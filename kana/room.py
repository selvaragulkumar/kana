"""Room mode (--mode room): one microphone, time-shared by the two directions.

In a room there is no meeting app and no virtual cable: the room microphone is the
source of both directions, the earphones play the inbound translation and the room
speaker plays the outbound one. It is half-duplex, like a phone translator, and the
talk state decides where each microphone chunk goes:

| state     | inbound gets | outbound gets |
|-----------|--------------|---------------|
| listening | the chunk    | zeros         |
| speaking  | zeros        | the chunk     |
| settling  | zeros        | zeros         |

Settling follows speaking until the room speaker has played the last Japanese sample
plus a tail, so the Mac never translates its own Japanese back into your ear. Zeros,
not nothing: both voice gates keep running, an open utterance closes by its normal
hangover and the keepalive logic is unchanged. No dependency on sounddevice."""
from __future__ import annotations

import asyncio
import time
from typing import Callable, Protocol

from .audio import CHUNK_MS, put_latest

LISTENING, SPEAKING, SETTLING = "listening", "speaking", "settling"
DEFAULT_TAIL_MS = 500


class RoomPlayback(Protocol):
    """What the router needs from the room speaker's audio.Playback."""

    def queued_ms(self) -> int: ...

    def played(self) -> int: ...


class RoomRouter:
    """Feeds `feeds` ({"IN"|"OUT": asyncio.Queue}) from one capture, per the table above.

    `talk_on()` is the talk state (always False without an outbound direction).
    `playback` is the room speaker, or None. The room counts as busy while talk is on,
    while the speaker holds queued audio, and on any chunk where it played something
    since the last one (short model chunks can drain between two polls); settling lasts
    until it has been idle for `tail_ms`. That also covers Japanese that arrives after
    settling ended: the model often answers a second after talk was released.
    `on_state(state, queued_ms)` is called on every change."""

    def __init__(self, talk_on: Callable[[], bool], playback: RoomPlayback | None = None,
                 tail_ms: int = DEFAULT_TAIL_MS, *, clock: Callable[[], float] = time.monotonic,
                 on_state: Callable[[str, int], None] | None = None):
        self.talk_on = talk_on
        self.tail_s = tail_ms / 1000
        self.clock, self.on_state = clock, on_state
        self.feeds: dict[str, asyncio.Queue] = {}
        self.set_playback(playback)
        self._busy_at: float | None = None
        self.state = SPEAKING if talk_on() else LISTENING
        if self.state == SPEAKING:
            self._busy_at = clock()

    def set_playback(self, playback: RoomPlayback | None) -> None:
        """The room speaker, once it exists (the engine opens it after the router)."""
        self.playback = playback
        self._played = playback.played() if playback is not None else 0

    def update(self) -> str:
        """Re-reads talk and the room speaker; returns the (possibly new) state."""
        now = self.clock()
        queued, played = 0, self._played
        if self.playback is not None:
            queued, played = self.playback.queued_ms(), self.playback.played()
        if self.talk_on():
            state, self._busy_at = SPEAKING, now
        elif queued > 0 or played != self._played:
            state, self._busy_at = SETTLING, now
        elif self._busy_at is not None and now - self._busy_at < self.tail_s:
            state = SETTLING
        else:
            state = LISTENING
        self._played = played
        if state != self.state:
            self.state = state
            if self.on_state is not None:
                self.on_state(state, queued)
        return state

    def route(self, chunk: bytes) -> None:
        """One capture chunk: the real chunk to at most one direction, zeros to the rest."""
        state = self.update()
        zeros = bytes(len(chunk))
        for label, q in self.feeds.items():
            real = (label == "IN" and state == LISTENING) or (label == "OUT" and state == SPEAKING)
            put_latest(q, chunk if real else zeros)

    async def run(self, q: asyncio.Queue) -> None:
        """Routes every chunk of the shared capture queue."""
        while True:
            self.route(await q.get())

    async def run_clock(self, sleep=asyncio.sleep) -> None:
        """No shared capture (both directions on a WAV file): the state still follows
        talk and the room speaker, once per chunk interval."""
        while True:
            self.update()
            await sleep(CHUNK_MS / 1000)
