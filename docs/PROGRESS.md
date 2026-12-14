# Progress

## Phase 1 status

The user's running build/Goatling.app is the live copy. This work changes source files and build-dev/Goatling.app only. Nothing was promoted, no GUI was launched, and no live process was stopped. Development GUI checks must use a scratch GOATLING_DATA_ROOT until the orchestrator decides to promote.

| Milestone | Implemented | Check and evidence |
|---|---|---|
| M0 | SwiftPM Core/app/tests, Swift 6, bundle, signing fallback, paths/logging | PASS: orchestrator launched the original bundle outside the sandbox and observed the Goatling window. Ad-hoc signing retained; no signing-helper retry. |
| M1 | Library/import, bookmarks/fingerprints, thumbnails, mixed joined composition, reorder, autosave/reopen | Automated PASS: three-clip import/reorder/save/reload state identical; expected and composition 930.966 s. Source probe 461.483 s, 1920×1080/60 fps. GUI boundary playback remains unverified here. |
| M2 | Timestamped energy envelope, silence/cache, CutPlanner/TimelineMap, preview, gap/manual decisions, undo | Orchestrator PASS: 179 silent runs, 76 cuts, 461.483 s original → 231.53 s expected; analysis 0.455 s; build 35.34 ms, toggle 34.47 ms, 500 segments 37.98 ms; persisted=true, undoRedo=true, hasAudioMix=true. Noise floor −49 dBFS, threshold −39 dBFS. |
| M3 | Native export, presets/containers, progress/cancel, preflight, sheet, headless verification | Orchestrator PASS before these fixes: H.264 source MP4 actual 231.5333 s vs expected 231.5333 s, 78 cuts, 23 MB; cancel at 0.53 left no output/partial/lock; no-audio export passed; portrait Original oriented 720×1280 passed. Mixed audio and non-source preset failures led to the fixes below. |

## Phase 1 fixes

- **Build isolation:** GOATLING_BUILD_DIR=build-dev ./build.sh produces build-dev/Goatling.app. The process-stop branch runs only for the default build directory. build-dev and partial/scratch files are ignored. Verification scripts support GOATLING_BUILD_DIR or an explicit GOATLING_BIN.
- **Partial extension:** retained the orchestrator's out.partial.mp4 fix for AVURLAsset's -11828 / -12847 rejection of out.mp4.partial. The orchestrator reported 41/41 tests passing after that fix.
- **Mixed audio:** the orchestrator measured −22.4 dBFS in the nominally silent span of the five-clip export, while frame samples matched. The initial fix added explicit empty track spans and passed metadata tests, but the subsequent orchestrator run still failed decoded RMS. Phase 3 replaces that approach with separate audio tracks and mute windows; its decoded result is pending.
- **HEVC/scaled hang:** reviewed hevc-hang-sample.txt and h264720-hang-sample.txt. Removed waiting for the progress observer at export completion, explicitly throttled observations, and added an independent 60-second no-progress watchdog that cancels the native session. Tests cover monotonic progress deadlines and transaction cancellation cleanup. Native success or native watchdog cleanup is still unverified; the codec-side root cause is not claimed established.
- **Interrupted leftovers:** PID/start metadata plus kernel leases allow abandoned partial/lock/sibling scratch files to be reclaimed automatically. Tests prove stale recovery, exclusive active ownership, preserved existing destination, and cleanup of encoder scratch files on cancellation.
- **Bounded verification:** each native export in verify-m3.sh has a 240-second outer timeout (GOATLING_EXPORT_TIMEOUT overrides it). The helper stops only its own spawned verification child; it never searches for or stops the live GUI. Independent mixed/hevc/scaled/watchdog/stale modes avoid one failure hiding all other results.

## Phase 2 status

Historical handoff results; Phase 3 below records the subsequent orchestrator live results and corrections.

| Milestone | Implemented | Check status |
|---|---|---|
| M4 | Settings and fake-key-tested 0700/0600 KeyStore; HTTP taxonomy, backoff, shared RateGate and upload progress; file-backed multipart; native 16 kHz mono AAC chunk writer; Whisper fields; timestamp/punctuation/hallucination assembly; bounded uploads, per-chunk durable cache, resume, duplicate reuse; artifact-derived stages; word rendering/seek/highlight and per-clip jobs | Fixture PASS. M4 checkpoint: 52/52 tests and development bundle built/signed. Requests assert whisper-1, verbose_json, word+segment timestamp fields and language except Auto. Partial-cache fixture uploads only the missing chunk; 413 splits and caches children. Live AAC alignment, actual Whisper response punctuation/language, click timing and process-kill resume are pending. |
| M5 | Always/contextual fillers, explicit exclusions, longest phrase matching, conservative isolation; stutters, false starts, LCS take groups/last-take policy/45 s cap; source coloring, review actions, whole-cut restore, keep-take, bulk word actions and undo | Fixture PASS. M5 checkpoint: 58/58 tests and runnable development bundle. Required like/so/you know, repeated phrase/allow-list, false start, anaphora, three-take and cap examples pass. Ten real cut auditions remain pending. |
| M6 | Isolated Anthropic request builder, contract headers/models/schema, context-bounded chunks, two-request limiter, fallback/retry/split/refusal handling, per-item validation, >50% demotion, cache, one-step undo application, inspector action/summary, optional auto-run after explicit transcription | Fixture PASS. M6 checkpoint: 64/64 tests and runnable development bundle. Default claude-haiku-5-5 and exact request shape asserted; malformed/context/out-of-range/fenced/max_tokens/fallback/cache tests pass. Live API compatibility and zero-request live rerun remain pending. |
| M7 | SRT on output timeline (paired and standalone); missing-source transcript viewing, Locate/changed-source confirmation and duration/hash validation; orphan cleanup, corruption recovery, read-only project lock; keyboard transport, bounded audition, Settings links, no-speech states; detached planning/detection and stale-progress protection | Fixture/metadata PASS. SRT limits/non-overlap, relink identity/duration, lock contention/stale owner, corruption preservation and orphan cleanup pass. Full GUI, native playback/SRT synchronization, scrolling/memory, hard-kill durability and permission behavior remain pending. |

### Final in-sandbox verification

- ./tools/test.sh: **75 tests passed, 0 failures, 0.387 s** on the final source test run before the release build. All HTTP responses are local URLProtocol fixtures; keys are fake and stored only under test temporary directories.
- GOATLING_BUILD_DIR=build-dev ./build.sh --clean: PASS, release build **70.54 s**, **zero compiler/concurrency warnings**. Two SwiftPM user-cache environment warnings remain (configuration/security directories inaccessible in the sandbox). Ad-hoc codesign verification: valid on disk and designated requirement satisfied.
- Final composition-check: **500 segments, 998 verified ramps**, **43.158 ms cold / 38.708 ms warm**. Expected **230.74149999999548 s**, composition **230.74149833333334 s**, difference <0.000002 s.
- Final five-clip export-check: **493.483 s expected and composed**, **1 audio track**, mixed=true, all four MP4 presets compatible; estimated **44,092,812 bytes**. Actual decoded silence/next-clip audio remains an outside check.
- Final no-audio headless e2e --no-export --resume twice: same project ID, **8.000 s expected**, **0 requests**, **0 words**, exported=false. This verifies CLI persistence/resume without claiming an encoded output.
- Final native no-audio export attempt: AVFoundation **−11800**, underlying **−12122** (sandbox); **zero output/partial/lock/sibling scratch files** afterward. This verifies failure cleanup, not native watchdog/cancellation or successful encoding.
- otool reports **37 system-library references**, no non-system libraries. Read-only timestamp inspection: live executable still **2026-12-06 00:01:34**; development executable **2026-12-06 01:03:46**. No command wrote to build/ or stopped the live process.
- Swift 6 language mode, no third-party dependencies. Source scan finds no API-key literals, ffmpeg invocation or child-process launch. Shell syntax and Python verifier compilation checks pass.
- No network requests were made by this work, and no real key file was read, printed, copied, modified or inspected. No commits/pushes. The live app remains untouched.

### Outside-sandbox media commands

Run from /Users/fish/goatling. These use build-dev and scratch outputs, never the live bundle:

~~~bash
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh primary
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh cancel
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh mixed
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh hevc
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh scaled
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh odd
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh watchdog
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh stale
~~~

- primary writes /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-silence.mp4 and its JSON receipt. ffprobe must match expectedDuration within 0.1 s, H.264 1920×1080, duration <461 s.
- mixed checks each clip's fitted frame sample and requires the no-audio interval below −80 dBFS. Confirm following HEVC audio aligns with its video too.
- hevc/scaled rerun the stalled presets with the 60-second native watchdog and 240-second outer limit. A watchdog failure is an honest bounded failure, not a successful preset check.
- watchdog deliberately uses a tiny stall budget to exercise native cancellation. It requires the “Export stalled” error and an empty output directory. stale seeds an abandoned reservation/partial/scratch file and requires a successful retry and cleanup.
- all runs every mode; each named mode can be run independently. Tests intentionally replace their named scratch exports. No process-name kill is used.

### Outside-sandbox live API commands

These are the first authorized live tests; they can incur charges on cache misses. Goatling itself reads the configured keys or environment overrides. Do not print keys or copy them into scratch directories. No API verification has been claimed passed here.

~~~bash
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh transcribe
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh llm
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh cached
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh export
~~~

The shared root is scratchpad/goatling-media/dev-phase2-library. Receipts report projectID, wordCount, languageSent (or “none (no requests)”), requests by host, cacheHits by service, cutsBySource (effective token counts), cutCount (merged removed intervals), llmWarnings, expectedDuration and actualDuration. The cached mode asserts zero HTTP requests and a nonempty transcript. Export writes goat-full.mp4 plus goat-full.srt and runs the duration comparator. Review llmWarnings even when the command succeeds: local edits survive a Claude failure.

Equivalent direct command, for custom language/model or separate fixtures:

~~~bash
build-dev/Goatling.app/Contents/MacOS/Goatling --headless e2e \
  /Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-phase2-library \
  --resume --language en --model claude-haiku-5-5 --llm --srt --overwrite \
  --out /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-full.mp4
~~~

For a real hard-kill/resume check, create a verification-only long source outside the repo, then use the helper. It kills only the child it launches after the first durable chunk, then resumes the same command. Completed cached chunks must be reused; requests already in flight at interruption may have been billed before a response could be saved.

~~~bash
/opt/homebrew/bin/ffmpeg -y -stream_loop 2 \
  -i /Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov \
  -c copy /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/long-resume.mov
GOATLING_BUILD_DIR=build-dev python3 tools/verify-resume.py \
  /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/long-resume.mov \
  /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-resume-new-library
~~~

Use a fresh root for each interruption test. Do not use the live user library.

### Needs GUI verification

The orchestrator can launch an isolated development GUI with the locally verified open --env option:

~~~bash
open -n --env GOATLING_DATA_ROOT=/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-gui-library build-dev/Goatling.app
~~~

This isolated library has no configured keys. Network tests above can run separately. Quit only the development window normally when finished; never use a process-name kill while the live app is running.

- **M1:** import source twice plus 720p30; inspect thumbnails, reorder, play across boundaries, quit/relaunch the isolated copy and compare order/name/last project. Test drag/drop, autosave indication, rename, delete confirmation/Trash and Reveal in Finder.
- **M2:** listen at cleaned cut points 1.10, 10.80, 14.78, 20.32 and 24.62 s, plus newly reported cut points. Verify no clicks or clipped syllables. Gap edits/style update immediately, preview within ~0.2 s (under 0.3 s), preserving source position and rate.
- **M2/M5:** test range selection, X/Delete cut, K/Return restore, context Restore whole cut, Cut every matching word, Never filler and Keep this take. Option-click kept tokens toggles; option-click cut tokens auditions in Original and returns. Undo/redo three edits including clip order and a retake group. Confirm manual choices survive detector reruns and the threshold-reset warning matches behavior.
- **M3:** export sheet/File Export, preset compatibility, MP4/MOV extensions, replacement prompt, Original preview still exporting Cleaned, responsive progress, native cancel and quit-during-export cleanup, existing-output preservation, disk warning choices and Reveal in Finder. Inspect real capacity outside the sandbox (sandbox reported zero).
- **M3/mixed:** correct letterboxing/portrait rotation, silent missing-audio span, following audio alignment, QuickTime A/V sync at start/middle/end for H.264 and HEVC, 720p/1080p results. HDR/tone mapping remains unverified with SDR fixtures.
- **M4:** Settings save/close/reopen, secure fields/Test/clear (using appropriate test credentials), explicit language/default English and Auto warning, project language override, Add-key error linking to Settings, per-clip progress/cancel/retry/Continue. Confirm actual transcript English, first word highlights in sync, and ten random word clicks are within ~0.1 s. Inspect first real Whisper response punctuation through the orchestrator's approved debugging workflow; app logs only counts/form metadata, never response bodies.
- **M4/resume:** use the helper above; reopening a partially completed isolated project must show Continue with cached chunk count. Re-import the same file and verify transcript reuse with no Whisper upload. Relaunch must not start any paid request.
- **M5:** audition ten filler/retake cuts; “I like it” and real connective “so” stay kept, contextual flags are reviewable, last take stays kept. Inspect group controls, source colors and review dismiss/cut actions.
- **M6:** live Analyze with Claude, visible cut/review/warning summary, low-confidence and >50% results not applied automatically, cache rerun with zero requests, one-step undo, local detection retained on provider failure. Verify configured model/version/schema against the actual API.
- **M7/SRT:** standalone and paired subtitle export, kept words only, timing synchronized at start/middle/end, no overlapping cues, appropriate sentence/pause/clip breaks.
- **M7/media:** rename a source and reopen via bookmark; move only a disposable fixture out of reach, observe Missing, keep transcript editable, preview skip, export blocked. Locate identical content silently; different content warns and must be within 0.1 s. Modified-source Ignore/Re-transcribe refreshes metadata and decisions appropriately. Recheck on app activation.
- **M7/durability:** in an isolated disposable project, corrupt manifest and verify .bak recovery; corrupt it and remove .bak to recover from transcript headers with quarantine; schema 99 refusal leaves bytes unchanged. Open the same isolated project twice and verify the second instance is read-only. Force-quit only the isolated child one second after a toggle and check clean recovery.
- **M7/polish:** Space/J/L/O/Up/Down transport in transcript focus, no-speech/no-audio/everything-cut states, error banners, slow/offline/401/403 retry behavior, 100 toggles with stable memory, smooth scrolling for >2,000 words, and preview rebuild timing with all detectors enabled.

### Remaining limits

At the Phase 2 handoff, native media decode/encode and GUI observation were blocked by this seatbelt; the later orchestrator results in Phase 3 supersede the live checks listed here. Anthropic wire compatibility, Whisper AAC/timestamp behavior, HEVC/scaling success, native watchdog cleanup and the GUI checklist are outstanding. Ad-hoc signing and possible TCC re-consent remain. The isolated inspector uses one scrolling form rather than three tabs. See DEVIATIONS.md for measured exceptions and implementation choices.

## Phase 3

### Orchestrator results received (outside sandbox, before these fixes)

These results supersede the earlier Phase 2 handoff's pending live checks; they do not verify the new Phase 3 binary.

| Check | Reported result |
|---|---|
| Transcribe | PASS — 1 OpenAI request, `languageSent: en`, English transcript, 73 cuts, expected 196.75 s. Subsequent audit identified the assembler's missing-word bug. |
| Claude | PASS wire/API check — 1 Anthropic request; structured-output request accepted; no warnings; +100 reported LLM cuts; expected 157.48 s. Cross-source retake reconciliation needed correction. |
| Cached | PASS — 0 requests; transcript and LLM cache hits. |
| LLM export + SRT | PASS — actual 157.4833 s vs expected 157.4833 s; sensible SRT cues. |
| Scaled presets / odd media | PASS — 720p output 231.53 s, 1080 preset and odd media passed. |
| Stale partial / watchdog | PASS — stale cleanup succeeded; stalled export failed cleanly with 0 leftovers. |
| HEVC | FAIL — still stalled; watchdog cancelled cleanly after 60 s with “Export stalled…”. |
| Mixed join | FAIL — no-audio span still measured −22.36 dBFS. Previous metadata-only checks were insufficient. |

### Implemented

- **Assembler:** preserves real words with tied/zero timestamps and words over quiet interior audio; conservative audited hallucinated tails; explicit overlap dedupe; persisted assembly-v2 counts. Synthetic regression tests cover tied words, quiet interiors/tails, overlap duplicates and the accounting invariant. `assembly-check` reuses the actual Core assembler read-only without keys, writes, decoding or requests. Existing projects offer an explicit offline cached rebuild with backups and a word-decision reset confirmation.
- **Retakes:** reconcile automatic sources to retain a final complete local take; demote an entire LLM range that would cut it. Exact proof/200/200,000 fixture passes, including a planner regression preventing silence extension/frame rounding from cutting into the protected words. Manual overrides remain authoritative. Short reordered restarts with ellipsis/pause are detected conservatively; completed anaphora stays kept. AI category suppression is reversible and preserves manual decisions.
- **Mixed audio:** separate audio track per audible clip, explicit before/after mute windows, source/target alignment checks for every clip. The five-clip native composition test verifies all tracks are muted during 477.483–485.483 s. Encoded silence is **pending**, not claimed fixed from metadata alone.
- **HEVC:** hidden from UI, retained in Core/CLI. Existing watchdog/cleanup retained; added bounded `hevc-isolate` export without the audio mix. Actual HEVC success is **unresolved**.
- **UI:** dark rounded transcript/video/Cut panels, project switcher menu, collapsible inspector and larger-player toggle; 17 pt TextKit prose with timestamped paragraphs, search, font/view options, amber strike-through cuts, attachment pause pills and purple current-word underline. Placeholder cards replace every “speech X–Y” span. Word/pill toggles, range selection, Cut/Restore/Restore whole retake, review list, category switches/counts, model picker/status, undoable confirmed Restore all, More controls, waveform/cut ticks/playhead/scrubbing, transport/speed cycle and draggable thumbnail clip drawer are implemented. Autosave, relink, settings, export sheet/⌘E and undo/redo are retained. No upsell UI.
- **Pause shortening / smoothing:** target duration including 0, with frame quantization and manual keeps; default-off three-frame video dissolve and audio crossfade use a common preview/export builder. The timeline and SRT map account for the overlap. Native composition tests verify both opacity and audio ramps.
- **Isolation:** all builds use build-dev and ad-hoc signing; GUI supports `--root` and `--open-project`. The live build/ bundle and running process were not touched. No GUI launch, network requests, real-key inspection, dependency, media copy into the repo, commit or push.

### Verification performed in the sandbox

- `./tools/test.sh`: **89 tests passed, 0 failures, 0.181 s**. Fake keys and mocked URLProtocol HTTP only. Added regressions cover each requested bug, offline legacy reassembly, target pauses, crossfade mapping and native video/audio instructions.
- Read-only release `assembly-check` on project **267D5CB0-154D-48A7-B3CD-AA86B9093863**: **642 input → 635 assembled; 7 hallucinated-tail removals, 0 overlap duplicates, 112 timestamp repair operations; allWordsAccountedFor=true; positiveTimings=true; previousWords=585**. The original cached files were unchanged. The 7 removed entries lie in the final silent run and have high segment no-speech probabilities; this is not an unexplained 7-word loss.
- Release `composition-check`: **500 segments, 998 queried de-click ramps; 39.600 ms cold / 39.468 ms warm; expected 230.74149999999548 s, composition 230.74149833333334 s**. Native metadata checks require no decoder.
- Native smooth fixture: two kept 2 s spans become **3.9 s** with a **0.1 s** overlap; two video layers with 0→1 incoming opacity and two audio ramps (0→1 and 1→0) verified.
- Final `GOATLING_BUILD_DIR=build-dev ./build.sh`: **PASS, release build 44.38 s**, **zero compiler/concurrency warnings**. The two existing SwiftPM environment cache warnings remain (sandbox-inaccessible configuration/security directories). Ad-hoc `codesign --verify --verbose=1 build-dev/Goatling.app`: **valid on disk; designated requirement satisfied**. Final bundled headless selftest reports Swift language mode 6. Shell syntax and Python verifier compilation pass. No ffmpeg invocation in app sources; all **37** linked-library references are system libraries.

### Exact outside-sandbox commands

Run from `/Users/fish/goatling`. Each media export has a 240 s outer timeout and the native 60 s stall watchdog; only the launched child can be stopped by the helper. These replace named scratch outputs, never the live app.

```bash
cd /Users/fish/goatling
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh mixed
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh hevc
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh hevc-isolate
GOATLING_BUILD_DIR=build-dev ./tools/verify-m3.sh smooth
```

- `mixed` checks fitted frames, ffprobe duration and a no-audio RMS below **−80 dBFS**, and writes `goat-mixed.mp4/json` in the media scratch directory. Listen for the following clip's correct audio alignment as well.
- `hevc` reruns the normal HEVC path; `hevc-isolate` writes `goat-hevc-no-mix.mov` with the audio mix omitted. If both stall, leave HEVC hidden. A clean watchdog failure is still a failed HEVC encode.
- `smooth` writes `goat-smooth.mp4/json`; ffprobe must match its overlap-adjusted expectedDuration within 0.1 s. Listen/watch transition boundaries; compare preview against export. It performs no transcription.

Fresh-root transcription (normally **one Whisper request** for this fixture; no Claude call). The helper now asserts raw-minus-audited-removals equals assembled word count. The provider may return different raw words on a fresh request, so 635 is the cached-fixture measurement, not a hard-coded fresh-response target.

```bash
GOATLING_PHASE3_ROOT="$(mktemp -d /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-phase3-fresh.XXXXXX)"
GOATLING_PHASE2_ROOT="$GOATLING_PHASE3_ROOT" GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh transcribe
```

Optional follow-up on that same fresh root: `GOATLING_PHASE2_ROOT="$GOATLING_PHASE3_ROOT" GOATLING_BUILD_DIR=build-dev ./tools/verify-phase2.sh llm`, then `cached`, then `export`. The first can cost one Anthropic request; cached must report zero requests. Inspect retake flags and new SRT timing. Do not compare its duration to the old 157.4833 s, since recovered words and reconciliation change the edit.

Read-only accounting check (no network or key access):

```bash
build-dev/Goatling.app/Contents/MacOS/Goatling --headless assembly-check \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-phase2-library \
  --project 267D5CB0-154D-48A7-B3CD-AA86B9093863
```

Exact isolated GUI launch against the requested existing scratch project:

```bash
open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-phase2-library \
  --open-project 267D5CB0-154D-48A7-B3CD-AA86B9093863
```

This GUI has isolated settings/keys. It displays the existing 585-word artifact until the **Earlier transcript · rebuild cached words** action is confirmed. That action restores 635 cached words without any key/API request, backs up prior transcript/edits, and clears word decisions/AI suggestions before local redetection. For screenshots of the existing analyzed edit, capture them before rebuilding. To inspect a fresh paid result instead, use the fresh root above and projectID from `phase2-transcribe.json` in the same launch command. Quit only the development window normally; never pkill Goatling.

### Needs GUI verification

No screenshot or GUI interaction was possible in this sandbox. These checks remain explicitly open:

1. At approximately 1440×900 and the 1100×700 minimum, verify transcript/video/inspector proportions, readable 17 pt text, rounded dark panels, header controls, no clipped inspector rows, no permanent project sidebar and no upsell content. Collapse/reopen Cut; Expand/Collapse video; verify aspect-fit and Frame canvas dimensions, including portrait.
2. In the existing scratch project, capture the analyzed layout, then confirm **Rebuild cached words**. Confirm 635 words/7 audited removals, previous artifacts backed up, no HTTP requests, old word/AI edits cleared and no stale-index undo entry. Canceling the confirmation must change nothing.
3. Search for a real word and confirm match highlighting/scrolling; change font size; toggle Show cuts/Show pauses. Check recovered words with interpolated timings as well as paragraph timestamps near sentence/long-pause/~20 s boundaries, amber strikethrough words and rounded pause attachments; cleaned-text mode omits cut words/pills.
4. Click ten kept words and check seek timing (about 0.1 s); current word must underline purple during playback without relayout/scroll jitter. Click a cut word and a kept/cut pill to toggle overrides. Option-click a cut word must audition and return. Drag/shift-select words/pills; X/Delete cuts, K/Return restores; context Cut/Restore/Restore whole retake work.
5. Retake proof/200/200,000 example: earlier take cut, complete later take survives automatic local+LLM decisions; conflicting LLM range is a review flag. Check the short reordered restart. Category off restores its automatic cuts, manual overrides still win. Review rows jump/toggle and the active badge/counts update. Test Restore all confirmation, then undo/redo it as one edit.
6. Select pause targets 0, 0.25 and 0.5 s; inspect pill original→retained labels and listen to the resulting pacing (within frame-grid rounding). Manual-kept pauses stay intact. Threshold changes warn about clearing gap identities; ordinary target/padding edits preserve overrides.
7. Toggle Smooth jump cuts; verify a short dissolve and audible crossfade in both preview and H.264 export, matching duration, no black/flash/echo/clipped syllables, and SRT alignment at transitions. Confirm turning it off restores the original duration. Test many cuts for responsiveness/memory.
8. Transport: Space/play/pause, −5 s, J/L/O/Up/Down, current/total times, speed cycle 1/1.25/1.5/2/0.75, waveform and amber ticks, click/drag scrubbing including start/end. After editing during playback, source position/rate should be preserved; target update under 0.3 s.
9. Timeline drawer: add multiple clips, thumbnails, drag reorder, remove/undo, duplicate import with cached transcript reuse, missing/changed badges and Locate. Verify continuous joins, portrait orientation and silence in the no-audio clip; following audio remains aligned. Test enough clips to require horizontal scrolling.
10. Project menu: New, Open recent, Rename, Delete-to-Trash confirmation, Reveal; autosave indication, switch/quit/relaunch persistence. Confirm scratch project/settings only and no paid request on reopen. Export toolbar/⌘E, Settings/⌘, and undo/redo remain functional. An untranscribed clip shows a Transcribe/progress card (never synthetic speech spans), and missing-key errors link to Settings.
11. Auto-cut AI disclosure: model selection persists, explicit Analyze displays progress/summary; protected ranges are counted as review flags. Review low-confidence items, dismiss a flag, undo AI application. Live model verification beyond the already accepted default Haiku request remains outside-only.
12. Export sheet: HEVC absent, H.264 source/720p/1080 and MP4/MOV still available as compatible; native progress/cancel/cleanup, QuickTime A/V sync at start/middle/end, subtitle timing and Reveal. Rerun prior failure/relink/recovery/multi-chunk-resume checks from Phase 2 where not covered by the orchestrator's reported results.

### Remaining gaps

- Mixed decoded audio and the new smoothing path require the commands above; metadata/instruction checks are not proof of audible correctness.
- HEVC still lacks a demonstrated successful encode and is hidden. The audio-mix isolation command is a diagnostic, not a claimed repair.
- GUI appearance, interaction/accessibility, timing, scrolling, playback sound and large-transcript performance have not been observed. Multi-chunk process-kill resume was fixture-tested earlier but has no new live result.
- Ad-hoc signing remains as requested. Existing indexed transcripts require explicit rebuild/re-transcription; no silent migration of user edits occurs.

## Phase 4

This section supersedes Phase 3's layout/keyboard/GUI checklist. Development output remains **build-dev only**; the user's running `build/Goatling.app` was not touched or stopped. No network or real-key access, production-library reads/writes, GUI launch, media copies into the repository, commits or pushes occurred.

### Implemented

1. **Word timing / duplicated-onset bug:** added macOS 26 on-device SpeechAnalyzer + SpeechTranscriber, `.audioTimeRange`, authorization usage text, AssetInventory installation action, preferred-format native PCM preparation, normalized-token LCS, voiced-envelope interpolation and a per-clip version/hash cache. Whisper text and stable indices stay unchanged. Installed/authorized Speech runs automatically on open and after transcription; explicit Timing actions request permission or install a model. Errors use the energy fallback and display a notice. All cut edges now protect kept refined words, including after frame rounding, with a ±150 ms low-energy search where a gap exists. Manual timing overrides take priority throughout preview, CutPlanner, export and SRT.
2. **Primary waveform editor:** full-width, initially 210 px, drag-resizable 150–360 px. Pinch/Command-scroll, +/−, logarithmic zoom slider, Fit/Focus and horizontal pan. Source time axis, live playhead/current-word underline, high-zoom word labels/handles, category legend/colors, actual removed-range hatching, hover/selection linkage, later-take hover tooltip and jump link. Shared adjacent edges move both words; pause-facing edges move one. Each drag is one undoable edit; selected timing reset is undoable. Live audio during dragging is not implemented; Play selection auditions afterward.
3. **Selection:** clicking words or pause tags never changes cut decisions. Text drag and waveform range selection share word/gap IDs; interior pauses join the selection even when their tags are hidden. Text selection focuses the waveform. Floating Cut/Restore/Play/Focus bars appear over both surfaces; mixed selections show both decisions. Context actions preserve the whole current selection. X/Delete cuts, **Shift-K restores**; Return is reserved for script formatting.
4. **Script:** Hide cut in the header omits cut words and removed pause tags. Native TextKit keeps flowing prose, search, timestamps, font/pause options and playback highlighting. Layout accepts only spaces/newlines, including within words; other typing/paste beeps. Option-click/arrow keys position a caret; Return inserts, Backspace removes whitespace/merges paragraphs. Custom whitespace is anchored to immutable word/grapheme positions and persists independently of text/timing/cuts. Reset layout and formatting are undoable. Custom paragraph whitespace attached to hidden words remains visible before the next kept word.
5. **Identity and tidy-up:** video top-left (~40%), script top-right (~60%), hero waveform below, toolbar project switcher/Rules/Export. No permanent inspector or Review cuts tab. Warm charcoal/cream, sage primary controls, ochre fillers/slate pauses/coral retakes/teal speech, square tags and category strikethrough/hatching; follows light/dark system appearance. Key links only appear for a missing relevant key. Autosave, undo/redo, clip drawer/reorder/import/relink, export/⌘E and Settings/⌘, remain.
6. **Safe persistence:** explicit project schema **1→2** migration adds timing/layout dictionaries while retaining every token state. Read-only inspect migrates in memory. First actual save backs up original bytes as `project.v1.json`, then writes atomically. No source transcript is rewritten by timing or layout edits. The supplied copy remains schema 1 and byte-identical after checks.
7. **Verification commands:** `timing-quality` reports per-clip engine/cache status, moved words, collapsed words/runs, stretched words, manual counts, planned duration and source/output boundary positions. `project-export` exports that exact saved edit, optionally SRT, with zero paid requests and no manifest save. `--no-export` checks native composition only. `tools/verify-phase4.sh` wraps these with per-child timeouts, retains JSON receipts and compares exported ffprobe duration. Existing `e2e` also resolves cached/fallback timing before composition.

### Verification performed

- `./tools/test.sh`: **103 tests passed, 0 failures, 0.189 s** (14 Phase 4 tests beyond the previous 89). Synthetic cases cover shifted B/C onsets, collapsed runs, overstretched words, unmatched anchors, overlapping ASR timings, frame rounding, 150 ms snapping, manual shared/lone edges, cut/SRT propagation, timing cache invalidation, whitespace layout/undo/roundtrip, interior-pause selection, exact v1 backup and all 211 overrides. Fake keys and URLProtocol fixtures only.
- The actual copy was read in place, without copying its speech text into the repository. Pure migration asserts exact token-state equality and **211 manual overrides**. Both read-only headless commands report **635 words, 211 overrides, manifestUnchanged=true, requests=0**.
- Energy-only report (no native Speech attempted): **93 words moved >100 ms; collapsed words 27→13; collapsed runs 17→5; stretched words (>1 s) 22→12; alignedWords=0; cacheHit=false**. These are diagnostic counts, **not** evidence that phonetic timing is correct. The 13 remaining short words particularly need native alignment/manual review.
- Native composition on that copy: **135.53333333333313 s expected vs 135.533320 s composition**, difference **0.00001333333313 s**, **57 interior output boundaries**. No decoded audio or encoded output was produced here. Actual duration after native alignment will change; compare against that run's JSON, not this fallback duration.
- Final `GOATLING_BUILD_DIR=build-dev ./build.sh`: **PASS, release 60.34 s**. `codesign --verify --verbose=1 build-dev/Goatling.app`: **valid on disk; designated requirement satisfied**. **Zero compiler/concurrency warnings**; SwiftPM prints its two pre-existing sandbox cache-directory warnings. `bash -n` passed for build/test/Phase 4 helpers; both `verify-phase4.sh inspect` and `composition` passed against the release bundle. The final test run also used a temporary full library root.
- Supplied-copy manifest remains **schema 1**, with **no `project.v1.json` created** by these checks. SHA-256 after verification: `f03bb7d6a616eccedb0ead57b9ea5a77f4876bff03c753645cb54403825fb81d`. The CLI compares bytes before/after each operation; the migration test compares every token state, not only counts.

### Outside-sandbox commands

Run from `/Users/fish/goatling`. All commands use the isolated copy. Timing/export commands use **no OpenAI or Anthropic key/API** and never save the project manifest. Close the **development** project window normally before CLI checks so its background refinement/autosave cannot race the report. Do not stop the live app by process name.

```bash
cd /Users/fish/goatling
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh inspect
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh refine
```

`refine` has a 1200 s child timeout. Allow Speech Recognition if prompted. It writes only the derived timing cache. Its check fails explicitly if any clip falls back instead of returning `engine: apple-speech`; read the notice. If a model is missing, explicitly permit Apple's download with:

```bash
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh install
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh refine
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh composition
GOATLING_BUILD_DIR=build-dev ./tools/verify-phase4.sh export
```

The second successful refine should report `cacheHit: true`. Installation timeout is 1800 s; export is 240 s with the native 60 s stall watchdog. Export writes `/private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-phase4-user-copy.mp4` plus `.srt`; the script prints expected/ffprobe duration and asserts ≤0.1 s difference. Results are `phase4-{inspect,refine,install,composition,export}.json`; full receipts include sourceResume/outputResume for every interior edit. `GOATLING_BIN`, `GOATLING_PHASE4_ROOT`, `GOATLING_PROJECT`, `GOATLING_OUT`, and `GOATLING_PHASE4_TIMEOUT` override defaults.

Direct diagnostic command (add `--refine --force` only to recompute native alignment):

```bash
build-dev/Goatling.app/Contents/MacOS/Goatling --headless timing-quality \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5
```

Listen in QuickTime, using `phase4-export.json` to locate edit transitions near the original 9–16 s, 72 s, 92 s and 144 s regions:

```bash
open -a 'QuickTime Player' /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-phase4-user-copy.mp4
```

Confirm no duplicated next-word onset, clipped kept syllable, unexpected restored cut or A/V drift, and compare SRT to speech. If Speech cannot authorize from the headless executable, use the isolated GUI's **Timing → Refine word timing on this Mac**, then close that dev window and rerun the report/export.

Exact GUI launches (orchestrator only; neither touches the live library):

```bash
open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --open-project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5

open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/dev-phase3-fresh.Rk7sY7 \
  --open-project EE7F0D14-6E9E-4107-8C8A-60ECA0B82F34
```

Open one dev window at a time and quit it normally before switching roots. The second root/project was verified present on disk. GUI editing intentionally autosaves/migrates its scratch library; the untouched live app/library remains outside this workflow. Do **not** use re-transcription/reassembly to test this timing fix: those explicit destructive actions replace word identities and clear word decisions after confirmation.

### Needs GUI verification

No GUI pixels, native Speech output, audio playback or encode was observed in this sandbox. The following checks remain open:

1. **Layout/identity:** screenshot both dark and light system appearances at 1440×900 and minimum 1080×760. Video left/script right, full-width waveform, readable cream/ink text, distinct category colors, square pause tags, hatching visible, sage playhead. No clipped toolbar/legend/action bars, no old Review cuts/Auto-cut tabs, purple/amber style or permanent right inspector. Enlarge/Show script preserves player aspect fit.
2. **Speech path:** Timing → Refine prompts as needed; deny permission and verify a useful fallback notice without losing words/edits. Grant permission, explicitly install a missing model, watch progress, then confirm native report/cache hit on reopen. The known compressed 144 s word run and stretched early words should align with audible syllables. Verify project word count remains 635 and original 211 manual entries remain unchanged (new test edits can increase the count).
3. **Selection-only clicks:** click kept words, cut words, kept pause tags and shortened pause tags; each selects/seeks without changing decisions or duration. Drag text, Shift-select, and drag waveform ranges; matching words/spans highlight and text selection brings the waveform into view. Hover links both surfaces. Check later-take tooltip and jump link.
4. **Selection actions:** all-kept selection offers Cut, all-cut offers Restore, mixed offers both. Bars float near selected text/waveform and stay reachable while scrolling. Right-click outside the selection still acts on the entire existing selection. X/Delete cut, Shift-K restores, including interior pause runs hidden from the transcript. Undo/redo each operation; Restore whole retake is one operation. Play selection includes selected source cuts and returns to the prior preview mode.
5. **Waveform navigation:** pinch, ⌘-scroll, +/− buttons/keys, slider, Fit and Focus at start/middle/end; horizontal and vertical wheel pan without moving outside source bounds. Drag divider from 150 to 360 px. Labels/trim handles appear at close zoom. Source ruler/playhead maps correctly while transport shows cleaned time; shortened pauses hatch only removed audio, keeping the target-duration part visible.
6. **Manual trims:** at close zoom drag a shared boundary and confirm both adjacent endpoints move; drag an edge next to a pause and only that word moves. Endpoints cannot cross neighbors. A full drag creates one undo step. Reset selected timing, undo it, switch project/relaunch and confirm overrides persist; compare preview, exported boundaries and SRT. Original cached transcript bytes must remain unchanged. Listen to repeated manual A/B/C/D-style cuts for onset duplication.
7. **Script formatting:** Option-click/arrow to a boundary or inside a word, insert spaces/newlines, delete whitespace/newlines to merge paragraphs; timestamps follow new paragraphs. Non-whitespace typing/paste beeps without changing words; Return does not restore a cut. Space formats text; Option-Space toggles playback in script focus; Space toggles playback in waveform focus. Undo/redo and Reset layout, reopen, and compare saved layout with Hide cut both on/off. Hide cut also hides removed pause tags; custom paragraph breaks anchored to hidden words remain.
8. **Rules and regressions:** toolbar Rules opens live counts and all existing switches, pause targets/padding, Claude/model, smoothing and More. Restore all asks once and is undoable. Manual choices survive category toggles. Missing-key links appear only when the respective key is absent; do not add/copy real keys to these scratch libraries for timing checks. Settings/⌘, and Export/⌘E work.
9. **Persistence/library:** first dev save creates an exact `project.v1.json` backup; new manifest is version 2 with all 211 prior manual states retained. Autosave/switch/close/reopen retains layout and timing. Project New/Rename/Delete-to-Trash and clip drawer add/reorder/remove/undo/relink still work. Check original live app continues running independently.
10. **Perceptual/export:** native refined preview and H.264 export agree on duration and cut timing; no repeated onset, clipped next word or audio drift at beginning/middle/end; SRT follows manual trims. Smooth on/off remains consistent. Previous unresolved HEVC/mixed-media acoustic checks from Phase 3 are not newly claimed passed here.

### Remaining limits

- Native Speech/model installation/authorization, its alignment quality, audible correctness and export are outside-sandbox gates. Energy interpolation alone cannot infer phonemes; the remaining collapsed-word count is explicitly reported, not hidden.
- GUI interaction, rendering, large-transcript responsiveness and screen-reader behavior require the checklist above. Manual edge dragging has no continuous audio scrub; Play selection provides audition.
- HEVC remains hidden pending a successful outside encode. No new mixed-audio result was supplied this round. Ad-hoc signing remains as instructed.

## Phase 5 — editor UX

### Implemented

- **One effective partition:** words, energy pauses and untranscribed holes cover the entire clip without overlap. Speech reservations retain stable word indices and a 60 ms minimum where physically possible. Waveform blocks, script tags, selections, cut planning and SRT use this partition. Slate-blue `Ⅱ` pause bands and grey `≈` bands have their own flat shape; speech retains the waveform/text treatment and the sage/cream palette.
- **Inspectable walls:** live floating labels name both neighbours, their three-decimal durations and source timecode with milliseconds. Hollow single-edge grips and filled shared grips have separate vertical hit bands when they coalesce. Drag a hollow grip or Option-drag a filled grip to open a hole; shared dragging moves both sides. Constraints keep speech positive. Escape cancels; one drag is one undo. Split pause fragments keep the original gap decision and preserve each other's geometry.
- **Word correction:** double-click, “Edit word…” or Return on one selected word outside Edit layout opens an anchored editor. Save accepts multiple words as one piece; blank reverts. Escape/outside dismissal cancels. Dotted underlines and original-text tooltips identify corrections. Optional `wordText` persists independently of immutable transcript artifacts and whitespace anchors. Search, SRT and future LLM prompts/cache identity use corrected text; editing itself never calls an API or detector.
- **Hot-path work removed:** partitions and refined base timings are cached per clip; waveform spans and grips reuse unchanged clip generations. Hover no longer runs RetakeDetector. Hit testing uses sorted arrays/binary search and cached token-to-span/location maps. Script rebuild signatures use content/timing/plan revisions, not entire audio/edit dictionaries; hover/playback use temporary attributes. Script tag/timing refresh is capped at 5 Hz during drags. Cut planning/composition and retake work wait until mouse-up. AppKit invalidations coalesce playhead/hover rectangles; the player reports position at 60 Hz.
- **Follow and polish:** independent follow states, 35% playhead positioning on playback/paused seek, short script scroll animation, native-scrollbar detection, explicit Follow recentering, 180 ms region zoom, zoom/follow arbitration, selection sync without automatic cross-pane scrolling, non-I-beam cursors outside layout mode, a `?` shortcut popover, fixed-height action footers that do not cover edits, preserved scroll position/selection through text rebuilds, and session-change cache resets.

### Verification

- Full sandbox-safe suite: **112 passed, 6 explicitly skipped (118 total), no failures**. Five skips are missing external media fixtures; one is the opt-in performance benchmark. Native composition/relink tests retain their assertions and run when `GOATLING_MEDIA` points to the fixtures. `actualUserCopyMigrationIsReadOnlyAndKeepsAllManualTokens` asserts at least 211 manual decisions, exact equality of all current token states, and survival of every manual-token identity from `project.v1.json`.
- New regression tests cover word-containing-pause and dense overlap invariants, minimum word duration, tiny holes/untranscribed clips, all wall-neighbour classes, x/y stacked hit testing at high/low zoom, split-wall stationary-neighbour preservation, multi-fragment pause editing/roundtrip, word-text decode/revert/roundtrip/subtitles, unchanged cut planning, future LLM cache invalidation using mocked HTTP, and geometry cache invalidation.
- The separate opt-in release benchmark reads only the supplied scratch copy. It additionally compares the raw-timing and displayed-partition cut plans/SRT, verifies all 635 words remain, checks contiguous piece boundaries, and checks the manifest bytes before/after. No media decode, model installation or provider request is involved.
- The copy currently has **schema 2, 635 words, 326 manual decisions**, and an existing v1 backup. This round does not migrate/save the copy. Manifest SHA-256 at verification: `1ae1d5eb6de8dba6ac2354b0a6e3c8437d5b6979da889b44d2460e9f07ebb116`.
- Development release build and signature verification use only `build-dev/Goatling.app`. Workspace-local SwiftPM configuration/security caches remove the old two environmental warnings; **zero Swift/compiler/concurrency or SwiftPM warnings** in the final build/test logs. Final release compile: **71.26 s**; `codesign --verify --verbose=1 build-dev/Goatling.app`: **valid on disk, designated requirement satisfied**. GUI pixels, native playback/encoding and actual frame presentation remain outside-sandbox checks.

- Final read-only `timing-quality` and `project-export --no-export`: **PASS**, both report **635 words, 326 manual decisions, requests=0, manifestUnchanged=true**. Composition: **107.033333333 s planned / 107.033340000 s native**, **63 interior boundaries**. Manifest SHA-256 remained unchanged across the final checks. No decoder or encoder was invoked.

### Performance measurements

Release build, same 635-word scratch project, 100 warm samples per operation, `ContinuousClock` timing. The Phase 4 numbers were captured before changing the implementation. These are core timings, not a claim that the macOS GUI achieved 60 fps.

| Operation | Before median / p95 | After median / p95 |
|---|---:|---:|
| Retake lookup during hover | 23.4352 / 24.1942 ms per hover | Cached lookup; measured together with **1,000** binary piece lookups: 0.0516 / 0.0573 ms total |
| Partition read | 0.0174 / 0.0186 ms rebuilding the overlapping list | 0.0007 / 0.0007 ms validating/reusing cached geometry |
| Wall-drag core work | 27.1184 / 28.7987 ms (timing resolution + cut planning/reconciliation) | 0.7572 / 0.8246 ms (changed partition + stacked grip layout); planning deferred to release |

Before/after receipts: `/private/tmp/goatling-phase5-before.log`, `/private/tmp/goatling-phase5-after.log`. Full suite/build receipts: `/private/tmp/goatling-phase5-tests.log`, `/private/tmp/goatling-phase5-release.log`. `GOATLING_EDITOR_METRICS=1` logs 120-sample median/p95/max windows for `wall.drag`, `waveform.refresh`, `waveform.draw`, `script.rebuild` and `script.highlight`, without speech text. Instruments Points of Interest uses subsystem `com.goatling.app`, category `Editor`, event `Editor update`. Cache hits are intentionally not logged as full rebuilds.

### Outside-sandbox commands

Run from `/Users/fish/goatling`. Close the development window normally before headless checks or changing launch method. The original live app remains running separately. No transcription, AI pass, Speech installation or network is needed for this checklist.

```bash
cd /Users/fish/goatling
GOATLING_EDITOR_BENCHMARK=1 ./tools/test.sh -c release --filter editorPerformanceOnUserCopy
codesign --verify --verbose=1 build-dev/Goatling.app

build-dev/Goatling.app/Contents/MacOS/Goatling --headless timing-quality \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5 \
  > /private/tmp/goatling-phase5-inspect.json

build-dev/Goatling.app/Contents/MacOS/Goatling --headless project-export \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5 --no-export \
  > /private/tmp/goatling-phase5-composition.json

# Native encode/SRT verification: orchestrator only.
build-dev/Goatling.app/Contents/MacOS/Goatling --headless project-export \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5 \
  --out /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-phase5-user-copy.mp4 \
  --srt --overwrite > /private/tmp/goatling-phase5-export.json

# Exact isolated GUI launch: orchestrator only.
open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --open-project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5
```

For aggregate GUI timings, use this launch **instead of** `open -n`, after closing the development window. This process intentionally autosaves GUI edits only to the scratch library:

```bash
GOATLING_EDITOR_METRICS=1 /Users/fish/goatling/build-dev/Goatling.app/Contents/MacOS/Goatling \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --open-project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5 \
  2> /private/tmp/goatling-phase5-gui-metrics.log
```

### Precise GUI acceptance checklist — still required outside the sandbox

1. **Distinct pauses and shared source geometry.** In Original mode, zoom around 9–12 s (including the stretched word near 9.86–11.54), then inspect 72 s, 92 s and 144 s. Speech blocks must not overlap blue `Ⅱ` pause bands or grey `≈` holes. Every visible instant has exactly one owner; no word disappears. Click each type and confirm the corresponding script piece/seek. Cut and restore the pause: retained speech must remain audible, hatching must follow the completed plan, and SRT must use the same effective speech timing. Check a fully quiet/very short word remains selectable rather than collapsing to zero.
2. **Wall labels.** Hover word→pause, word→word, pause→hole and lone edges, including a clip boundary. Labels must identify both sides and show `hh:mm:ss.mmm` source time plus both durations to three decimals. Drag slowly both directions: the label follows the actual constrained edge and its values update live. At a minimum-width constraint the label stops at the real boundary, not the pointer. Check labels remain inside the pane at its left/right edges.
3. **Stacked grips and undo.** At a touching word/pause boundary, grab the hollow upper/lower grips separately and pull away from the neighbour; a grey hole should open while the other edge stays put. The filled middle grip must move both sides. Repeat with Option-drag just left/right of the filled grip. Zoom out until several boundaries are within seven pixels; each vertical band must select its own grip without stealing a neighbour. Repeat on a pause split around a protected short word: its other fragment must not change. Each completed drag undoes/redoes in one step; Escape during drag restores the starting geometry without an undo entry. Reset selected timings returns the selected edge overrides to the derived partition.
4. **Word edits and persistence.** Use double-click, context-menu Edit word and Return with exactly one selected word and Edit layout off. Replace text with a multiword phrase; Save must preserve timing, cut state, selection identity, whitespace and output duration. Search for the correction; inspect dotted underline/original tooltip; export SRT and find the correction. Empty Save restores original; Cancel/Escape/outside click leaves it unchanged. Undo/redo each saved correction in one step. Close/reopen the isolated project and verify the edit, manual decisions and formatting survive. Confirm cached transcript bytes remain unchanged. With Edit layout on, Return must still insert a newline; normal non-whitespace typing must remain blocked there.
5. **Smoothness and measurable work.** Use the metrics launch on the 635-word project. Hover across both panes for 10 seconds, play for 10 seconds, then drag walls repeatedly at close and fit zoom. Hover/playback must not increment `script.rebuild`/`waveform.refresh` windows; during a drag, geometry is live and script tag refresh is at most 5 Hz, with one preview rebuild on release. Check p95 interaction work against the 16.7 ms budget and use Instruments/visual playback to check actual 60 fps, without claiming core timings alone prove it. Look for redraw trails, stale word underlines, frame stalls, flicker or repeated player-item swaps. Export remains based on the released edit, never a stale intermediate drag.
6. **Follow policy.** Enable both Follow controls, zoom to ~10–20 s visible, start playback, pause, seek with waveform/script clicks, and jump with transport controls. Waveform playhead and current script piece should stay near 35% except at document edges; tags during pauses should follow too. Wheel-scroll the script and drag its native scrollbar: only script follow stops. Shift-wheel/horizontal-pan waveform: only waveform follow stops. Follow buttons visibly resume and recentre while paused. Zoom/pinch/drag-zoom with the playhead still visible: follow stays enabled and a paused zoom remains stable; playback/next seek resumes tracking. Zoom entirely elsewhere: waveform follow turns off until its Follow button is pressed.
7. **Selection, shortcuts and appearance.** At 1440×900 and 1080×760, in light and dark appearance, verify sage/cream identity, pause/hole labels, hatching, legible popovers and unclipped toolbars. Select words/tags/ranges from either pane; the other pane highlights without unsolicited selection-driven scrolling/zoom. Right-click outside a selection targets the clicked piece; inside it retains the selection. Check X/Delete, Shift-K, Space, Option-Space in layout mode, Return, Escape, ⌘Z/⇧⌘Z and the `?` popover. Arrow/hand cursors belong to normal script interaction, I-beam to layout/text editing, resize to grips. Action footers must not cover a word/popover/grip or resize panes as selection changes. Check no-transcript/no-audio/loading states, switch projects to catch stale caches, then reopen the scratch project once more.

GUI screenshots, playback listening, native encoding and observed frame rate are not asserted complete by the sandbox run. Record the orchestrator's results against the seven items above.

## Phase 5b — waveform and script readability

Reviewed the supplied screenshot `/private/tmp/claude-501/s/461073172759/scratchpad/shot-p5.png`. It confirmed a dense field of hollow grips over the waveform, many small tags between words, and the opening timecode appearing after leading tags.

### Changes

- Added pure `WallVisibility` rules and density metadata to cached wall layouts. Passive rendering uses no marks below 3 px spacing, one subtle line at 3–14 px, and one primary grip from 14 px. Shared-wall side grips only appear near the pointer when the cluster has usable vertical hit bands. Drawing/hit testing use the same policy; changing zoom clears stale hover handles. Active drags, labels, shared/Option splits and undo remain available.
- Pause/hole band text now needs its full measured width plus padding inside the visible band. Word-edge ticks no longer bypass the density policy. Speech/category fills, pause bands, source waveform and cut hatching are preserved.
- Added pure `ScriptPresentation` filtering and inter-word grouping. Pause tags use the actual user cutoff or an explicit manual decision; hole tags use 0.4 s or an explicit manual decision. Automatic token marks alone cannot expose short tags. Added **Untranscribed tags** beside **Pause tags** in the script view menu; both options and cutoff changes invalidate the display signature immediately.
- Merged tags preserve component token identities for selection/actions and reverse waveform/playback lookup. Their duration/retained-time label covers only included components; tooltips list those components. Hidden words still separate groups, and hidden categories are excluded before grouping.
- Added paragraph-start timestamp state so leading tags receive the initial timecode and the following word cannot emit another inline timecode. Real line breaks, existing whitespace anchors, scroll preservation, word corrections and Phase 5 follow behavior remain.

### Verification

- `./tools/test.sh`: **123 passed, 6 skipped, 129 total, 0 failures**, **0.201 s** test execution. Skips remain the five missing external media fixtures and the opt-in release benchmark. **Zero compiler/concurrency/SwiftPM warnings** in `/private/tmp/goatling-phase5b-tests.log`.
- Eleven added tests cover the 3/14 px boundaries, hover radius, shared-column deduplication, insufficient vertical room, active-drag visibility, hit testing visible stacks, full-width label fitting, cutoff/manual/automatic tag rules, both view toggles and Hide cut, group identities, hidden-word boundaries, short-piece aggregation, and paragraph timestamps.
- Read-only audit of the supplied 635-word copy, fit width **1,360 px**, body height **160 px**: **2,320 grip glyphs → 1 passive grip**, **301 previous tags → 125 filtered/merged tags**, using its current **0.3 s** cutoff. All **635 words** remain. The manifest bytes compare equal before/after. These counts exercise the actual rendering policy on cached project data; they are not a new GUI screenshot or a frame-rate claim.
- `GOATLING_BUILD_DIR=build-dev ./build.sh`: **PASS**, release compile **73.17 s**, **zero warnings**. `codesign --verify --verbose=1 build-dev/Goatling.app`: **valid on disk; designated requirement satisfied**. Receipt: `/private/tmp/goatling-phase5b-release.log`. Only `build-dev` is assembled. No GUI was launched, no network or real key file was accessed, and no project/cache format or cut/export planning code was changed. No commits or pushes.

### Outside-sandbox launch and short checklist

Close the prior development window normally, then launch the isolated copy:

```bash
open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --open-project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5
```

1. **Fit/low zoom:** move the pointer outside the waveform and compare with `shot-p5.png`. The waveform should show category colours, pause bands and hatching without a grid of grips. Narrow/partially offscreen bands must not show clipped or overlapping duration labels.
2. **Hover/zoom/drag:** hover near a usable cluster; only nearby stacked grips should reveal. Densely packed sub-3-px walls should require zooming. At close zoom verify primary grips, shared dragging, hollow/Option splits, live wall labels and one-step undo. Zoom out while hovering and check the old grip/label disappears.
3. **Prose/tags:** inspect the opening paragraph and around 0:25/0:30. Short automatic pause/hole tags should be absent; long or manually decided pieces remain. Adjacent qualifying pause/hole pieces should appear as one selectable tag with component tooltip. Click it and check its components highlight in the waveform.
4. **Options/cutoff/timestamps:** toggle Pause tags and Untranscribed tags independently, then Hide cut; restore the options afterward. Change the “longer than” cutoff and verify tag filtering follows immediately. Timecodes must appear at paragraph starts, including before any leading tag, never beside a mid-paragraph tag. In Edit layout, add/undo a line break and check one timestamp at the new paragraph.
5. **Phase 5 smoke check:** correct/undo a word, seek while paused, resume both Follow controls, pan/scroll each pane, and reopen the scratch project. Confirm selection, editing, cut decisions and follow behavior remain intact. Capture a replacement fit-zoom screenshot in the same window size/appearance.

New rendered pixels and interactive hit targets remain for the orchestrator to verify outside the sandbox.


## Phase 5c — user-inserted cuts / blade

### Implemented

- Added optional persisted source splits and stable wall IDs; non-overlapping partitions subdivide words, pauses and holes while retaining the original base token/text. Part decisions inherit detector/base choices unless manually overridden. Timing caches include split positions/IDs and retained leading-fragment identities.
- Added B and the scissors-with-line Split header button, Option-click waveform, Split here context action, and conditional Split word at playhead. Source pieces require 20 ms on each side; refusal beeps and shows a status/tooltip explanation. A new wall flashes its grip briefly.
- User walls drag both adjacent parts, clamp to 20 ms, show live source time/durations and numbered part labels, and support Remove split via context/header. Merge uses the left decision. Insert/remove/completed drag each undo in one step; Escape cancels a drag. Cut hatching follows live part walls without retaining the stale cut underneath. Preview planning and player swaps remain deferred until mouse-up.
- Waveform parts retain category colours and individual selection/cut/restore. Split words render timing-proportional grapheme dividers and per-part strikethrough; word correction/layout anchors remain base-word operations. Search spans dividers; SRT includes each partially kept word once. Review rows show actual parts rather than claiming an overridden whole word is removed. Whole-cut/retake restore actions include parts, and topology changes clear stale selection references.
- Preserved the orchestrator's fixed-height status row/sticky Later take link and piece-change-only waveform tooltip updates. Existing Phase 5b density/tag rules and options, follow controls, whitespace formatting, text overrides, palette and keyboard commands remain.

### Verification

- `GOATLING_BUILD_DIR=build-dev ./tools/test.sh`: **144 passed, 6 skipped, 150 total, 0 failures**, **0.255 s** test execution; **zero warnings**. Receipt: `/private/tmp/goatling-phase5c-tests.log`. The six skips remain five absent optional media fixtures and the opt-in performance benchmark.
- **21 new tests** cover old decode and sorted position/ID persistence, split/merge round-trip, stable dragging/earlier insertion/refinement, inheritance and nested splitting, left-decision merge and undo, 20 ms constraints, exact interior/short/pause/hole cuts, unsplit ACCD safety, subtitle inclusion/edited text, cache invalidation, one-grip part labels, Unicode text distribution, independent pause-fragment merging, outer trims respecting internal walls, live drag hatching replacing the stale plan while preserving legacy ranges, and explicit split/merge cuts on video without an audio track.
- The read-only supplied-copy check used **635 words**, added **20 splits in memory**, round-tripped the manifest, preserved **all 381 existing manual decisions** and all other existing token states, and checked continuous partition coverage. Manifest and cached transcript bytes compared equal before/after. No copy project file was saved.
- `GOATLING_BUILD_DIR=build-dev ./build.sh`: **PASS**, final release compile **28.46s**, **zero warnings**. `codesign --verify --verbose=1 build-dev/Goatling.app`: **valid on disk; designated requirement satisfied**. Receipt: `/private/tmp/goatling-phase5c-release.log`. Only `build-dev` is assembled. No GUI, network, real key file, production library, production bundle, commit or push was used.

### Outside-sandbox launch and GUI checklist

Close the previous development window normally before launching this editable scratch copy. Leave the production Goatling instance alone.

```bash
open -n /Users/fish/goatling/build-dev/Goatling.app --args \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --open-project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5
```

1. **Create:** choose Original playback and zoom into a word. Seek into its middle and press B; undo, then repeat with header Split, Option-click and waveform Split here. Right-click a word with the playhead inside/outside it and verify Split word at playhead enables correctly. Repeat in a blue pause and grey hole. Each insertion shows a brief sage grip/scissors marker; clicking within 20 ms of a wall refuses with beep/status/tooltip.
2. **Select/cut:** select only a word's tail part, press X/Delete, then Shift-K or the action bar to restore. Try context actions and drag selection across several parts. Only selected parts hatch/strike through; the neighbouring part remains kept. Script↔waveform selection targets the same parts. A short characterless part remains selectable through its divider. Test a manually kept part inside an automatically cut filler word.
3. **Drag/merge/undo:** drag the new wall; both part durations and `hh:mm:ss.mmm` update, IDs/decisions stay with the sides and each side stops at 20 ms. Each release is one undo; Escape cancels. Remove through the wall menu and selected-wall header button; differing decisions merge to the left. Undo/redo removal restores the exact wall and both decisions. Undo insertion clears obsolete selections. Check the old hollow/shared/Option-drag boundary behavior still opens holes.
4. **Text/subtitles/persistence:** correct a split word to several words, search the full correction across the divider, and check Return/double-click editing and Edit layout newlines. Export SRT: a partially kept word appears once with its full correction and no divider; an entirely cut word is absent. Close/reopen the scratch project and verify split positions, part decisions, text and layout; cached transcript text remains original. Native playback/export must match the released cut walls within frame rounding, without clipping unsplit kept speech.
5. **Regression/presentation:** at fit zoom the waveform stays clean; hover reveals only usable grips and narrow pause labels stay hidden. Script tags still obey cutoff/manual choices and both tag toggles. Follow both panes through playback/seeks, then scroll away and resume. The status row must not resize and Later take must stay sticky. Check the new header controls at 1440×900 and 1080×760 in both appearances, selection actions clear the edited area, and capture fit/zoomed screenshots.

Optional native export after making test splits (outside sandbox, new output path):

```bash
/Users/fish/goatling/build-dev/Goatling.app/Contents/MacOS/Goatling --headless project-export \
  --root /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/user-copy-library \
  --project 0A2E2A30-4AAC-4C8B-A674-D87F3E26E6E5 \
  --out /private/tmp/claude-501/s/461073172759/scratchpad/goatling-media/goat-phase5c-user-copy.mp4 \
  --srt --overwrite > /private/tmp/goatling-phase5c-export.json
```

GUI pixels, listening, native encoding and interactive frame rate remain for the orchestrator; they are not asserted by the sandbox checks.
