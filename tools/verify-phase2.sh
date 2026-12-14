#!/bin/bash
# Run outside the sandbox. These commands can incur API charges on cache misses.
# They use keys through Goatling itself and never print credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
GOATLING_BIN="${GOATLING_BIN:-$PWD/${GOATLING_BUILD_DIR:-build-dev}/Goatling.app/Contents/MacOS/Goatling}"
GOATLING_SOURCE="${GOATLING_SOURCE:-/Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov}"
GOATLING_MEDIA=/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media
GOATLING_PHASE2_ROOT="${GOATLING_PHASE2_ROOT:-$GOATLING_MEDIA/dev-phase2-library}"
mkdir -p "$GOATLING_MEDIA"
run() { python3 tools/with-timeout.py "${GOATLING_API_TIMEOUT:-1800}" "$GOATLING_BIN" --headless e2e "$GOATLING_SOURCE" --resume --root "$GOATLING_PHASE2_ROOT" --out "$GOATLING_MEDIA/goat-full.mp4" --overwrite --language en "$@"; }
case "${1:-transcribe}" in
    transcribe)
        run --no-llm --no-export > "$GOATLING_MEDIA/phase2-transcribe.json"
        cat "$GOATLING_MEDIA/phase2-transcribe.json"
        python3 - "$GOATLING_MEDIA/phase2-transcribe.json" <<'VERIFY'
import json, sys
receipt = json.load(open(sys.argv[1]))
audit = receipt['assembly']
assert audit, 'Use a fresh GOATLING_PHASE2_ROOT for the assembly regression.'
raw = sum(x['inputWords'] for x in audit)
removed = sum(x['removedWords'] for x in audit)
assert raw - removed == receipt['wordCount'], (raw, removed, receipt['wordCount'])
print(json.dumps({'inputWords': raw, 'removedWords': removed, 'assembledWords': receipt['wordCount'], 'allWordsAccountedFor': True}))
VERIFY
        ;;
    llm)
        run --llm --no-export > "$GOATLING_MEDIA/phase2-llm.json"
        cat "$GOATLING_MEDIA/phase2-llm.json" ;;
    cached)
        run --llm --no-export > "$GOATLING_MEDIA/phase2-cached.json"
        cat "$GOATLING_MEDIA/phase2-cached.json"
        python3 - "$GOATLING_MEDIA/phase2-cached.json" <<'PY'
import json, sys
receipt = json.load(open(sys.argv[1]))
assert sum(receipt['requests'].values()) == 0, receipt['requests']
assert receipt['wordCount'] > 0
print(json.dumps({'zeroNetworkRequests': True, 'wordCount': receipt['wordCount'], 'cacheHits': receipt['cacheHits']}))
PY
        ;;
    export)
        run --llm --srt > "$GOATLING_MEDIA/phase2-export.json"
        cat "$GOATLING_MEDIA/phase2-export.json"
        python3 tools/verify-export.py "$GOATLING_MEDIA/phase2-export.json" --size 1920 1080 --codec h264
        test -s "$GOATLING_MEDIA/goat-full.srt" ;;
    *) echo 'Use transcribe|llm|cached|export' >&2; exit 2 ;;
esac
