#!/usr/bin/env python3
"""Verification only: independently compare a headless receipt with ffprobe."""
import argparse
import json
import math
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument("summary", help="JSON emitted by Goatling --headless e2e")
parser.add_argument("--size", nargs=2, type=int, metavar=("WIDTH", "HEIGHT"))
parser.add_argument("--oriented-size", nargs=2, type=int, metavar=("WIDTH", "HEIGHT"))
parser.add_argument("--codec", choices=["h264", "hevc"])
parser.add_argument("--no-audio", action="store_true")
parser.add_argument("--shorter-than", type=float)
args = parser.parse_args()
with open(args.summary) as file:
    summary = json.load(file)
probe = json.loads(subprocess.check_output([
    "/opt/homebrew/bin/ffprobe", "-v", "error",
    "-show_entries", "format=duration:stream=codec_type,codec_name,width,height:stream_side_data=rotation:stream_tags=rotate",
    "-of", "json", summary["output"]
], text=True))
actual = float(probe["format"]["duration"])
expected = float(summary["expectedDuration"])
difference = abs(actual - expected)
video = next(stream for stream in probe["streams"] if stream["codec_type"] == "video")
has_audio = any(stream["codec_type"] == "audio" for stream in probe["streams"])
size = [video["width"], video["height"]]
rotation = next((data["rotation"] for data in video.get("side_data_list", []) if "rotation" in data), 0)
rotation = float(video.get("tags", {}).get("rotate", rotation))
oriented = size[::-1] if round(rotation) % 180 == 90 else size
checks = [
    math.isfinite(actual), math.isfinite(expected), difference <= 0.1,
    args.size is None or size == args.size,
    args.oriented_size is None or oriented == args.oriented_size,
    args.codec is None or video["codec_name"] == args.codec,
    not args.no_audio or not has_audio,
    args.shorter_than is None or actual < args.shorter_than,
]
result = dict(expectedDuration=expected, ffprobeDuration=actual, difference=difference,
              size=size, orientedSize=oriented, codec=video["codec_name"], hasAudio=has_audio,
              passed=all(checks))
print(json.dumps(result, indent=2))
raise SystemExit(0 if result["passed"] else 1)
