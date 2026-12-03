"""Room mode (--mode room): one room microphone time-shared by the two directions
(kana/room.py), the room loop guard in plan(), and the refusals. No real device is
opened: the router gets a fake capture queue, a fake room speaker and a fake clock."""
import asyncio
import json

import numpy as np
import pytest

from kana import __main__ as cli
from kana import audio
from kana.room import LISTENING, SETTLING, SPEAKING, RoomRouter
from tests.test_device_reopen import Clock, sd  # noqa: F401  (sd is a fixture)

REAL = b"\x01\x02" * 1600  # one 100 ms chunk, 3200 bytes
ZEROS = bytes(len(REAL))


class Speaker:
    """The room speaker: queued milliseconds settable, played samples counted."""

    def __init__(self):
        self.queued = 0
        self.samples = 0

    def queued_ms(self):
        return self.queued

    def played(self):
        return self.samples


class Room:
    """A router with both directions fed, a talk flag, a fake clock and a state log."""

    def __init__(self, tail_ms=500, talk=False, speaker=True):
        self.talk = talk
        self.clock = Clock(0.0)
        self.speaker = Speaker() if speaker else None
        self.changes = []
        self.r = RoomRouter(lambda: self.talk, self.speaker, tail_ms, clock=self.clock,
                            on_state=lambda state, q: self.changes.append((state, q)))
        self.inq, self.outq = asyncio.Queue(maxsize=50), asyncio.Queue(maxsize=50)
        self.r.feeds = {"IN": self.inq, "OUT": self.outq}

    def chunk(self):
        """One chunk interval: route a real chunk; returns (state, inbound got, outbound got)."""
        self.r.route(REAL)
        self.clock.t += 0.1
        return self.r.state, self.inq.get_nowait(), self.outq.get_nowait()


def test_router_state_table():
    room = Room()
    assert room.chunk() == (LISTENING, REAL, ZEROS)
    room.talk = True
    assert room.chunk() == (SPEAKING, ZEROS, REAL)
    room.talk = False
    room.speaker.queued = 800  # the Japanese is still playing
    assert room.chunk() == (SETTLING, ZEROS, ZEROS)
    for b in (REAL, ZEROS):
        assert len(b) == 3200 and isinstance(b, bytes)


def test_settling_ends_at_drained_plus_tail():
    room = Room(tail_ms=450)  # tails off the 100 ms chunk grid: no float ties in the fake clock
    room.talk = True
    room.chunk()
    room.talk = False
    room.speaker.queued = 300
    states = []
    for i in range(12):
        if i == 3:  # drained after the 4th settling chunk
            room.speaker.queued = 0
        states.append(room.chunk()[0])
    # busy through chunk 2 (t=0.3), then 0.45 s of tail: listening from t=0.8 (chunk 7)
    assert states == [SETTLING] * 7 + [LISTENING] * 5
    assert room.changes == [(SPEAKING, 0), (SETTLING, 300), (LISTENING, 0)]


def test_talk_off_with_nothing_queued_settles_for_the_tail_only():
    room = Room(tail_ms=250)
    room.talk = True
    room.chunk()  # last speaking chunk at t=0
    room.talk = False
    assert [room.chunk()[0] for _ in range(5)] == [SETTLING, SETTLING, LISTENING, LISTENING, LISTENING]


def test_talk_on_during_settling_resumes_speaking_at_once():
    room = Room()
    room.talk = True
    room.chunk()
    room.talk = False
    room.speaker.queued = 1000
    assert room.chunk()[0] == SETTLING
    room.talk = True
    assert room.chunk() == (SPEAKING, ZEROS, REAL)
    assert [s for s, _ in room.changes] == [SPEAKING, SETTLING, SPEAKING]


def test_japanese_arriving_after_settling_settles_again():
    """The model often answers after talk was released: playback that starts while
    listening takes the microphone off the inbound side again."""
    room = Room(tail_ms=150)
    for _ in range(3):
        room.chunk()
    room.speaker.samples += 960  # a short chunk played and drained between two polls
    assert room.chunk() == (SETTLING, ZEROS, ZEROS)
    assert [room.chunk()[0] for _ in range(3)] == [SETTLING, LISTENING, LISTENING]  # t=0.4, 0.5, 0.6


def test_room_events_in_order_and_talk_at_start():
    room = Room(talk=True)
    assert room.r.state == SPEAKING  # talk starts on (--out-file): the first room event says speaking
    room.chunk()
    room.talk = False
    for _ in range(8):
        room.chunk()
    room.talk = True
    room.chunk()
    assert [s for s, _ in room.changes] == [SETTLING, LISTENING, SPEAKING]


def test_only_in_has_no_speaking_side():
    """--only in: talk is always off and there is no room speaker, so it is always listening."""
    clock = Clock(0.0)
    r = RoomRouter(lambda: False, None, 500, clock=clock)
    q = asyncio.Queue()
    r.feeds = {"IN": q}
    for _ in range(5):
        r.route(REAL)
        clock.t += 0.1
        assert q.get_nowait() == REAL
    assert r.state == LISTENING


async def test_run_routes_every_capture_chunk():
    room = Room()
    src = asyncio.Queue()
    task = asyncio.create_task(room.r.run(src))
    for _ in range(3):
        src.put_nowait(REAL)
    while src.qsize():
        await asyncio.sleep(0)
    await asyncio.sleep(0)
    task.cancel()
    assert room.inq.qsize() == room.outq.qsize() == 3


async def test_run_clock_follows_talk_without_a_capture():
    room = Room()
    steps = []

    async def sleep(s):
        steps.append(s)
        room.talk = len(steps) >= 2
        await asyncio.sleep(0)

    task = asyncio.create_task(room.r.run_clock(sleep))
    while len(steps) < 3:
        await asyncio.sleep(0)
    task.cancel()
    assert steps[0] == 0.1 and room.r.state == SPEAKING


async def test_playback_reports_queued_ms_and_played(sd):  # noqa: F811
    p = audio.Playback(4, catch_up_ms=None, name="MacBook Pro Speakers", clock=Clock())
    p.open()
    assert p.queued_ms() == 0 and p.played() == 0
    p.feed(np.full(2400, 500, dtype="<i2").tobytes())  # 100 ms at 24 kHz
    assert p.queued_ms() == 100
    out = np.zeros((1200, 1), dtype=np.int16)
    p._cb(out, 1200, None, None)  # the device played half of it
    assert p.queued_ms() == 50 and p.played() == 1200


# --- plan() in room mode ---------------------------------------------------------

DEVICES = {("MacBook Pro Microphone", "input"): 0, (None, "input"): 0,
           ("AirPods", "output"): 1, (None, "output"): 2, ("MacBook Pro Speakers", "output"): 2,
           ("BlackHole 2ch", "output"): 3, ("BlackHole 16ch", "input"): 5}
NAMES = {0: "MacBook Pro Microphone", 1: "AirPods", 2: "MacBook Pro Speakers", 3: "BlackHole 2ch",
         5: "BlackHole 16ch"}


@pytest.fixture
def devices(monkeypatch):
    monkeypatch.setattr(cli, "resolve_device", lambda args, name, kind: (DEVICES[(name, kind)],
                                                                          NAMES[DEVICES[(name, kind)]]))


def room_args(*extra):
    return cli.parse_args(["--mode", "room", *extra])


def test_plan_room_shares_the_microphone_and_ignores_the_meeting_devices(devices):
    dirs = cli.plan(room_args("--spk", "AirPods", "--mic", "nope", "--meet-mic", "nope", "--meet-spk", "nope"))
    mic = ("dev", 0, "MacBook Pro Microphone")
    assert dirs == {"IN": (mic, (1, "AirPods")), "OUT": (mic, (2, "MacBook Pro Speakers"))}


def test_plan_room_needs_distinct_earphones_and_room_speaker(devices):
    with pytest.raises(audio.DeviceError) as e:
        cli.plan(room_args())  # both on the system default output
    assert str(e.value) == ('Earphones and room speaker are both "MacBook Pro Speakers": the room would hear '
                            "your English; pick earphones")


def test_plan_room_refuses_virtual_cable_earphones(devices):
    with pytest.raises(audio.DeviceError) as e:
        cli.plan(room_args("--spk", "BlackHole 2ch"))
    assert str(e.value) == "Earphones are a virtual cable; in person, pick real earphones"
    with pytest.raises(audio.DeviceError, match="virtual cable"):
        cli.plan(room_args("--only", "in", "--spk", "BlackHole 2ch"))


def test_plan_room_only_in_and_only_out(devices):
    mic = ("dev", 0, "MacBook Pro Microphone")
    assert cli.plan(room_args("--only", "in")) == {"IN": (mic, (2, "MacBook Pro Speakers"))}
    assert cli.plan(room_args("--only", "out")) == {"OUT": (mic, (2, "MacBook Pro Speakers"))}


def test_plan_room_file_seams(devices):
    dirs = cli.plan(room_args("--spk", "AirPods", "--in-file", "a.wav", "--out-file", "b.wav"))
    assert dirs == {"IN": (("file", "a.wav"), (1, "AirPods")), "OUT": (("file", "b.wav"), (2, "MacBook Pro Speakers"))}


def test_room_with_passthrough_is_fatal_before_any_device(monkeypatch, capsys):
    def no_devices(*a, **k):
        raise AssertionError("a device was resolved")
    monkeypatch.setattr(cli, "resolve_device", no_devices)
    monkeypatch.setattr(cli, "plan_passthrough", no_devices)
    assert cli.main(["--json", "--mode", "room", "--passthrough"]) == 2
    out = [json.loads(l) for l in capsys.readouterr().out.splitlines()]
    assert out == [{"t": out[0]["t"], "ev": "error", "fatal": True, "text": "pass-through needs a meeting app"}]


def test_room_flags_defaults():
    args = cli.parse_args([])
    assert (args.mode, args.room_mic, args.room_spk, args.room_tail) == ("meeting", None, None, 500)
    args = cli.parse_args(["--mode", "room", "--room-mic", "iPhone", "--room-spk", "Speakers", "--room-tail", "800"])
    assert (args.mode, args.room_mic, args.room_spk, args.room_tail) == ("room", "iPhone", "Speakers", 800)


async def test_amain_room_routes_the_microphone_by_talk(monkeypatch):
    """One capture queue feeds both sessions: listening sends the room to the inbound
    session only, talk on sends it to the outbound session only, talk off settles for
    the tail and then the inbound session hears the room again."""
    import contextlib

    from kana import events
    from tests.test_events import Rec, _fast_ticker
    from tests.test_session import FakeSession, wait_for
    caps = []

    class OneCapture:
        def __init__(self, device, q, loop, **kw):
            caps.append(q)

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            pass

    class RoomSpeaker(OneCapture):
        def __init__(self, *a, **k):
            pass

        def queued_ms(self):
            return 0

        def played(self):
            return 0

        async def pump(self, q):
            await asyncio.Event().wait()

    sessions = {"en": FakeSession([], block_after=True), "ja": FakeSession([], block_after=True)}

    @contextlib.asynccontextmanager
    async def connect(model, config):  # inbound translates into en, outbound into ja
        yield sessions[config.translation_config.target_language_code]

    monkeypatch.setattr(cli.audio, "Capture", OneCapture)
    monkeypatch.setattr(cli.audio, "Playback", RoomSpeaker)
    monkeypatch.setattr(events, "audio_ticker", lambda dirs, emit, interval=1.0: _fast_ticker(dirs, emit))
    args = cli.parse_args(["--json", "--mode", "room", "--room-tail", "50", "--vad", "off",
                           "--model", "m-translate", "--no-save"])
    mic = ("dev", 0, "MacBook Pro Microphone")
    dirs = {"IN": (mic, (1, "AirPods")), "OUT": (mic, (2, "MacBook Pro Speakers"))}
    cmds: asyncio.Queue = asyncio.Queue()

    async def commands():
        while (l := await cmds.get()) is not None:
            yield l

    def sent(lang):
        return [c["audio"].data for c in sessions[lang].sent if c.get("audio") is not None]

    loud = np.full(1600, 3000, dtype="<i2").tobytes()

    async def feed_until(cond):
        for _ in range(200):
            caps[0].put_nowait(loud)
            await asyncio.sleep(0.005)
            if cond():
                return
        raise AssertionError("timed out")

    rec = Rec()
    task = asyncio.create_task(cli.amain(args, dirs, connect, emit=rec, commands=commands()))
    await wait_for(lambda: rec.of("talk"))
    assert len(caps) == 1  # one capture for both directions
    await feed_until(lambda: sent("en"))  # listening: the inbound session hears the room
    assert sent("ja") == []
    cmds.put_nowait('{"cmd":"talk","on":true}')
    await feed_until(lambda: sent("ja"))
    heard_in = len(sent("en"))
    await feed_until(lambda: len(sent("ja")) > 3)
    assert len(sent("en")) <= heard_in + 1  # at most the chunk in flight when talk turned on
    cmds.put_nowait('{"cmd":"talk","on":false}')
    await feed_until(lambda: rec.of("room")[-1]["state"] == "listening")
    await feed_until(lambda: len(sent("en")) > heard_in + 1)  # the inbound session hears the room again
    cmds.put_nowait('{"cmd":"quit"}')
    await asyncio.wait_for(task, 2)
    assert [f["state"] for f in rec.of("room")] == ["listening", "speaking", "settling", "listening"]
    assert set(sent("ja")) == {loud}  # the outbound session only ever got the real microphone


def test_inbound_is_muted_outside_listening():
    room = Room()
    muted = cli.inbound_muted(room.r)
    assert muted() is False
    room.talk = True
    room.chunk()
    assert muted() is True
