#!/usr/bin/env python3
"""Verification only: compare mixed-export frames to fitted source frames; inspect silent span."""
import argparse
import array
import json
import math
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("summary")
parser.add_argument("sources", nargs="+", help="Source files in exact joined order (--original export)")
args = parser.parse_args()
with open(args.summary) as file:
    summary = json.load(file)
ffmpeg = "/opt/homebrew/bin/ffmpeg"
ffprobe = "/opt/homebrew/bin/ffprobe"

def probe(path):
    return json.loads(subprocess.check_output([
        ffprobe, "-v", "error", "-show_entries", "format=duration:stream=codec_type,width,height",
        "-of", "json", path
    ], text=True))

out_info = probe(summary["output"])
video = next(s for s in out_info["streams"] if s["codec_type"] == "video")
width, height = video["width"], video["height"]

def frame(path, seconds, fit):
    filters = []
    if fit:
        filters.append(f"scale={width}:{height}:force_original_aspect_ratio=decrease")
        filters.append(f"pad={width}:{height}:(ow-iw)/2:(oh-ih)/2:color=black")
    filters.extend(["scale=160:90", "format=gray"])
    data = subprocess.check_output([
        ffmpeg, "-v", "error", "-ss", str(seconds), "-i", path,
        "-frames:v", "1", "-an", "-vf", ",".join(filters), "-f", "rawvideo", "pipe:1"
    ])
    if len(data) != 160 * 90:
        raise RuntimeError(f"Missing decoded frame at {seconds}: {path}")
    return data

offset, results = 0.0, []
for source in args.sources:
    info = probe(source)
    duration = float(info["format"]["duration"])
    point = min(1.0, duration / 2)
    expected = frame(source, point, True)
    actual = frame(summary["output"], offset + point, False)
    difference = sum(abs(a - b) for a, b in zip(expected, actual)) / len(actual)
    result = dict(source=Path(source).name, outputTime=offset + point, grayMeanAbsoluteError=difference,
                  frameMatches=difference <= 8.0)
    if not any(s["codec_type"] == "audio" for s in info["streams"]):
        pcm = subprocess.check_output([
            ffmpeg, "-v", "error", "-ss", str(offset + point), "-i", summary["output"],
            "-t", str(min(1.0, duration - point)), "-vn", "-ar", "16000", "-ac", "1",
            "-f", "f32le", "pipe:1"
        ])
        samples = array.array("f")
        samples.frombytes(pcm)
        if not samples:
            raise RuntimeError("No decoded audio available to inspect the silent span.")
        rms = math.sqrt(sum(x*x for x in samples) / len(samples))
        result["silentSpanRMSDBFS"] = 20 * math.log10(max(1e-12, rms))
        result["silentSpanPass"] = result["silentSpanRMSDBFS"] < -80
    results.append(result)
    offset += duration

passed = all(r["frameMatches"] and r.get("silentSpanPass", True) for r in results)
print(json.dumps(dict(passed=passed, frames=results), indent=2))
raise SystemExit(0 if passed else 1)
