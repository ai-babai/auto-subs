"""Reproduce the locked QA WAV from the original, public Google FLEURS archives."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import file_digest, sha256
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import wave

root = Path.cwd()
plan = json.loads(Path(__file__).with_name("fleurs-recipe.json").read_text())
ffmpeg, = sys.argv[1:2]
archives = Path(sys.argv[2]) if len(sys.argv) == 3 else root / "public-fleurs"
archives.mkdir(exist_ok=True)
curl = "curl.exe" if sys.platform == "win32" else "curl"


def decode_country(item):
    config, lock = item
    cache = archives / f"{config}.test.tar.gz"
    if not cache.is_file():
        subprocess.run([curl, "-fLsS", "--retry", "2", "--connect-timeout", "15", "--max-time", "1400",
                        "-o", str(cache), lock["archive_url"]], check=True)
    with cache.open("rb") as handle:
        assert file_digest(handle, "sha256").hexdigest() == lock["archive_sha256"], config
    names = {f"{key.split(':')[1]}.wav": key for key in plan["raw_pcm_hashes"] if key.startswith(config + ":")}
    clips = {}
    with tarfile.open(cache, "r|gz") as archive:
        for member in archive:
            name = Path(member.name).name
            if not member.isfile() or name not in names or names[name] in clips:
                continue
            key = names[name]
            payload = archive.extractfile(member).read()
            pcm = subprocess.run([ffmpeg, "-nostdin", "-loglevel", "error", "-threads", "1",
                                  "-filter_threads", "1", "-i", "pipe:0", "-map", "0:a:0",
                                  "-ac", "1", "-ar", "16000", "-f", "s16le", "pipe:1"],
                                 check=True, input=payload, stdout=subprocess.PIPE).stdout
            assert sha256(pcm).hexdigest() == plan["raw_pcm_hashes"][key], key
            clips[key] = pcm
            if len(clips) == len(names):
                break
    assert len(clips) == len(names), config
    return clips


with ThreadPoolExecutor(max_workers=2) as pool:
    clips = {key: pcm for group in pool.map(decode_country, plan["sources"].items()) for key, pcm in group.items()}
masked_path = root / "long-ru-en.wav"
position = 0
with wave.open(str(masked_path), "wb") as wav:
    wav.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
    for key, start, end, left, right in plan["parts"]:
        payload = clips[key][left*2:right*2]
        assert position <= start and len(payload) == 2 * (end-start)
        wav.writeframesraw(bytes((start-position)*2))
        wav.writeframesraw(payload)
        position = end
    wav.writeframesraw(bytes((plan["samples"]-position)*2))
with masked_path.open("rb") as handle:
    actual = file_digest(handle, "sha256").hexdigest()
assert actual == plan["output_sha256"], actual
with wave.open(str(masked_path), "rb") as wav:
    params = wav.getparams()
    pcm_hasher = sha256()
    while chunk := wav.readframes(65536):
        pcm_hasher.update(chunk)
    wav.rewind()
    short_frames = wav.readframes(321760)
short_path = root / "public-short.wav"
with wave.open(str(short_path), "wb") as wav:
    wav.setparams(params)
    wav.writeframes(short_frames)
short_sha256 = sha256(short_path.read_bytes()).hexdigest()
assert short_sha256 == "0da4284e1dcf61f1195fe4e5437a270e3e79cb44f1936a82125cfd34126547cd"
print(json.dumps({
    "input_sha256": actual, "samples": plan["samples"], "seconds": plan["samples"] / 16000,
    "pcm_sha256": pcm_hasher.hexdigest(), "clips": len(clips), "short_sha256": short_sha256,
    "short_seconds": len(short_frames) / 32000,
}))
