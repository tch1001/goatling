#!/usr/bin/env python3
"""Bound one verification child; never find or stop another Goatling process."""
import subprocess
import sys

process = subprocess.Popen(sys.argv[2:])
try:
    sys.exit(process.wait(timeout=float(sys.argv[1])))
except subprocess.TimeoutExpired:
    print(f"Verification timed out after {sys.argv[1]} seconds (child PID {process.pid}).", file=sys.stderr)
    process.terminate()
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    sys.exit(124)
