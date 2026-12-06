#!/usr/bin/env python3
"""Generate synthetic, non-speech audio fixtures. Requires ffmpeg/ffprobe on PATH.

The reference counts are measurements of the CLI decoder, NOT verification of the app adapter.
Run --check to verify the checked-in assets without regenerating or modifying them.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import wave


ROOT = Path(__file__).resolve().parent
RATE = 48000
SAMPLES = 59376  # 1.237 s, deliberately not a codec packet or resampler boundary.
NAMES = ["offline-stereo.wav", "offline-voice.ogg", "offline-aac.m4a", "offline-round.mp4"]


def command(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)


def signal(t):
    if t < 0.20:
        phase = 433 * t + 300 * t * t
    elif t < 0.89:
        phase = 997 * (t - 0.20)
    else:
        u = t - 0.89
        phase = 1543 * u + 250 * u * u
    fade = min(1.0, t / 0.008, (SAMPLES / RATE - t) / 0.008)
    return math.sin(2 * math.pi * phase) * max(0.0, fade)


def inspect(name):
    path = ROOT / name
    pcm = command("ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-ac", "1", "-ar", "16000", "-f", "s16le", "-")
    probe = json.loads(command("ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)))
    return {
        "name": name,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        "bytes": path.stat().st_size,
        "samples16k": len(pcm) // 2,
        "streams": [{k: s[k] for k in ("codec_name", "codec_type", "sample_rate", "channels") if k in s} for s in probe["streams"]],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    manifest_path = ROOT / "offline-fixtures.json"
    if args.check:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for fixture in manifest["fixtures"]:
            actual = inspect(fixture["name"])
            if actual != fixture:
                raise SystemExit(f"Fixture changed or CLI decode differs: {fixture['name']}")
        print(f"Verified {len(manifest['fixtures'])} synthetic assets (CLI only).")
        return

    wav = ROOT / NAMES[0]
    with wave.open(str(wav), "wb") as output:
        output.setparams((2, 2, RATE, SAMPLES, "NONE", "not compressed"))
        output.writeframes(b"".join(struct.pack("<hh", round(0.35 * 32767 * signal(i / RATE)), round(0.15 * 32767 * signal(i / RATE))) for i in range(SAMPLES)))
    for name, codec_args in [
        (NAMES[1], ["-c:a", "libopus", "-b:a", "64k", "-frame_duration", "20"]),
        (NAMES[2], ["-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart"]),
    ]:
        command("ffmpeg", "-v", "error", "-y", "-i", str(wav), "-ac", "1", *codec_args, str(ROOT / name))
    command("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "color=c=0x268cbe:s=64x64:r=25:d=1.237", "-i", str(wav),
            "-map", "0:v:0", "-map", "1:a:0", "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-ac", "1", "-c:a", "aac", "-b:a", "96k", "-movflags", "+faststart", str(ROOT / NAMES[3]))
    manifest = {
        "generator": command("ffmpeg", "-version").decode("utf-8").splitlines()[0],
        "sourceSampleRate": RATE,
        "sourceSamples": SAMPLES,
        "fixtures": [inspect(name) for name in NAMES],
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    for fixture in manifest["fixtures"]:
        print(f"{fixture['name']}: {fixture['bytes']} bytes, {fixture['samples16k']} CLI samples at 16 kHz")


if __name__ == "__main__":
    main()
