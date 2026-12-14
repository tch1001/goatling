#!/bin/bash
# OUTSIDE the sandbox only. Each invocation targets one child, never the live GUI.
set -euo pipefail
cd "$(dirname "$0")/.."
GOATLING_BIN="${GOATLING_BIN:-$PWD/${GOATLING_BUILD_DIR:-build-dev}/Goatling.app/Contents/MacOS/Goatling}"
GOATLING_SOURCE="/Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov"
GOATLING_MEDIA="/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media"
mkdir -p "$GOATLING_MEDIA"
goatling_run() { python3 tools/with-timeout.py "${GOATLING_EXPORT_TIMEOUT:-240}" "$GOATLING_BIN" "$@"; }
export_movie() {
    local stem="$1"; shift
    goatling_run --headless e2e "$@" --no-transcribe --out "$GOATLING_MEDIA/$stem" --overwrite --root "$GOATLING_MEDIA/dev-${stem%.*}-library" > "$GOATLING_MEDIA/${stem%.*}.json"
    cat "$GOATLING_MEDIA/${stem%.*}.json"
}
primary() {
    export_movie goat-silence.mp4 "$GOATLING_SOURCE"
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-silence.json" --size 1920 1080 --codec h264 --shorter-than 461
}
cancel() {
    local directory
    directory="$(mktemp -d "$GOATLING_MEDIA/cancel-check.XXXXXX")"
    goatling_run --headless cancel-export "$GOATLING_SOURCE" --no-transcribe --cancel-at 0.5 --out "$directory/cancel.mp4" --root "$GOATLING_MEDIA/dev-cancel-library" > "$GOATLING_MEDIA/goat-cancel.json"
    cat "$GOATLING_MEDIA/goat-cancel.json"
    test ! -e "$directory/cancel.mp4"
    test ! -e "$directory/cancel.partial.mp4"
    test ! -e "$directory/cancel.partial.mp4.lock"
    rmdir "$directory"
}
mixed() {
    export_movie goat-mixed.mp4 "$GOATLING_SOURCE" "$GOATLING_MEDIA/720p30.mp4" "$GOATLING_MEDIA/portrait.mov" "$GOATLING_MEDIA/no-audio.mp4" "$GOATLING_MEDIA/hevc.mp4" --original
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-mixed.json" --size 1920 1080 --codec h264
    python3 tools/verify-mixed.py "$GOATLING_MEDIA/goat-mixed.json" "$GOATLING_SOURCE" "$GOATLING_MEDIA/720p30.mp4" "$GOATLING_MEDIA/portrait.mov" "$GOATLING_MEDIA/no-audio.mp4" "$GOATLING_MEDIA/hevc.mp4"
}
hevc() {
    export_movie goat-silence-hevc.mov "$GOATLING_SOURCE" --container mov --preset hevcSource
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-silence-hevc.json" --size 1920 1080 --codec hevc
}
smooth() {
    export_movie goat-smooth.mp4 "$GOATLING_SOURCE" --smooth
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-smooth.json" --size 1920 1080 --codec h264
}
hevc_isolate() {
    export_movie goat-hevc-no-mix.mov "$GOATLING_SOURCE" --container mov --preset hevcSource --without-audio-mix
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-hevc-no-mix.json" --codec hevc
}
scaled() {
    export_movie goat-720.mp4 "$GOATLING_SOURCE" --preset h264720
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-720.json" --size 1280 720 --codec h264
    export_movie goat-1080-preset.mp4 "$GOATLING_MEDIA/720p30.mp4" --original --preset h2641080
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-1080-preset.json" --codec h264
}
odd_media() {
    export_movie goat-no-audio.mp4 "$GOATLING_MEDIA/no-audio.mp4"
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-no-audio.json" --size 1280 720 --no-audio
    export_movie goat-portrait.mp4 "$GOATLING_MEDIA/portrait.mov" --original
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-portrait.json" --oriented-size 720 1280
}
stale() {
    local directory
    directory="$(mktemp -d "$GOATLING_MEDIA/stale-check.XXXXXX")"
    printf 'interrupted movie' > "$directory/retry.partial.mp4"
    printf '{"pid":99999999,"started":0}' > "$directory/retry.partial.mp4.lock"
    printf 'encoder scratch' > "$directory/retry.partial.mp4.sb-old"
    goatling_run --headless e2e "$GOATLING_MEDIA/no-audio.mp4" --no-transcribe --original --out "$directory/retry.mp4" --root "$GOATLING_MEDIA/dev-stale-library" > "$GOATLING_MEDIA/goat-stale.json"
    python3 tools/verify-export.py "$GOATLING_MEDIA/goat-stale.json" --no-audio
    test ! -e "$directory/retry.partial.mp4"
    test ! -e "$directory/retry.partial.mp4.lock"
    test ! -e "$directory/retry.partial.mp4.sb-old"
}
watchdog() {
    local directory
    directory="$(mktemp -d "$GOATLING_MEDIA/watchdog-check.XXXXXX")"
    if goatling_run --headless e2e "$GOATLING_SOURCE" --original --no-transcribe --preset hevcSource --stall-seconds 0.01 --out "$directory/watchdog.mp4" --root "$GOATLING_MEDIA/dev-watchdog-library" > "$GOATLING_MEDIA/goat-watchdog.json" 2> "$GOATLING_MEDIA/goat-watchdog.log"; then
        echo 'Watchdog check unexpectedly finished; use a slower/longer fixture.' >&2; return 1
    fi
    cat "$GOATLING_MEDIA/goat-watchdog.log"
    /usr/bin/grep -q 'Export stalled' "$GOATLING_MEDIA/goat-watchdog.log"
    test -z "$(ls -A "$directory")"
    rmdir "$directory"
    echo '{"watchdog":true,"leftoverFiles":0}'
}
case "${1:-primary}" in
    primary) primary ;; cancel) cancel ;; mixed) mixed ;; hevc) hevc ;; hevc-isolate) hevc_isolate ;; smooth) smooth ;; scaled) scaled ;; odd) odd_media ;;
    stale) stale ;; watchdog) watchdog ;;
    variants) mixed; hevc; scaled; odd_media ;;
    all) primary; cancel; mixed; hevc; scaled; odd_media; stale; watchdog ;;
    *) echo 'Use primary|cancel|mixed|hevc|hevc-isolate|smooth|scaled|odd|stale|watchdog|variants|all' >&2; exit 2 ;;
esac
