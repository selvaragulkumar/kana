"""The translation check (kana/check.py): numbers, magnitudes and negation between a sealed
row's source and translation, and how its `check` events reach the app, the events log, the
terminal and the saved transcript. Every sentence here is invented."""
import asyncio
import json

import pytest

from kana import __main__ as cli
from kana.check import (Finding, RowChecker, check_row, make_checker, negations, polarity, read_en, read_ja)
from kana.eventlog import EventLog
from kana.pairing import Row
from kana.replay import replay
from kana.session import Direction
from kana.transcripts import TranscriptWriter
from tests.test_events import Rec
from tests.test_session import FakeSession, content, make_connect, resp, wait_for


def ja(text, role="src"):
    return [(v.n, v.exp) if v.n is None else v.n for v in read_ja(text, role)]


def en(text, role="src"):
    return [(v.n, v.exp) if v.n is None else v.n for v in read_en(text, role) if not v.weak]


# --- reading Japanese numbers ------------------------------------------------------

@pytest.mark.parametrize("text,values", [
    ("見積もりは3万5千円です", [35000]),
    ("予算は1.5億円ほど", [150_000_000]),
    ("参加者は三十人でした", [30]),
    ("在庫は２，０００個あります", [2000]),          # full-width digits and comma
    ("１２時に集合", [12]),
    ("全部で2,000万円かかります", [20_000_000]),
    ("五千円と千円の二種類", [5000, 1000]),
    ("二〇二六年の計画", [2026]),
    ("会員は120万人を超えました", [1_200_000]),
    ("3,4人で行きます", [3, 4]),
    ("成長率は50%です", [50]),
    ("割引は２０％です", [20]),
    ("約七百五十件の問い合わせ", [750]),
    ("年間100万150万点ほど追加します", [1_000_000, 1_500_000]),  # a repeated scale word: two numbers
])
def test_japanese_number_forms(text, values):
    assert ja(text) == values


def test_japanese_magnitude_only_values():
    assert ja("橋の工事費は数百億円") == [(None, 10)]
    assert ja("数十万件のデータ") == [(None, 5)]
    assert ja("数万人が来場") == [(None, 4)]
    assert ja("数人で来ます") == []          # 数 without a scale word is not a value
    assert ja("数日かかります") == []


def test_japanese_counters_are_stripped_and_kept_in_the_fragment():
    v = read_ja("会員は22人です")[0]
    assert v.n == 22 and v.frag == "22人"
    assert read_ja("費用は数百億円規模")[0].frag == "数百億円"
    assert read_ja("期間は3ヶ月です")[0].frag == "3ヶ月"


def test_japanese_times_keep_the_hour_and_months_keep_the_number():
    assert ja("10時30分に始めます") == [10]
    assert ja("10:30から始めます") == [10]
    assert ja("11月に発表します") == [11]
    assert ja("午後3時に伺います") == [3]
    assert read_ja("午後3時に伺います")[0].alts == (15,)   # 3 o'clock is also 15:00


def test_japanese_words_that_contain_kanji_numerals_are_not_numbers():
    assert ja("一緒に確認しましょう") == []
    assert ja("時間は十分あります") == []
    assert ja("仕様を統一します") == []
    assert ja("万全の準備です") == []
    assert ja("一番大事なのは品質です") == []
    assert ja("三つの案があります") == [3]       # a lone kanji digit before a counter is a number
    assert ja("三案あります") == []              # ... and without one it is not


def test_a_lone_one_on_the_source_side_is_not_read():
    assert ja("一回だけ試します") == []
    assert ja("1つ目の案") == []
    assert ja("1月に始まります") == [1]          # a month stays
    assert ja("1億円の予算") == [100_000_000]


# --- reading English numbers -------------------------------------------------------

@pytest.mark.parametrize("text,values", [
    ("about 30,000 yen", [30000]),
    ("a budget of 1.5 million", [1_500_000]),
    ("two hundred fifty thousand users", [250_000]),
    ("twenty-two engineers", [22]),
    ("twenty two engineers", [22]),
    ("a hundred stores", [100]),
    ("a thousand items", [1000]),
    ("30k downloads", [30000]),
    ("the 3rd floor", [3]),
    ("in 2026", [2026]),
    ("forty-five minutes", [45]),
    ("two hundred and ten", [210]),
])
def test_english_number_forms(text, values):
    assert en(text) == values


def test_english_magnitude_only_values():
    assert en("several hundred million yen") == [(None, 8)]
    assert en("tens of billions of yen") == [(None, 10)]
    assert en("hundreds of millions of users") == [(None, 8)]
    assert en("a few thousand people") == [(None, 3)]
    assert en("thousands of users") == [(None, 3)]


def test_english_months_times_and_the_pronoun_one():
    assert en("We start in November") == [11]
    assert en("by May 3") == [5, 3]
    assert en("May I ask a question?") == []      # the verb, not the month
    assert en("Let's meet at 10:30") == [10]
    assert read_en("at 3 p.m.")[0].alts == (15,)
    assert en("this one is better") == []         # a pronoun on the source side
    assert [v.weak for v in read_en("this one is better", "dst")] == [True]


def test_spoken_numbers_split_by_the_transcription_are_joined():
    """The output transcription writes 468 as "400 68"; both readings match."""
    v = read_en("it costs 400 68 yen")[0]
    assert v.n == 468 and set(v.alts) == {400, 68}
    assert len(read_en("100 150 million products")) == 2   # not a split number: 150 has no room in 100


# --- matching and the kinds --------------------------------------------------------

def test_matching_values_are_not_reported():
    assert check_row("見積もりは3万5千円です。", "The estimate is 35,000 yen.", "ja", "en") is None
    assert check_row("橋の工事費は数百億円です。", "The bridge costs tens of billions of yen.", "ja", "en") is None
    assert check_row("橋の工事費は数百億円です。", "The bridge costs 30 billion yen.", "ja", "en") is None
    assert check_row("11月に始めます。", "We start in November.", "ja", "en") is None
    assert check_row("午後3時に伺います。", "I'll come at 15:00.", "ja", "en") is None
    assert check_row("費用は1.234万円です。", "The cost is 12,340 yen.", "ja", "en") is None   # three figures


def test_magnitude_kind_for_a_hundredfold_error():
    f = check_row("橋の工事費は数百億円です。", "The bridge costs several hundred million yen.", "ja", "en")
    assert f == Finding("magnitude", "数百億円", "several hundred million yen", "tens of billions")
    f = check_row("毎年100万点を追加します。", "We add 100 million products every year.", "ja", "en")
    assert f.kind == "magnitude" and f.expect == "1,000,000"
    f = check_row("We need 30,000 units.", "300万台必要です。", "en", "ja")
    assert f == Finding("magnitude", "30,000 units", "300万台", "3万")


def test_number_kind_for_any_other_mismatch():
    f = check_row("会員は22人です。", "There are 20 members.", "ja", "en")
    assert f == Finding("number", "22人", "20 members", "22")
    f = check_row("We need 35,000 units.", "3万台必要です。", "en", "ja")
    assert f.kind == "number" and f.expect == "3万5000"


def test_a_translation_without_values_is_not_reported():
    assert check_row("参加者は三十人でした。", "There were many participants.", "ja", "en") is None
    assert check_row("参加者は三十人でした。", "There were a few participants.", "ja", "en") is None


def test_translation_values_without_a_source_counterpart_are_not_reported():
    assert check_row("1ダースください。", "Twelve, please.", "ja", "en") is None
    assert check_row("会議は来週です。", "The meeting is on the 3rd next week.", "ja", "en") is None


def test_years_match_as_plain_numbers_and_format_without_a_comma():
    assert check_row("2026年に始めます。", "We start in 2026.", "ja", "en") is None
    assert check_row("2026年に始めます。", "We start in 2025.", "ja", "en").expect == "2026"


def test_ten_percent_units():
    assert check_row("9割ぐらいは対応できます。", "We can cover about 90% of it.", "ja", "en") is None


# --- negation ----------------------------------------------------------------------

@pytest.mark.parametrize("text", [
    "その扉は開かない。", "お金が無い。", "まだ届いていません。", "昨日は行かなかった。",
    "連絡はありませんでした。", "理由もなく笑う。", "時間がなくて困る。", "何も言わずに帰った。",
    "そうはいかぬ。", "それは嘘じゃない。", "それは正解ではない。", "今日は参加できない。",
    "今日は参加できません。", "担当者がいない。", "私はしない。", "そんなことわからん。",
    "在庫なしの商品があります。",
])
def test_japanese_negation_markers(text):
    assert polarity(text, "ja") is True, text


@pytest.mark.parametrize("text", [
    "明日までに送らなければならない。", "早く行かなきゃ。", "確認しないといけない。", "直さなくてはいけない。",
    "行かねばならない。", "やるしかない。", "これだけしか残っていない。", "雨が降るかもしれない。",
    "彼が犯人に違いない。", "それっていいアイデアじゃないですか。", "少し高いのではないでしょうか。",
    "便利じゃん。", "それは名案ではないか。", "来なくても大丈夫です。",
    # measured 2026-11-30
    "すみません、遅れました。", "数が少ない。", "まず確認します。", "画面が見えなくなった。", "東京ないし大阪で。",
    "一部の地域にしか届けられない。",
])
def test_japanese_constructions_that_are_not_negations(text):
    assert polarity(text, "ja") is False, text


@pytest.mark.parametrize("text", [
    "It is not ready.", "It isn't ready.", "We have no budget.", "I never said that.", "None of them came.",
    "Nothing changed.", "Nobody knows.", "It is nowhere to be found.", "Neither option works.",
    "It came without a manual.", "We cannot do that.", "The plan lacks detail.", "The plan is lacking.",
    "They lack time.", "I was unable to join.", "The test failed to run.", "It fails to load.",
    "Unless it rains, we go.", "Neither the first nor the second works.",   # neither … nor is one negation
])
def test_english_negation_markers(text):
    assert polarity(text, "en") is True, text


@pytest.mark.parametrize("text", [
    "It is not only fast but cheap.", "It is not just fast.", "There is no doubt about it.",
    "No problem at all.", "He eats nothing but rice.", "No, that is right.",
    "That's true, isn't it?",                          # measured 2026-11-30: a question tag
])
def test_english_phrases_that_are_not_negations(text):
    assert polarity(text, "en") is False, text


def test_double_negatives_are_affirmative():
    assert polarity("知らないわけではない。", "ja") is False
    assert polarity("It's not that I don't know.", "en") is False
    assert check_row("知らないわけではない。", "It's not that I don't know.", "ja", "en") is None


def test_negation_kind_reports_the_source_polarity():
    f = check_row("その扉は開かない。", "The door opens.", "ja", "en")
    assert f == Finding("negation", "その扉は開かない", "", "negative")
    f = check_row("その扉は開きます。", "The door does not open.", "ja", "en")
    assert f == Finding("negation", "その扉は開きます。", "The door does not open", "affirmative")
    f = check_row("The door does not open.", "扉は開きます。", "en", "ja")
    assert f.kind == "negation" and f.expect == "negative"
    assert check_row("その扉は開かない。", "The door doesn't open.", "ja", "en") is None


def test_negations_inside_words_are_not_markers():
    assert negations("少ないです", "ja") == []
    assert len(negations("すみません、わかりません", "ja")) == 1


def test_numbers_are_reported_before_negation():
    f = check_row("参加者は22人ではない。", "There were 20 participants.", "ja", "en")
    assert f.kind == "number"


# --- one report per row, echo rows, other languages ----------------------------------

def test_rows_without_translation_and_echo_rows_are_not_checked():
    c = RowChecker("ja", "en")
    assert c(1, "その扉は開かない。", "") is None
    assert c(2, "", "The door opens.") is None
    assert c(3, "The door opens.", "The door opens.", echo=True) is None
    assert c.checked == 0


def test_a_row_is_reported_once_per_result():
    c = RowChecker("ja", "en")
    assert c(1, "その扉は開かない。", "The door opens.").kind == "negation"
    assert c(1, "その扉は開かない。", "The door opens.") is None
    assert c(1, "会員は22人です。", "There are 20 members.").kind == "number"   # a new result for the row


def test_only_japanese_and_english_are_checked():
    assert make_checker("ja", "en") is not None and make_checker("en-US", "ja-JP") is not None
    assert make_checker("es", "en") is None and make_checker("ja", "zh") is None
    assert check_row("Il y a 22 personnes.", "There are 20 people.", "fr", "en") is None


def test_the_note_for_the_saved_transcript():
    assert Finding("magnitude", "数百億円", "x", "tens of billions").note() == "— check: 数百億円 → tens of billions"
    assert Finding("negation", "開かない", "", "negative").note() == "— check: source is negative"


# --- in the engine -----------------------------------------------------------------

class Clock:
    t = 100.0

    def __call__(self):
        return self.t


def direction(rec=None, tmp_path=None, out=None, check=True):
    log = EventLog(tmp_path / "e.jsonl") if tmp_path else None
    d = Direction("IN", "ja", "en", "m", asyncio.Queue(), connect=None, emit=rec, clock=Clock(),
                  check=make_checker("ja", "en") if check else None, log=log.for_dir("in") if log else None,
                  out=out or print)
    return d, log


def feed(d, src, dst):
    d._add("in", src)
    d._add("out", dst)


def test_a_sealed_row_emits_one_check_event_and_an_events_log_line(tmp_path):
    rec = Rec()
    d, log = direction(rec, tmp_path)
    feed(d, "橋の工事費は数百億円です。", "The bridge costs several hundred million yen.")
    feed(d, "その扉は開かない。", "The door opens.")
    assert rec.of("check") == []           # nothing until a row is sealed
    d._seal(force=True)
    log.close()
    assert rec.of("check") == [
        {"dir": "in", "row": 1, "kind": "magnitude", "src": "数百億円", "dst": "several hundred million yen",
         "expect": "tens of billions"},
        {"dir": "in", "row": 2, "kind": "negation", "src": "その扉は開かない", "dst": "", "expect": "negative"}]
    lines = [json.loads(l) for l in open(tmp_path / "e.jsonl")]
    checks = [l for l in lines if l["ev"] == "check"]
    assert [(c["dir"], c["row"], c["kind"], c["dst"]) for c in checks] == [("in", 1, "magnitude",
                                                                          "several hundred million yen"),
                                                                         ("in", 2, "negation", "")]
    # the check never changes rows or the transcript ops
    assert [t["row_text"] for t in rec.of("transcript")][-1] == "The door opens."


def test_check_off_emits_nothing():
    rec = Rec()
    d, _ = direction(rec, check=False)
    feed(d, "その扉は開かない。", "The door opens.")
    d._seal(force=True)
    assert rec.of("check") == [] and len(rec.of("transcript")) == 2


def test_check_flag_defaults_to_on():
    assert cli.parse_args([]).check == "on"
    assert cli.parse_args(["--check", "off"]).check == "off"


def test_echo_rows_are_not_checked():
    rec = Rec()
    d, _ = direction(rec)
    d.echo_rows[1] = True
    feed(d, "Open the door, not the window.", "Open the door, the window.")
    d._seal(force=True)
    assert rec.of("check") == []


def test_terminal_mode_prints_a_check_line():
    lines = []
    d, _ = direction(None, out=lines.append)
    feed(d, "橋の工事費は数百億円です。", "The bridge costs several hundred million yen.")
    feed(d, "その扉は開かない。", "The door opens.")
    d._seal(force=True)
    assert "[check] in#1 magnitude: 数百億円 → several hundred million yen (expect tens of billions)" in lines
    assert "[check] in#2 negation: その扉は開かない (expect negative)" in lines


def test_saved_markdown_gets_an_italic_line_under_the_row_and_the_srt_does_not(tmp_path):
    w = TranscriptWriter(tmp_path, start_mono=0.0)
    r = Row(1, 1, 1.0, 2.0, src=["橋の工事費は数百億円です。"], dst=["The bridge costs several hundred million yen."])
    w.add("in", r.src_text, r.dst_text, r.first, r.last)
    w.note(check_row(r.src_text, r.dst_text, "ja", "en").note())
    md = w.md.read_text().splitlines()
    assert md[-2].startswith("| ") and "橋の工事費は数百億円です。" in md[-2]
    assert md[-1] == "| | | | *— check: 数百億円 → tens of billions* |"
    assert "check" not in w.srt.read_text()


async def test_amain_sends_check_events_and_writes_the_note(monkeypatch, tmp_path):
    from tests.test_events import FakeStream
    monkeypatch.setattr(cli.audio, "Playback", FakeStream)
    monkeypatch.setattr(cli.audio, "Capture", FakeStream)
    s = FakeSession([[resp(server_content=content(inp="その扉は開かない。")),
                      resp(server_content=content(outp="The door opens."))]], block_after=True)
    connect, _ = make_connect([s])
    args = cli.parse_args(["--json", "--only", "in", "--save-dir", str(tmp_path)])
    dirs = {"IN": (("dev", 5, "BlackHole 16ch"), (1, "AirPods"))}
    cmds: asyncio.Queue = asyncio.Queue()

    async def commands():
        while (l := await cmds.get()) is not None:
            yield l

    rec = Rec()
    task = asyncio.create_task(cli.amain(args, dirs, connect, emit=rec, commands=commands()))
    await wait_for(lambda: len(rec.of("transcript")) == 2)
    cmds.put_nowait('{"cmd":"quit"}')
    await asyncio.wait_for(task, 2)
    assert rec.of("check") == [{"dir": "in", "row": 1, "kind": "negation", "src": "その扉は開かない", "dst": "",
                                "expect": "negative"}]
    md = next(tmp_path.glob("transcripts/*.md")).read_text()
    assert "*— check: source is negative*" in md


def test_replay_collects_check_events():
    t0 = 1794481000.0
    events = [{"t": t0, "ev": "start", "in_lang": "en", "out_lang": "ja"},
              {"t": t0 + 1, "dir": "in", "ev": "utterance_open", "seq": 1, "onset": True},
              {"t": t0 + 1.5, "dir": "in", "ev": "input_transcription", "text": "参加者は22人でした。"},
              {"t": t0 + 1.8, "dir": "in", "ev": "output_transcription", "text": "There were 20 participants."},
              {"t": t0 + 30, "dir": "in", "ev": "stopped"}]
    res = replay(events, "in", check=True)
    assert res.checked == 1
    assert res.checks == [{"dir": "in", "row": 1, "kind": "number", "src": "22人", "dst": "20 participants",
                           "expect": "22"}]
    assert replay(events, "in").checks == []          # off unless asked
