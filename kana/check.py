"""The translation check: numbers, magnitudes and negation, source against translation.

The 2026-11-16 accuracy check found that the errors a listener cannot notice from the
English alone are numbers (a 万 or 億 off by a hundred) and flipped negations, with the
source transcription right beside them. So once the pairer has sealed a row (no more
text can join it), the row's two sides are read for numbers and for polarity and any
mismatch is reported as a `check` event, a small note under the row. The check only
reads text: it never touches audio, rows or pairing.

Spec: docs/superpowers/specs/2026-11-30-translation-check-and-meet-devices.md. Readers
exist for Japanese and English; a direction between other languages is not checked."""
from __future__ import annotations

import math
import re
from dataclasses import dataclass

# --- values ----------------------------------------------------------------------


@dataclass(frozen=True)
class Value:
    """A number read from text. `n` None = magnitude-only (数百億, "tens of billions"):
    the power of ten `exp` is known, the mantissa is not. `alts` are other readings
    that also match (3 p.m. is 15). A `weak` value ("a", "once") can match a source
    value but never triggers a report, nor counts as the side having values."""
    n: float | None
    exp: int
    frag: str
    alts: tuple = ()
    weak: bool = False


def _exp(n: float) -> int:
    return 0 if n == 0 else math.floor(math.log10(abs(n)) + 1e-9)


def _val(n: float, frag: str, alts=(), weak=False) -> Value:
    return Value(n, _exp(n), frag, tuple(alts), weak)


def _sig3(n: float) -> str:
    return f"{n:.2e}"  # mantissa to three significant figures, and the exponent


def match(a: Value, b: Value) -> bool:
    """Equal to three significant figures, or one is magnitude-only and the other is
    within the same power of ten."""
    if a.n is None or b.n is None:
        return a.exp == b.exp
    return any(_sig3(x) == _sig3(y) for x in (a.n, *a.alts) for y in (b.n, *b.alts))


def hundredfold(a: Value, b: Value) -> bool:
    """b differs from a by a factor of exactly 10^k, k >= 2 (three-figure rounding)."""
    if abs(a.exp - b.exp) < 2:
        return False
    if a.n is None or b.n is None:
        return True
    return _sig3(a.n).split("e")[0] == _sig3(b.n).split("e")[0]


def _hour_alts(h: float) -> tuple:
    """A clock hour matches its 12-hour twin: 午後3時 / 15時 / 3 p.m."""
    if h == int(h) and 1 <= h <= 12:
        return (h + 12,)
    if h == int(h) and 13 <= h <= 23:
        return (h - 12,)
    return ()


# --- Japanese ------------------------------------------------------------------------

_FW = str.maketrans("０１２３４５６７８９，．：", "0123456789,.:")
_KDIGIT = {"〇": 0, "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
_KMUL = {"十": 1, "百": 2, "千": 3}
_KSCALE = {"万": 4, "億": 8, "兆": 12}
_JA_RUN = re.compile(r"[0-9.,:〇一二三四五六七八九十百千万億兆数]+")
# counters and units stripped after a number (kept in the fragment)
JA_COUNTERS = ("パーセント", "ヶ月", "か月", "カ月", "ヵ月", "円", "個", "人", "件", "回", "社", "名", "台",
               "分", "時", "日", "月", "年", "%", "％", "つ", "本", "枚", "倍", "歳", "週", "割", "店", "館", "点",
               "万円", "億円")
# a lone kanji digit inside these is a word, not a number (一緒 together, 一番 most, 十分 enough)
JA_WORDS = ("十分", "一緒", "一番", "一応", "一部", "一方", "一般", "一度", "一旦", "一時", "一生", "一体",
            "一気", "一切", "一層", "一致", "一斉", "一律", "一環", "一貫", "一通り", "一杯", "一人一人",
            "一つ一つ", "一言", "一瞬", "一定", "一覧", "一括", "一件一件", "万が一", "万全", "千葉", "百貨",
            "八百屋", "九州", "四国", "一石二鳥", "二度と", "一歩", "一所懸命", "一生懸命", "一流", "一員",
            "唯一", "統一", "同一", "均一", "随一", "画一", "一本化", "一本", "一手", "一角", "一品",
            "一日中", "一から", "一回り", "三重", "千代田", "八重洲", "六本木", "五反田", "九段", "百合",
            "二子玉川", "万博", "一押し", "一推し", "一期一会")
# a kanji number after one of these kanji is still a number (約三十, 毎月三回, 第一)
_JA_PREFIX_OK = set("約計全第毎各年月日週合総")


def _ja_numbers(run: str) -> list[tuple[int, int, float | None, int]]:
    """(start, end, value, exp) of each number in a run of digits, kanji numerals and
    scale words; value None for 数… (magnitude-only). 3万5千 is one number, 100万150万 two
    (a scale word not smaller than the last one starts a new number)."""
    out = []
    i, n = 0, len(run)
    while i < n:
        vague = run[i] == "数"
        start = i
        j = i + 1 if vague else i
        if vague and (j >= n or (run[j] not in _KMUL and run[j] not in _KSCALE)):
            i += 1
            continue  # 数 alone (数人, 数日) is not a value
        total, section, cur, seen, last_scale = 0.0, 0.0, None, vague, 99
        seg = j  # where the current digits began
        end = j
        while j < n:
            ch = run[j]
            if ch.isdigit():
                if cur is not None and not isinstance(cur, int):
                    break  # digits right after digits: not one number
                m = re.match(r"[0-9]+(?:\.[0-9]+)?", run[j:])
                if cur is None:
                    seg = j
                cur, seen = float(m.group()), True
                j += m.end()
            elif ch in _KDIGIT:
                if cur is None:
                    seg = j
                cur = _KDIGIT[ch] if cur is None or not isinstance(cur, int) else cur * 10 + _KDIGIT[ch]
                seen = True
                j += 1
            elif ch in _KMUL:
                if cur is None and section == 0 and total == 0 and not seen:
                    seg = j
                section += (1 if cur is None else cur) * 10 ** _KMUL[ch]
                cur, seen = None, True
                j += 1
            elif ch in _KSCALE:
                if not seen:
                    break  # 万 alone (万全, 万が一)
                if _KSCALE[ch] >= last_scale:  # 100万150万: a second number
                    break
                total += (section + (cur if cur is not None else (1 if section == 0 else 0))) * 10 ** _KSCALE[ch]
                section, cur, last_scale = 0.0, None, _KSCALE[ch]
                j += 1
            else:
                break
            end = j
        if _KSCALE.get(run[j:j + 1], 0) >= last_scale and last_scale != 99:
            end = seg  # the digits before the repeated scale word belong to the next number
            value = total
        else:
            value = total + section + (cur or 0)
        if end <= start or not seen:
            i = max(i + 1, end)
            continue
        if vague:
            out.append((start, end, None, _exp(value)))
        else:
            out.append((start, end, float(value), _exp(value)))
        i = end
    return out


def _covered(t: str, pos: int, words) -> bool:
    return any(t.startswith(w, s) for w in words for s in range(max(0, pos - len(w) + 1), pos + 1))


def read_ja(text: str, role: str = "src") -> list[Value]:
    t = text.translate(_FW)  # same length: fragments are cut from the original text
    vals: list[Value] = []
    skip_until = -1
    for m in _JA_RUN.finditer(t):
        run = m.group()
        # commas: 1,000 is one number, 3,4 two; 10:30 keeps the hour
        pieces, k = [], 0
        for c in re.finditer(r",(?![0-9]{3}(?![0-9]))|:[0-9]{2}|[.,:]$", run):
            pieces.append((k, run[k:c.start()], c.group().startswith(":") and len(c.group()) == 3))
            k = c.end()
        pieces.append((k, run[k:], False))
        for off, piece, is_time in pieces:
            piece = piece.replace(",", "") if re.fullmatch(r"[0-9]{1,3}(,[0-9]{3})+.*", piece) else piece
            base = m.start() + off
            for s, e, n, exp in _ja_numbers(piece):
                pos, end = base + s, base + e
                if pos < skip_until:
                    continue
                raw = run[off + s:off + e]
                after = t[end:end + 5]
                counter = next((c for c in JA_COUNTERS if after.startswith(c)), "")
                if not any(ch.isdigit() for ch in raw):  # kanji numerals: words often contain them
                    before = t[pos - 1] if pos > 0 else ""
                    if _covered(t, pos, JA_WORDS):
                        continue
                    if re.match(r"[一-鿿]", before) and before not in _JA_PREFIX_OK:
                        continue  # inside a compound word (統一, 同一)
                    if len(raw) == 1 and raw in _KDIGIT and not counter:
                        continue  # a lone kanji digit is a number only before a counter
                    if raw in ("十", "百", "千") and not counter:
                        continue
                if n == 1 and raw in ("1", "一") and counter not in ("月", "時", "日", "年", "%", "％", "パーセント"):
                    if role == "src":
                        continue  # 1つ, 一回, 一人: English says "one", "once", "a", "alone"
                frag = text[pos:end + len(counter)]
                if counter == "時" or (is_time and e == len(piece)):
                    mm = re.match(r"時[0-9〇一二三四五六七八九十]+分", t[end:])
                    skip_until = end + (mm.end() if mm else 1)  # 10時30分 keeps the hour only
                    vals.append(_val(n, frag, _hour_alts(n)))
                elif n is None:
                    vals.append(Value(None, exp, frag))
                else:
                    alts = ()
                    if counter == "年" and n == int(n) and n < 100:
                        alts = (2000 + n,)  # 26年 = 2026
                    elif counter == "割":
                        alts = (n * 10,)  # 9割 = 90%
                    vals.append(_val(n, frag, alts))
    return vals


# --- English -------------------------------------------------------------------------

_EN_UNITS = {w: i for i, w in enumerate(
    "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen "
    "seventeen eighteen nineteen".split())}
_EN_TENS = {w: 10 * (i + 2) for i, w in enumerate("twenty thirty forty fifty sixty seventy eighty ninety".split())}
_EN_SCALE = {"hundred": 2, "thousand": 3, "million": 6, "billion": 9, "trillion": 12}
_EN_PLURAL = {"tens": 1, "dozens": 1, "hundreds": 2, "thousands": 3, "millions": 6, "billions": 9, "trillions": 12}
MONTHS = {m: i + 1 for i, m in enumerate(
    "January February March April May June July August September October November December".split())}
_EN_TOKEN = re.compile(r"[AaPp]\.[Mm]\.|\d[\d,]*(?:\.\d+)?(?::\d{2})?(?:st|nd|rd|th|k|K)?|[A-Za-z]+(?:['’][A-Za-z]+)?|[^\sA-Za-z\d]")
_MAY_CONTEXT = {"in", "of", "by", "until", "since", "from", "early", "late", "mid", "end", "next", "last", "this"}


def _word_number(w: str) -> int | None:
    w = w.lower()
    if w in _EN_UNITS and w != "zero":
        return _EN_UNITS[w]
    if w in _EN_TENS:
        return _EN_TENS[w]
    if "-" in w:
        a, _, b = w.partition("-")
        if a in _EN_TENS and b in _EN_UNITS and 0 < _EN_UNITS[b] < 10:
            return _EN_TENS[a] + _EN_UNITS[b]
    return None


def _tokens(text: str) -> list[tuple[str, int, int]]:
    # number words joined by hyphens ("twenty-two") are one token
    out = []
    for m in re.finditer(r"[A-Za-z]+-[A-Za-z]+|" + _EN_TOKEN.pattern, text):
        out.append((m.group(), m.start(), m.end()))
    return out


def read_en(text: str, role: str = "src") -> list[Value]:
    toks = _tokens(text)
    low = [t[0].lower() for t in toks]
    vals: list[Value] = []
    i = 0

    def nxt_word(j):
        return low[j] if j < len(low) else ""

    def frag(a, b):
        b2 = b
        if b2 + 1 < len(toks) and low[b2] == "of" and re.fullmatch(r"[A-Za-z]+", toks[b2 + 1][0]):
            b2 += 2  # "tens of billions of yen"
        elif b2 < len(toks) and re.fullmatch(r"[A-Za-z]+", toks[b2][0]) and low[b2] not in ("and", "or", "to", "of"):
            b2 += 1  # the counted noun: "20 members"
        return text[toks[a][1]:toks[b2 - 1][2]]

    while i < len(toks):
        w, lw = toks[i][0], low[i]
        start = i
        # magnitude-only: several / a few / tens of / hundreds of ... before a scale word
        vague_exp = None
        if lw == "several" or (lw == "a" and nxt_word(i + 1) == "few") or lw == "few":
            j = i + (2 if lw == "a" else 1)
            if nxt_word(j) in _EN_SCALE or nxt_word(j) in _EN_PLURAL:
                vague_exp, i = 0, j
        if lw in _EN_PLURAL or vague_exp is not None:
            e = vague_exp or 0
            j = i
            got = False
            while j < len(low) and (low[j] in _EN_PLURAL or low[j] in _EN_SCALE):
                e += _EN_PLURAL.get(low[j], _EN_SCALE.get(low[j], 0))
                got = True
                j += 1
                if nxt_word(j) == "of" and (nxt_word(j + 1) in _EN_PLURAL or nxt_word(j + 1) in _EN_SCALE):
                    j += 1
            if got and not (lw in ("tens", "dozens") and e == 1):
                vals.append(Value(None, e, frag(start, j)))
                i = j
                continue
            i = start
        # a number: digits or number words, then scale words
        num, j, is_time, ordinal = None, i, False, False
        m = re.fullmatch(r"(\d[\d,]*(?:\.\d+)?)(:\d{2})?(st|nd|rd|th|k|K)?", w)
        if m and re.fullmatch(r"\d{1,3}(,\d{3})*(\.\d+)?|\d+(\.\d+)?", m.group(1)):
            num = float(m.group(1).replace(",", ""))
            is_time = bool(m.group(2))
            if m.group(3) in ("k", "K"):
                num *= 1000
            ordinal = m.group(3) in ("st", "nd", "rd", "th")
            j = i + 1
        elif m:  # "3,4": two numbers
            parts = [p for p in m.group(1).split(",") if p]
            for p in parts:
                vals.append(_val(float(p), p))
            i += 1
            continue
        elif _word_number(lw) is not None:
            num, j = float(_word_number(lw)), i + 1
            if nxt_word(j) and _word_number(nxt_word(j)) is not None and lw in _EN_TENS and _word_number(nxt_word(j)) < 10:
                num += _word_number(nxt_word(j))  # "twenty two"
                j += 1
        elif lw in ("a", "an") and nxt_word(i + 1) in _EN_SCALE:
            num, j = 1.0, i + 1
        if num is None:
            if w in MONTHS and (w != "May" or (i > 0 and low[i - 1] in _MAY_CONTEXT)
                                or re.fullmatch(r"\d+", toks[i + 1][0] if i + 1 < len(toks) else "")):
                vals.append(_val(MONTHS[w], w))
            elif role == "dst" and lw in ("a", "an", "once", "single", "one"):
                vals.append(_val(1.0, w, weak=True))
            i += 1
            continue
        # scale words: two hundred fifty thousand, 1.5 million
        total, cur = 0.0, num
        while j < len(low):
            if low[j] == "hundred":
                cur *= 100
                j += 1
                if nxt_word(j) == "and" and _word_number(nxt_word(j + 1)) is not None:
                    j += 1
                if _word_number(nxt_word(j)) is not None:
                    cur += _word_number(nxt_word(j))
                    j += 1
            elif low[j] in ("thousand", "million", "billion", "trillion"):
                total += cur * 10 ** _EN_SCALE[low[j]]
                cur = 0.0
                j += 1
                if _word_number(nxt_word(j)) is not None:
                    cur = float(_word_number(nxt_word(j)))
                    j += 1
            else:
                break
        n = total + cur
        alts = ()
        if is_time or nxt_word(j) in ("o'clock", "am", "pm", "a.m.", "p.m."):
            alts = _hour_alts(n)
        if lw == "one" and j == i + 1:  # "one of", "this one", "no one": a pronoun more often than a count
            if role == "dst":
                vals.append(_val(1.0, w, weak=True))
            i = j
            continue
        vals.append(_val(n, frag(start, j), alts))
        i = j
    return _join_split_digits(vals, text)


def _join_split_digits(vals: list[Value], text: str) -> list[Value]:
    """The output transcription splits spoken numbers: "400 68" for 468, "5,000 300" for
    5,300. A round number followed at once by a shorter one is read as their sum too."""
    out: list[Value] = []
    for v in vals:
        prev = out[-1] if out else None
        if (prev is not None and prev.n is not None and v.n is not None and not prev.weak and not v.weak
                and prev.n == int(prev.n) and v.n == int(v.n) and v.n > 0
                and re.search(re.escape(prev.frag.split()[0]) + r"\s+" + re.escape(v.frag.split()[0]), text)):
            zeros = len(str(int(prev.n))) - len(str(int(prev.n)).rstrip("0"))
            if 0 < len(str(int(v.n))) <= zeros:
                out[-1] = _val(prev.n + v.n, f"{prev.frag.split()[0]} {v.frag}", (prev.n, v.n))
                continue
        out.append(v)
    return out


def read_values(text: str, lang: str, role: str = "src") -> list[Value]:
    return read_ja(text, role) if _base(lang) == "ja" else read_en(text, role)


# --- polarity ------------------------------------------------------------------------

_JA_CLAUSE_END = r"(?=[。、？！?!,.\s]|$)"
# not negations in meaning: obligation, only, might, surely, rhetorical/suggestion, even if not
JA_NOT_NEGATION = [
    r"なければ(?:ならな(?:い|かった)|なりません(?:でした)?|いけな(?:い|かった)|いけません(?:でした)?|だめ|ダメ|駄目|(?=[。、？！?!,.\s]|$))",
    r"なきゃ(?:いけな(?:い|かった)|いけません|ならな(?:い|かった)|だめ|ダメ)?",
    r"ないと(?:いけな(?:い|かった)|いけません(?:でした)?|だめ|ダメ|駄目)",
    r"なくて(?:は|も)?(?:いけな(?:い|かった)|いけません(?:でした)?|ならな(?:い|かった)|なりません)",
    r"なくては(?:いけな(?:い|かった)|いけません|ならな(?:い|かった)|なりません)?",
    r"ねば(?:ならな(?:い|かった)|ならぬ|なりません)?",
    r"しかな(?:い|かった)|しかありません(?:でした)?",  # だけしか … ない: see _after_shika
    r"かもしれな(?:い|かった)|かもしれません(?:でした)?|かも知れな(?:い|かった)|かも知れません",
    r"に違いな(?:い|かった)|に違いありません",
    r"(?:じゃ|では)な(?:い|かった)(?:です|でしょう)?か" + _JA_CLAUSE_END,
    r"(?:じゃ|では)ありません(?:でした)?か" + _JA_CLAUSE_END,
    r"じゃん",
    r"なくても",
]
# Added by the 2026-11-30 measurement (docs/research/2026-11-30-translation-check.md): words that
# contain the letters of a marker but are no negation, and constructions read as no negation.
JA_NOT_NEGATION_MEASURED = [
    r"すみません(?:でした)?|すいません(?:でした)?|すいませ|すんません|申し訳(?:ありません|ございません|ない)(?:でした)?",
    r"少な(?:い|く|かった)|危な(?:い|く|かった)|間もなく|まもなく|何となく|なんとなく|とんでもな(?:い|く)",
    r"まず|はず|わずか|ずつ|ずっと|あず|いずれ|しずか|静か",
    r"ないし",                       # or (A ないし B)
    r"なくな(?:る|っ|り|ら|れ)",      # 見えなくなる: becomes invisible, "disappears"
]
_JA_MARKER = re.compile(
    r"ませんでした|できません|なかった|じゃない|ではない|できない|ません|なくて|いない|しない|ない|無い|なく"
    r"|(?<!は)なし"  # measured: 在庫なし / 説明なし, the counterpart of "no" / "without"
    r"|(?<=[あかさたなはまやらわがざだばぱせ])ず(?=に|[、。？！?!,.\s]|$|も|には)"
    r"|(?<=[あかさたなはまやらわがざだばぱ])ぬ(?=[、。？！?!,.\s]|$|まま)"
    r"|(?<=[らかわ])ん(?=[、。？！?!,.\sねよわな]|$)")
_JA_CLAUSE = re.compile(r"[^、。？！?!,.]+[、。？！?!,.]?")

EN_NOT_NEGATION = [r"\bnot only\b", r"\bnot just\b", r"\bno doubt\b", r"\bno problem\b", r"\bnothing but\b"]
# Added by the 2026-11-30 measurement: question tags, the mirror of じゃないですか (rhetorical).
EN_NOT_NEGATION_MEASURED = [
    r"\b\w+n['’]t (?:it|he|she|they|we|you|I|that|there)(?=\s*[?,.!]|\s*$)",
    r"\bdon['’]t you think\b",
]
_EN_MARKER = re.compile(
    r"\b(?:not|never|none|nothing|nobody|nowhere|neither|nor|without|cannot|lack|lacks|lacking|unable|unless)\b"
    r"|\bfail(?:s|ed)? to\b|n['’]t\b|\bno\b(?=\s+[A-Za-z])", re.I)
_EN_CLAUSE = re.compile(r"[^,.;?!]+[,.;?!]?")


def _blank(text: str, patterns) -> str:
    """The text with each excluded phrase replaced by the same number of spaces-free
    placeholders, so positions (and fragments) stay where they were."""
    for p in patterns:
        text = re.sub(p, lambda m: "\0" * len(m.group()), text, flags=re.I)
    return text


def negations(text: str, lang: str) -> list[re.Match]:
    if _base(lang) == "ja":
        t = _blank(text, JA_NOT_NEGATION + JA_NOT_NEGATION_MEASURED)
        return [m for m in _JA_MARKER.finditer(t) if not _after_shika(t, m.start())]
    ms = list(_EN_MARKER.finditer(_blank(text, EN_NOT_NEGATION + EN_NOT_NEGATION_MEASURED)))
    # "neither ... nor" is one negation
    if any(m.group().lower() == "neither" for m in ms):
        first = next(m.start() for m in ms if m.group().lower() == "neither")
        ms = [m for m in ms if not (m.group().lower() == "nor" and m.start() > first)]
    return ms


_SHIKA = re.compile(r"(?<![もた])しか(?![しもた])")  # not もしかすると, たしか, しかし, しかも, 仕方


def _after_shika(t: str, at: int) -> bool:
    """しか … ない in one clause is "only" (一人しか来ない: only one came), like しかない.
    Measured 2026-11-30."""
    start = max(t.rfind(c, 0, at) for c in "、。？！?!,.")
    for m in _SHIKA.finditer(t, start + 1, at):
        if not _JA_MARKER.search(t, m.end(), at):
            return True
    return False


def polarity(text: str, lang: str) -> bool:
    """True = negative: an odd number of negation markers (a double negative is affirmative)."""
    return len(negations(text, lang)) % 2 == 1


def _clause(text: str, at: int, lang: str) -> str:
    pat = _JA_CLAUSE if _base(lang) == "ja" else _EN_CLAUSE
    for m in pat.finditer(text):
        if m.start() <= at < m.end():
            return m.group().strip(" 、。,.;?!？！")
    return text.strip()


# --- formatting ----------------------------------------------------------------------

EN_MAGNITUDE = {1: "tens", 2: "hundreds", 3: "thousands", 4: "tens of thousands", 5: "hundreds of thousands",
                6: "millions", 7: "tens of millions", 8: "hundreds of millions", 9: "billions",
                10: "tens of billions", 11: "hundreds of billions", 12: "trillions", 13: "tens of trillions",
                14: "hundreds of trillions"}
JA_MAGNITUDE = {1: "数十", 2: "数百", 3: "数千", 4: "数万", 5: "数十万", 6: "数百万", 7: "数千万", 8: "数億",
                9: "数十億", 10: "数百億", 11: "数千億", 12: "数兆", 13: "数十兆", 14: "数百兆"}


def _plain(n: float) -> str:
    return str(int(n)) if n == int(n) else f"{n:.6g}"


def fmt_en(n: float) -> str:
    if n == int(n) and 1900 <= n <= 2099:
        return str(int(n))  # a year
    if n == int(n):
        return f"{int(n):,}"
    return f"{n:,.6g}" if n < 1000 else f"{n:,.2f}".rstrip("0").rstrip(".")


def fmt_ja(n: float) -> str:
    """3万 style: 35000 -> 3万5000, 150000000 -> 1億5000万."""
    if n != int(n) or n < 10000:
        return _plain(n) if n < 10000 else f"{n:.6g}"
    n, parts = int(n), []
    for unit, exp in (("兆", 12), ("億", 8), ("万", 4)):
        q, n = divmod(n, 10 ** exp)
        if q:
            parts.append(f"{q}{unit}")
    if n:
        parts.append(str(n))
    return "".join(parts)


def expect_text(v: Value, lang: str) -> str:
    ja = _base(lang) == "ja"
    if v.n is None:
        return (JA_MAGNITUDE if ja else EN_MAGNITUDE).get(v.exp, f"10^{v.exp}")
    return fmt_ja(v.n) if ja else fmt_en(v.n)


# --- the check -----------------------------------------------------------------------


def _base(lang: str) -> str:
    return lang.split("-")[0].lower()


@dataclass(frozen=True)
class Finding:
    kind: str     # number | magnitude | negation
    src: str      # the triggering source fragment
    dst: str      # the translation fragment it was compared with, or ""
    expect: str   # how the source reads in the translation's language

    def fields(self) -> dict:
        return {"kind": self.kind, "src": self.src, "dst": self.dst, "expect": self.expect}

    def note(self) -> str:
        """The line under the row in the saved .md transcript."""
        if self.kind == "negation":
            return f"— check: source is {self.expect}"
        return f"— check: {self.src} → {self.expect}"


def supported(src_lang: str, dst_lang: str) -> bool:
    return {_base(src_lang), _base(dst_lang)} == {"ja", "en"}


def check_row(src: str, dst: str, src_lang: str, dst_lang: str) -> Finding | None:
    """The first mismatch of a row (magnitude, then number, then negation), or None."""
    if not src.strip() or not dst.strip() or not supported(src_lang, dst_lang):
        return None
    f = check_numbers(src, dst, src_lang, dst_lang)
    return f if f is not None else check_negation(src, dst, src_lang, dst_lang)


def check_numbers(src: str, dst: str, src_lang: str, dst_lang: str) -> Finding | None:
    sv = [v for v in read_values(src, src_lang, "src") if not v.weak]
    dv = read_values(dst, dst_lang, "dst")
    strong = [v for v in dv if not v.weak]
    if not sv or not strong:  # a translation with no values ("a few", "many") is not reported
        return None
    missing = [s for s in sv if not any(match(s, d) for d in dv)]
    if not missing:
        return None
    for s in missing:
        for d in strong:
            if hundredfold(s, d):
                return Finding("magnitude", s.frag, d.frag, expect_text(s, dst_lang))
    s = missing[0]
    d = min(strong, key=lambda d: abs(s.exp - d.exp) + (0 if s.n is None or d.n is None
                                                          else abs(math.log10(abs(s.n) + 1) - math.log10(abs(d.n) + 1))))
    return Finding("number", s.frag, d.frag, expect_text(s, dst_lang))


def check_negation(src: str, dst: str, src_lang: str, dst_lang: str) -> Finding | None:
    sn, dn = negations(src, src_lang), negations(dst, dst_lang)
    if len(sn) % 2 == len(dn) % 2:
        return None
    if len(sn) % 2:  # the source is negative, the translation is not
        return Finding("negation", _clause(src, sn[-1].start(), src_lang), "", "negative")
    return Finding("negation", src.strip()[:60], _clause(dst, dn[-1].start(), dst_lang), "affirmative")


class RowChecker:
    """Checks sealed rows of one direction, reporting each row at most once per result."""

    def __init__(self, src_lang: str, dst_lang: str):
        self.src_lang, self.dst_lang = src_lang, dst_lang
        self.reported: dict[int, Finding] = {}
        self.checked = 0

    def __call__(self, row_id: int, src: str, dst: str, echo: bool = False) -> Finding | None:
        if echo or not src.strip() or not dst.strip():
            return None
        self.checked += 1
        f = check_row(src, dst, self.src_lang, self.dst_lang)
        if f is None or self.reported.get(row_id) == f:
            return None
        self.reported[row_id] = f
        return f


def make_checker(src_lang: str, dst_lang: str) -> RowChecker | None:
    """A RowChecker for a direction, or None when its languages are not Japanese and English."""
    return RowChecker(src_lang, dst_lang) if supported(src_lang, dst_lang) else None
