"""Verify structure of the generated FLEURS SRT and preserve exact output digests."""
from hashlib import sha256
import json
from pathlib import Path
import re

root = Path("evidence")
pattern = re.compile(r"(\d\d):(\d\d):(\d\d),(\d{3})")


def millis(value):
    hours, minutes, seconds, fraction = map(int, pattern.fullmatch(value).groups())
    return ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction


valid_outputs = True
for name, duration in (("short", 20110), ("long", 1954510)):
    path = root / f"hosted-{name}.srt"
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig").replace("\r\n", "\n")
    entries = text.strip().split("\n\n")
    previous_start = previous_end = 0
    valid = True
    non_overlapping = True
    for index, entry in enumerate(entries, 1):
        number, timing, content = entry.split("\n", 2)
        start, end = map(millis, timing.split(" --> "))
        valid &= str(index) == number and previous_start <= start < end <= duration and bool(content.strip())
        non_overlapping &= previous_end <= start
        previous_start, previous_end = start, end
    result = {
        "source": "359d7d33167e593b1121e73ae7e1297858c48d29",
        "cues": len(entries), "last_cue": entries[-1], "duration_ms": duration,
        "valid_order_and_bounds": valid, "non_overlapping": non_overlapping,
        "last_end_ms": previous_end, "last_end_equals_file_end": previous_end == duration,
        "srt_sha256": sha256(raw).hexdigest(), "normalized_srt_sha256": sha256(text.encode()).hexdigest(),
    }
    (root / f"{name}-srt-evidence.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(result)
    valid_outputs &= valid and (name == "short" or previous_end == duration)

if not valid_outputs:
    raise SystemExit("A native SRT failed timing validation")
