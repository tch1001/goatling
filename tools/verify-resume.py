#!/usr/bin/env python3
"""Outside sandbox: kill only this verification child after its first durable Whisper chunk.
Usage: GOATLING_BIN=... python3 tools/verify-resume.py <long-video> <fresh-scratch-root>
This uploads audio and may incur charges. In-flight requests may already be billed.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

source, root = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
if root.exists() and any(root.iterdir()):
    raise SystemExit('Use a fresh scratch root to distinguish newly cached chunks.')
root.mkdir(parents=True, exist_ok=True)
binary = os.environ.get('GOATLING_BIN', str(Path.cwd() / os.environ.get('GOATLING_BUILD_DIR', 'build-dev') / 'Goatling.app/Contents/MacOS/Goatling'))
command = [binary, '--headless', 'e2e', str(source), '--out', str(root / 'unused.mp4'), '--no-export', '--no-llm', '--language', 'en', '--resume', '--root', str(root)]
with (root / 'interrupted.stdout').open('w') as out, (root / 'interrupted.stderr').open('w') as err:
    process = subprocess.Popen(command, stdout=out, stderr=err)
    deadline = time.monotonic() + 1800
    killed = False
    while process.poll() is None and time.monotonic() < deadline:
        cached = list(root.glob('Projects/*/transcripts/*/chunk-*.json'))
        if cached:
            process.kill()  # Exact child PID; never targets the live application.
            process.wait()
            killed = True
            break
        time.sleep(0.01)
    if process.poll() is None:
        process.kill()
        process.wait()
        raise SystemExit('Timed out before a durable chunk; inspect interrupted.stderr.')
    if not killed:
        raise SystemExit(f'Child exited before interruption was observed ({process.returncode}); inspect logs.')
cached = list(root.glob('Projects/*/transcripts/*/chunk-*.json'))
print(json.dumps({'killedOwnChild': True, 'cachedChunks': len(cached), 'root': str(root)}), flush=True)
print('Resuming the exact same command; inspect requests and cacheHits in its JSON:', flush=True)
subprocess.run([sys.executable, str(Path(__file__).with_name('with-timeout.py')), '1800', *command], check=True)
