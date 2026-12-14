#!/bin/bash
# inspect is read-only and sandbox-safe. refine/install/export require the orchestrator.
# Speech stays on-device; install explicitly permits Apple's model download. No paid APIs.
set -euo pipefail
cd "$(dirname "$0")/.."
GOATLING_BIN="${GOATLING_BIN:-$PWD/${GOATLING_BUILD_DIR:-build-dev}/Goatling.app/Contents/MacOS/Goatling}"
GOATLING_MEDIA=/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media
GOATLING_PHASE4_ROOT="${GOATLING_PHASE4_ROOT:-$GOATLING_MEDIA/user-copy-library}"
GOATLING_PROJECT="${GOATLING_PROJECT:-0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5}"
GOATLING_OUT="${GOATLING_OUT:-$GOATLING_MEDIA/goat-phase4-user-copy.mp4}"
mode="${1:-inspect}"
args=(--root "$GOATLING_PHASE4_ROOT" --project "$GOATLING_PROJECT")
case "$mode" in
    inspect) command=timing-quality; seconds=60 ;;
    composition) command=project-export; args+=(--no-export); seconds=60 ;;
    refine) command=timing-quality; args+=(--refine); seconds=1200 ;;
    install) command=timing-quality; args+=(--refine --install-assets); seconds=1800 ;;
    export) command=project-export; args+=(--out "$GOATLING_OUT" --srt --overwrite); seconds=240 ;;
    *) echo 'Use inspect|composition|refine|install|export' >&2; exit 2 ;;
esac
receipt="$GOATLING_MEDIA/phase4-$mode.json"
python3 tools/with-timeout.py "${GOATLING_PHASE4_TIMEOUT:-$seconds}" "$GOATLING_BIN" --headless "$command" "${args[@]}" > "$receipt"
python3 - "$receipt" "$mode" <<'PY'
import json,sys
v=json.load(open(sys.argv[1]))
assert v['manifestUnchanged'] and v['requests']==0, v
boundary_count=len(v['boundaries'])
summary={k:x for k,x in v.items() if k!='boundaries'}
summary['cutBoundaries']=boundary_count
print(json.dumps(summary,indent=2))
if sys.argv[2] in ('refine','install'):
    assert v['clips'] and all(c['engine']=='apple-speech' for c in v['clips']), 'Speech unavailable; energy fallback retained. See notice. Authorize in the development GUI and/or run install.'
if sys.argv[2]=='composition':
    assert abs(v['expectedDuration']-v['compositionDuration'])<0.001
PY
if [[ "$mode" == export ]]; then
    /opt/homebrew/bin/ffprobe -v error -show_entries format=duration -of json "$GOATLING_OUT" > "$GOATLING_MEDIA/phase4-ffprobe.json"
    python3 - "$receipt" "$GOATLING_MEDIA/phase4-ffprobe.json" <<'PY'
import json,sys
v=json.load(open(sys.argv[1]));actual=float(json.load(open(sys.argv[2]))['format']['duration'])
error=abs(actual-v['expectedDuration'])
print(json.dumps({'expectedDuration':v['expectedDuration'],'ffprobeDuration':actual,'differenceSeconds':error,'within100MS':error<=0.1}))
assert error<=0.1
PY
    test -s "${GOATLING_OUT%.mp4}.srt"
fi
