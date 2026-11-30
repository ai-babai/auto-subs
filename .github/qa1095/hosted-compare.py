"""Save timing, digest and bounded A/B SRT comparisons, keeping full SRT local to the runner."""
from difflib import SequenceMatcher
from hashlib import sha256
import json
from pathlib import Path
import re

evidence = Path("evidence")
pattern = re.compile(r"(\d\d):(\d\d):(\d\d),(\d{3})")


def millis(value):
    hours, minutes, seconds, fraction = map(int, pattern.fullmatch(value).groups())
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction


def inspect(name, duration):
    raw = (Path("raw") / f"{name}.srt").read_bytes()
    normalized = raw.replace(b"\r\n", b"\n")
    entries = normalized.decode("utf-8-sig").strip().split("\n\n")
    cues = []
    previous_start = previous_end = 0
    valid = non_overlapping = True
    for index, entry in enumerate(entries, 1):
        number, timing, content = entry.split("\n", 2)
        start, end = map(millis, timing.split(" --> "))
        valid &= str(index) == number and previous_start <= start < end <= duration and bool(content.strip())
        non_overlapping &= previous_end <= start
        previous_start, previous_end = start, end
        cues.append((start, end, content))
    result = {
        "cues": len(cues), "last_cue": entries[-1], "duration_ms": duration,
        "valid_order_and_bounds": valid, "non_overlapping": non_overlapping,
        "last_end_ms": previous_end, "last_end_equals_file_end": previous_end == duration,
        "srt_sha256": sha256(raw).hexdigest(), "normalized_srt_sha256": sha256(normalized).hexdigest(),
    }
    return result, cues, normalized


def comparison(left, right, is_long):
    duration = 1954510 if is_long else 20110
    a, ac, ab = inspect(left, duration)
    b, bc, bb = inspect(right, duration)
    matches = SequenceMatcher(None, [v[2] for v in ac], [v[2] for v in bc],
                              autojunk=False).get_matching_blocks()
    shifts = [max(abs(ac[i][0]-bc[j][0]), abs(ac[i][1]-bc[j][1]))
              for i0, j0, count in matches for i, j in zip(range(i0,i0+count),range(j0,j0+count))]
    def words(cues):
        return re.findall(r"[^\W_]+", " ".join(row[2] for row in cues).casefold())
    edits = SequenceMatcher(None, words(ac), words(bc), autojunk=False).get_opcodes()
    result = {
        "baseline": a, "candidate": b, "exact_after_crlf_only": ab == bb,
        "same_last_cue_text_and_timing": ac[-1] == bc[-1],
        "text_aligned_cues": len(shifts), "text_aligned_with_timing_change": sum(s != 0 for s in shifts),
        "max_text_aligned_time_delta_ms": max(shifts, default=0),
        "word_edit_hunks_by_type": {op: sum(tag == op for tag,*_ in edits)
                                    for op in ("insert", "delete", "replace")},
    }
    return result, all(v["valid_order_and_bounds"] and (not is_long or v["last_end_equals_file_end"])
                       for v in (a,b))


short, valid_short = comparison("baseline-short", "candidate-short", False)
long, valid_long = comparison("baseline-long", "candidate-long", True)
summary = {"short_warmup": short, "long": long}
(evidence / "srt-ab.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(json.dumps(summary, ensure_ascii=True))
if not (valid_short and valid_long):
    raise SystemExit("A native SRT failed timing validation")
