"""The meeting-devices warning: the meeting's language on the microphone path early in a
meeting-mode session means the meeting app's devices are not the virtual cables. Every
sentence here is invented."""
import asyncio
import json

from kana import __main__ as cli
from kana.eventlog import EventLog
from kana.session import Direction, MeetDevicesWatch, meeting_language_checker


def test_checker_is_the_inverse_of_the_own_language_check():
    check = meeting_language_checker("en", "ja")
    assert check("はい、そうですね、承知しました") is True    # the meeting's Japanese on the microphone
    assert check("Can you share the screen") is False
    assert check("はい。") is None and check("Can you") is None
    assert meeting_language_checker("en", "es") is None     # script cannot tell them apart
    assert meeting_language_checker("ja", "en") is None


class Clock:
    t = 100.0

    def __call__(self):
        return self.t


def outbound(warned, inbound_silent=lambda: True, log=None):
    watch = MeetDevicesWatch("ja", "BlackHole 2ch", "BlackHole 16ch", warned.append, inbound_silent=inbound_silent)
    d = Direction("OUT", "en", "ja", "m", asyncio.Queue(), connect=None, clock=Clock(), out=lambda *_: None,
                  meeting_language=meeting_language_checker("en", "ja"), on_mic_language=watch.decided, log=log)
    return d, watch


JA = "本日はお時間をいただきありがとうございます"
EN = "Thanks for having me today everyone"


def speak(d, *utterances):
    for text in utterances:
        d._onset()
        d._add("in", text)


def test_warns_once_at_the_second_meeting_language_utterance():
    warned = []
    d, _ = outbound(warned)
    speak(d, EN, JA)
    assert warned == []
    speak(d, EN, JA)
    assert [w["kind"] for w in warned] == ["meet_devices"]
    assert warned[0] == {
        "kind": "meet_devices", "dir": "out", "lang": "ja", "meet_mic": "BlackHole 2ch", "meet_spk": "BlackHole 16ch",
        "inbound_silent": True,
        "text": "The meeting's Japanese is reaching your microphone, not kana's capture. In the meeting app set "
                "Microphone to \"BlackHole 2ch\" and Speakers to \"BlackHole 16ch\"."}
    speak(d, JA, JA)
    assert len(warned) == 1  # never twice


def test_one_utterance_counts_once_however_many_chunks_it_has():
    warned = []
    d, _ = outbound(warned)
    d._onset()
    for _ in range(4):
        d._add("in", JA)
    assert warned == []


def test_never_after_the_sixth_outbound_utterance():
    warned = []
    d, _ = outbound(warned)
    speak(d, JA, EN, EN, EN, EN, EN, JA)  # the second Japanese one is the seventh utterance
    assert warned == []


def test_the_sixth_utterance_still_counts():
    warned = []
    d, _ = outbound(warned)
    speak(d, JA, EN, EN, EN, EN, JA)
    assert len(warned) == 1


def test_inbound_silent_both_ways():
    for silent in (True, False):
        warned = []
        d, _ = outbound(warned, inbound_silent=lambda: silent)
        speak(d, JA, JA)
        assert warned[0]["inbound_silent"] is silent


def test_each_decision_is_a_mic_language_line(tmp_path):
    log = EventLog(tmp_path / "e.jsonl")
    d, _ = outbound([], log=log.for_dir("out"))
    speak(d, EN, JA, "はい。")
    log.close()
    lines = [json.loads(l) for l in open(tmp_path / "e.jsonl")]
    assert [(l["seq"], l["meeting"]) for l in lines if l["ev"] == "mic_language"] == [(1, False), (2, True)]


def test_nothing_is_muted_or_changed():
    warned = []
    d, _ = outbound(warned)
    speak(d, JA, JA)
    assert d.echo_rows == {} and d.echo_dropped_bytes == 0
    assert "".join(r.src_text for r in d.pairer.rows) == JA + JA  # paired as usual


def args(*argv):
    return cli.parse_args(list(argv))


DIRS = {"IN": None, "OUT": None}


def test_wired_in_meeting_mode_only():
    assert isinstance(cli.meet_devices_watch(args(), DIRS, print, lambda: True), MeetDevicesWatch)
    assert cli.meet_devices_watch(args("--mode", "room"), DIRS, print, lambda: True) is None   # one shared mic
    assert cli.meet_devices_watch(args(), {"IN": None}, print, lambda: True) is None          # no outbound
    assert cli.meet_devices_watch(args("--out", "es"), DIRS, print, lambda: True) is None     # same script


def test_language_names_in_the_text():
    for code, name in (("zh", "Chinese"), ("ko", "Korean"), ("hi", "Hindi"), ("ja-JP", "Japanese"), ("ta", "ta")):
        w = MeetDevicesWatch(code, "A", "B", print)
        assert w.fields()["text"].startswith(f"The meeting's {name} is reaching")


def test_warner_sends_the_event_logs_a_line_and_prints_in_terminal_mode(tmp_path, capsys):
    from tests.test_events import Rec
    fields = MeetDevicesWatch("ja", "BlackHole 2ch", "BlackHole 16ch", print).fields()
    rec, log = Rec(), EventLog(tmp_path / "e.jsonl")
    cli.warner(rec, log)(fields)
    log.close()
    assert rec.items == [("warn", fields)]
    line = json.loads(open(tmp_path / "e.jsonl").read())
    assert line["dir"] == "out" and line["ev"] == "warn" and line["kind"] == "meet_devices"
    cli.warner(None, None)(fields)
    assert capsys.readouterr().out == "[warn] " + fields["text"] + "\n"
