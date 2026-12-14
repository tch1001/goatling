# Goatling — Architecture

Goatling is a native macOS "video cleaner" for talking-head and screen-recording videos: join clips, automatically cut filler words / long silences / retakes, review the cuts in a transcript editor, export. It replaces the Next.js app in `/Users/fish/Tribe-Video-Cleaner`, whose fatal flaw was that a project lived only in browser-tab memory.

This document is the implementation contract. Where it says "verify", the implementer must check the claim on the machine before building on it; everything else is a decision, not an option.

---

## 1. Decisions at a glance

| Topic | Decision | Why |
|---|---|---|
| Build | SwiftPM (`GoatlingCore` library + `Goatling` executable + tests) and `build.sh` assembling `build/Goatling.app` | Same style as `btr_voice`; the library split exists so `swift test` can cover detection and timeline math. |
| Platform | macOS 15+, Swift tools 6.0, **Swift 6 language mode**, no third-party dependencies | AVFoundation async export API (`export(to:as:)`, `states(updateInterval:)`) needs macOS 15. |
| Persistence | **Project library** in `~/Library/Application Support/Goatling/Projects/<uuid>/`, autosaved, last project reopened on launch | No save/open ceremony, nothing to lose. A document-based app needs UTI/Info.plist plumbing, `FileWrapper` rewrites of large caches, and gives nothing a personal tool needs. |
| Media | **Referenced in place, never copied.** Unsandboxed. Each clip stores path + plain bookmark + content fingerprint | Source videos are GBs. Bookmarks survive move/rename; the fingerprint drives relinking and change detection. |
| Secrets | 0600 files in `Application Support/Goatling/keys/` | Matches `OpenAIKeyStore.swift`. Keychain ACLs are tied to the code signature and re-prompt on rebuilds. |
| Transcription | OpenAI `whisper-1`, 16 kHz mono AAC (`.m4a`, 32 kbps), chunks of at most 12 min cut at silences, `language` always sent unless "Auto" | Spike on the test video: 7.7 min becomes 1.89 MB in 0.64 s. Chunking is for resume, progress and parallelism, not only the 25 MB limit. |
| Silence detection | From the **audio energy envelope**, not from gaps between Whisper word timestamps | Whisper stretches word timestamps across pauses; the predecessor's gap-based detection inherits that error. Also works with no API key. |
| Decisions model | Per token: detector `marks` (regenerable) + optional `manual` override (sacred) | Re-running detection with new thresholds never clobbers what the user toggled. |
| Preview | **Rebuild a cut `AVMutableComposition`** (debounced) and swap the player item; the same builder feeds export | Seek-skipping stutters at every cut on long-GOP screen recordings and is not what gets exported. Building a composition is edit-list work only (milliseconds). |
| Export | `AVAssetExportSession`, always re-encode, MP4 or MOV, H.264 or HEVC presets | Passthrough with mid-GOP edits produces edit lists many players mishandle. |
| LLM pass | Anthropic Messages API via `URLSession`, default `claude-haiku-5-5`, structured output (`output_config.format`), word-index ranges | Indices cannot drift the way the predecessor's float timestamps with ±0.1 s matching did. |
| Undo | Own snapshot stack of the `EditState` value (not persisted across launches) | Value-type snapshots are trivial and exact. |

---

## 2. Prior art: what to keep, what to drop

From `Tribe-Video-Cleaner` (read `src/lib/detection.ts`, `src/app/api/analyze/route.ts`, `src/store/editor.ts`, `src/components/editor/VideoPreview.tsx`):

**Keep (reimplemented):** the pipeline shape (extract audio, transcribe, local detection, optional LLM, review, render); click-word-to-seek; preview that reflects cuts; multi-word filler matching, longest phrase first; similarity-based retake grouping; SRT built from kept words; "local detection still works when the LLM fails".

**Flaws not to repeat:**
1. No persistence (the reason Goatling exists).
2. `language` only sent when an env var was set, so Whisper auto-detected Malay for an English speaker. Goatling always sends it.
3. Silence = gap between word timestamps. Inaccurate with Whisper; replaced by envelope analysis.
4. Filler list treats `like`, `so`, `well`, `actually`, `basically` as unconditional fillers and cuts real words. Goatling splits fillers into *always* and *contextual*.
5. Retake detection splits sentences only at pauses of 1.0 s or more, compares only adjacent sentences, and picks the "best" take by `confidence * wordCount` where Whisper confidence is always 1, so ties keep the **first** take. Speakers almost always want the **last** take. No handling of abandoned false starts.
6. LLM contract returns float timestamps matched back with ±0.1 s tolerance, sends the whole transcript in one request with `max_tokens: 4096`, and silently discards malformed JSON.
7. Status `pending` vs `keep` vs `remove` is ambiguous and detector output overwrites user intent. Undo stores whole transcript copies.
8. Preview skips by `setTimeout` + seek; audible glitches, and export goes through a different code path (ffmpeg `trim/concat`) with hard audio cuts that click.
9. Whole audio sent as one 16 kHz WAV: 15 MB per 8 minutes, breaks past roughly 13 minutes.
10. API keys in `localStorage`.

From `btr_voice`: `Package.swift` + `build.sh` (in-place bundle update, signing identity fallback chain), `tools/make-signing-cert.sh`, `Resources/Info.plist` + entitlements, `main.swift` with command-line self-test flags, 0600 key file.

---

## 3. Repository layout

```
Package.swift
build.sh                         # swift build, assemble build/Goatling.app, codesign; --debug --run --clean
tools/make-signing-cert.sh       # one-time "Goatling Local Signing" identity (copy of btr_voice's, renamed)
Resources/Info.plist             # bundle id com.goatling.app, LSMinimumSystemVersion 15.0, folder usage strings
Resources/Goatling.entitlements  # app-sandbox = false
AGENTS.md                        # build/run/verify notes for agents (short)
docs/ARCHITECTURE.md

Sources/GoatlingCore/            # no SwiftUI, no AppKit UI; everything testable
  Model/
    Project.swift                # ProjectManifest, ProjectSettings, schemaVersion
    Clip.swift                   # Clip, MediaRef, MediaFingerprint, VideoInfo, AudioInfo
    Transcript.swift             # Word, Segment, ClipTranscript
    AudioAnalysis.swift          # Envelope, SilentRun, ChunkPlan, ClipAudioAnalysis
    EditState.swift              # TokenID, CutSource, Mark, TokenState, CutDecision, EditState
    Settings.swift               # AppSettings, CleanupSettings, ExportSettings (+ defaults)
  Persistence/
    AppPaths.swift               # all on-disk locations in one place
    ProjectStore.swift           # actor: load/save manifest + artifacts, atomic writes, .bak, quarantine, recover
    ProjectMigrations.swift      # schemaVersion gate + vN -> vN+1 JSON migrations
    SettingsStore.swift          # settings.json load/save
    KeyStore.swift               # 0600 key files for openai / anthropic
    MediaResolver.swift          # bookmark/path resolution, fingerprinting, relink validation
  Media/
    MediaProbe.swift             # AVURLAsset -> VideoInfo/AudioInfo (size, transform, fps, VFR flag, codecs)
    AudioAnalyzer.swift          # AVAssetReader -> 16 kHz PCM -> Envelope + SilentRuns + ChunkPlan
    AudioChunkWriter.swift       # writes chunk-NNN.m4a (16 kHz mono AAC) for a ChunkPlan
    CompositionBuilder.swift     # clips + keep ranges -> AVComposition (+ video composition, audio mix)
    Exporter.swift               # AVAssetExportSession wrapper: presets, progress, cancel, cleanup
    Thumbnailer.swift            # AVAssetImageGenerator poster frame per clip
  Timeline/
    CutPlanner.swift             # EditState + words + runs -> per-clip keep ranges (pad, snap, merge, quantize)
    TimelineMap.swift            # source <-> joined <-> output time mapping, binary search
  Detection/
    TextNormalizer.swift         # lowercase/strip punctuation, token equality, LCS
    SilenceDetector.swift        # SilentRuns -> silence marks
    FillerDetector.swift         # always/contextual filler marks
    RetakeDetector.swift         # stutters, false starts, repeated takes
    DetectionRunner.swift        # runs the three, replaces marks by kind, preserves manual
  Net/
    HTTPClient.swift             # URLSession wrapper: retry/backoff policy, error taxonomy, RateGate
    MultipartFile.swift          # builds multipart/form-data body as a temp file
    WhisperClient.swift          # one chunk -> WhisperResponse
    TranscriptAssembler.swift    # chunk responses -> ClipTranscript (offsets, punctuation, sanitizing)
    AnthropicClient.swift        # Messages API request/response types and call
    LLMAnalyzer.swift            # prompt, chunking, schema, validation, marks
  Pipeline/
    ClipPipeline.swift           # stage derivation from artifacts; analyze/transcribe/detect/llm drivers
    JobProgress.swift            # JobKind, JobState, progress callback type
  Export/SRTWriter.swift         # kept words -> cues -> .srt on the output timeline
  Support/Log.swift              # os.Logger + rolling file in Application Support/Goatling/Logs
  Support/UndoStack.swift        # generic bounded snapshot stack

Sources/Goatling/
  main.swift                     # `--headless ...` -> Headless.run, else GoatlingApp.main()
  Headless.swift                 # probe / analyze / e2e commands for automated verification
  GoatlingApp.swift              # App scene, Settings scene, menu commands (Undo/Redo, Export)
  AppModel.swift                 # @MainActor @Observable: library list, settings, open session
  ProjectSession.swift           # @MainActor @Observable: manifest, edit state, undo, jobs, autosave
  PlayerController.swift         # @MainActor: AVPlayer, item swap, time observer, seek in out/joined time
  UI/MainWindow.swift            # NavigationSplitView + inspector + toolbar
  UI/SidebarView.swift           # project list + clip list (reorder, add, remove, missing badge)
  UI/PlayerView.swift            # AVPlayerLayer host + transport bar + cut-density scrubber
  UI/TranscriptView.swift        # NSViewRepresentable around TranscriptTextView
  UI/TranscriptTextView.swift    # NSTextView subclass: token<->char mapping, clicks, keys, styling
  UI/InspectorView.swift         # Cleanup / Clip / Project tabs
  UI/SettingsView.swift          # keys, language, models, defaults
  UI/ExportSheet.swift           # format, preset, destination, SRT, progress, cancel
  UI/JobStatusView.swift         # per-clip stage chip + progress + error with retry

Tests/GoatlingCoreTests/         # CutPlanner, TimelineMap, detectors, assembler, LLM validation, migrations, store
```

### Build and run

```bash
tools/make-signing-cert.sh        # once; stable identity so TCC folder grants survive rebuilds
./build.sh --run                  # release build -> build/Goatling.app, relaunch
./build.sh --debug --run
swift test                        # GoatlingCore unit tests (no network, no keys)
build/Goatling.app/Contents/MacOS/Goatling --headless e2e <video>... --out /tmp/out.mp4 [--no-transcribe] [--no-llm]
```

`Package.swift`: `swift-tools-version:6.0`, `platforms: [.macOS(.v15)]`, targets `GoatlingCore` (library), `Goatling` (executable, depends on Core), `GoatlingCoreTests`. No `swiftLanguageMode(.v5)` escape hatch.

`build.sh` is `btr_voice/build.sh` with names changed: `APP_NAME=Goatling`, `BUNDLE_ID=com.goatling.app`, `LOCAL_IDENTITY="Goatling Local Signing"`; keep the in-place bundle update, the `SIGN_ID` > local identity > ad-hoc chain, and `pkill -x Goatling` before signing. The stable identity matters here for a different reason than in BtrVoice: an unsandboxed app still needs TCC consent to reopen files under `~/Desktop`, `~/Documents`, `~/Downloads` on a later launch, and ad-hoc signatures lose that consent on every rebuild. `Info.plist` therefore carries `NSDesktopFolderUsageDescription`, `NSDocumentsFolderUsageDescription`, `NSDownloadsFolderUsageDescription`, `NSRemovableVolumesUsageDescription`. No `LSUIElement`. The shipped app never invokes ffmpeg; `ffprobe` is used only by the verification checklist.

---

## 4. Data model

All model types are `struct`/`enum`, `Codable`, `Sendable`, `Equatable`. Times are `Double` seconds in the **clip's own source time** unless a name says otherwise; they become `CMTime` only inside `Media/` and `Timeline/`.

```swift
struct ProjectManifest {                 // project.json
    var schemaVersion: Int               // currently 1
    var id: UUID
    var name: String
    var createdAt: Date, modifiedAt: Date
    var clips: [Clip]                    // array order = timeline order
    var edit: EditState
    var settings: ProjectSettings
}

struct Clip {
    var id: UUID                         // identity of this clip instance; artifact folder name
    var displayName: String
    var media: MediaRef
    var video: VideoInfo?                // nil = audio-only file (rejected at import in v1)
    var audio: AudioInfo?                // nil = no audio track
    var duration: Double
    var transcription: TranscriptionParams?   // params of the transcript on disk, nil if none
}
struct MediaRef {
    var path: String                     // last known absolute path
    var bookmark: Data?                  // URL.bookmarkData() (no security scope; unsandboxed)
    var fingerprint: MediaFingerprint
}
struct MediaFingerprint { var fileSize: Int64; var quickHash: String }   // SHA-256(size + first 1 MiB + last 1 MiB)
struct VideoInfo { var naturalWidth, naturalHeight: Int; var transform: [Double]   // CGAffineTransform a,b,c,d,tx,ty
                   var orientedWidth, orientedHeight: Int; var nominalFPS: Double
                   var isVariableFrameRate: Bool; var codec: String }
struct AudioInfo { var sampleRate: Double; var channels: Int; var codec: String }
struct TranscriptionParams { var model: String; var language: String?   // nil = auto
                             var promptVersion: Int; var detectedLanguage: String? }

// transcripts/<clipID>/transcript.json: immutable once written
struct ClipTranscript {
    var schemaVersion: Int
    var clipID: UUID
    var source: MediaRef                 // duplicated here so a lost manifest can be rebuilt (section 5)
    var params: TranscriptionParams
    var words: [Word]                    // sorted by start; index in this array is the word's identity
    var segments: [Segment]
}
struct Word { var text: String           // display text, punctuation attached when alignment succeeded
              var start: Double, end: Double }
struct Segment { var start: Double, end: Double; var firstWord: Int; var wordCount: Int
                 var avgLogProb: Double?; var noSpeechProb: Double? }

// audio/<clipID>/analysis.json (+ envelope.bin): regenerable, free
struct ClipAudioAnalysis {
    var hop: Double                      // 0.010
    var frameCount: Int                  // envelope.bin = frameCount bytes, dBFS quantized: byte = clamp(dB + 100, 0...100)
    var noiseFloorDB: Double, thresholdDB: Double
    var runs: [SilentRun]                // index in this array is the gap token's identity
    var chunks: [ChunkPlan]              // transcription chunk boundaries, fixed once computed
}
struct SilentRun { var start: Double, end: Double }
struct ChunkPlan { var index: Int; var start: Double, end: Double }
```

### Tokens and decisions

The editor operates on **tokens**. A token is either a word (`w<i>`, index into `ClipTranscript.words`) or a gap (`g<i>`, index into `ClipAudioAnalysis.runs`). Gap tokens exist without a transcript, so silence removal works offline. In the editor a clip's tokens are interleaved by start time.

```swift
enum TokenID: Hashable, Codable { case word(Int), gap(Int) }     // encodes as "w12" / "g3"
enum CutSource: String, Codable { case filler, silence, retake, llm, manual }

struct Mark {                            // one detector's opinion about one token
    var source: CutSource                // never .manual
    var cut: Bool                        // true = apply automatically; false = flag only ("maybe")
    var reason: String                   // short, user-visible: "um", "silence 1.4 s", "earlier take of w210-w221"
    var group: String?                   // retake group id; ties takes together in the UI
}
enum ManualDecision: String, Codable { case keep, cut }
struct TokenState { var marks: [Mark] = []; var manual: ManualDecision? }

struct EditState {                       // the only thing undo/redo snapshots, together with clip order
    var tokens: [UUID: [TokenID: TokenState]]   // sparse: only tokens with marks or a manual decision
}

struct CutDecision { var isCut: Bool; var source: CutSource?; var reason: String? }   // derived, never stored
extension TokenState {
    var decision: CutDecision {
        if let manual { return .init(isCut: manual == .cut, source: .manual, reason: nil) }
        if let m = marks.first(where: \.cut) { return .init(isCut: true, source: m.source, reason: m.reason) }
        return .init(isCut: false, source: marks.first?.source, reason: marks.first?.reason)   // flagged, kept
    }
}
```

Rules:
- Detectors only write `marks`. `DetectionRunner` replaces all marks of the sources it ran and leaves `manual` untouched.
- A user toggle sets `manual` to the opposite of the current effective state; if that equals what the marks alone would give, `manual` is cleared instead (so "undoing by hand" returns the token to automatic).
- "Reset to suggestions" clears every `manual`.

### Settings

```swift
struct AppSettings {                     // settings.json (global)
    var transcriptionLanguage: String? = "en"      // ISO-639-1; nil = Auto
    var whisperModel = "whisper-1"
    var anthropicModel = "claude-haiku-5-5"        // free text; menu offers claude-haiku-5-5, claude-sonnet-5-5, claude-opus-5-5
    var llmEnabledByDefault = true
    var defaultCleanup = CleanupSettings()
    var defaultExport = ExportSettings()
    var lastProjectID: UUID?
}
struct CleanupSettings {                 // copied into each project at creation, editable per project
    var cutSilences = true;  var minSilence = 0.60
    var padAfterSpeech = 0.15; var padBeforeSpeech = 0.10
    var silenceThresholdDB: Double? = nil          // nil = auto
    var cutFillers = true
    var alwaysFillers = ["um","uh","uhm","umm","erm","er","ah","hmm","mm","mhm","eh"]
    var contextualFillers = ["like","you know","i mean","sort of","kind of","basically","actually","literally","right","so","well","okay so"]
    var cutRetakes = true;   var retakeSimilarity = 0.75
}
struct ExportSettings { var container: Container = .mp4; var preset: Preset = .h264Source; var writeSRT = false }
struct ProjectSettings { var cleanup: CleanupSettings; var export: ExportSettings
                         var language: LanguageChoice = .useGlobal   // .useGlobal | .auto | .code("en")
                         var canvas: Canvas = .matchFirstClip } // or .fixed(width, height)
```

---

## 5. On-disk layout, schema and durability

```
~/Library/Application Support/Goatling/
  settings.json
  keys/openai  keys/anthropic                  # 0600, directory 0700
  Logs/goatling.log
  Projects/<projectUUID>/
    project.json                               # ProjectManifest (small: no word text, no audio)
    project.json.bak                           # previous good manifest
    transcripts/<clipID>/chunk-000.json ...    # raw Whisper response per chunk + request key (written the moment it returns)
    transcripts/<clipID>/transcript.json       # assembled ClipTranscript
    audio/<clipID>/analysis.json  envelope.bin # audio analysis
    audio/<clipID>/chunk-000.m4a ...           # upload chunks; deleted after transcript.json exists
    analysis/<clipID>/llm-000.json ...         # validated LLM result per chunk + request key
    thumbs/<clipID>.jpg
  Quarantine/<projectUUID>-<timestamp>/        # unreadable projects moved here, never deleted
```

`project.json` (abridged):

```json
{
  "schemaVersion": 1,
  "id": "6F1C...", "name": "CompCert walkthrough",
  "createdAt": "2026-12-05T14:02:11Z", "modifiedAt": "2026-12-05T14:40:03Z",
  "clips": [{
    "id": "A2B0...", "displayName": "input-f2e84192.mov", "duration": 461.4827,
    "media": {"path": "/Users/…/input-f2e84192.mov", "bookmark": "<base64>",
              "fingerprint": {"fileSize": 35370046, "quickHash": "9c1e…"}},
    "video": {"naturalWidth": 1920, "naturalHeight": 1080, "transform": [1,0,0,1,0,0],
              "orientedWidth": 1920, "orientedHeight": 1080, "nominalFPS": 60,
              "isVariableFrameRate": false, "codec": "avc1"},
    "audio": {"sampleRate": 48000, "channels": 2, "codec": "aac "},
    "transcription": {"model": "whisper-1", "language": "en", "promptVersion": 1, "detectedLanguage": "english"}
  }],
  "edit": {"tokens": {"A2B0...": {
    "w41":  {"marks": [{"source": "filler", "cut": true, "reason": "um"}]},
    "g17":  {"marks": [{"source": "silence", "cut": true, "reason": "silence 1.4 s"}], "manual": "keep"},
    "w210": {"marks": [{"source": "retake", "cut": true, "reason": "earlier take of w222–w233", "group": "r7"}]}
  }}},
  "settings": {"cleanup": {…}, "export": {…}, "canvas": {"mode": "matchFirstClip"}}
}
```

JSON conventions: `JSONEncoder` with `.sortedKeys`, `.prettyPrinted`, ISO-8601 dates; seconds rounded to 3 decimals when writing transcripts.

**Versioning and migration stance.**
- `schemaVersion` is read first (decode a `{schemaVersion}` stub).
- Newer than the app: refuse to open, never write, alert "made by a newer Goatling".
- Older: run pure `[String: Any] -> [String: Any]` migrations `v1→v2→…` on the parsed JSON, then decode; copy the original to `project.v<old>.json` before the first save.
- Additive optional fields do **not** bump the version: every non-essential property decodes with `decodeIfPresent` and a default. Bump only for renames, removals or semantic changes.
- Artifact files carry their own `schemaVersion`; an artifact that fails to decode is treated as absent (analysis is recomputed for free; a transcript is *not* silently re-billed: the clip shows "Transcript unreadable" with a Re-transcribe button and the bad file is kept as `transcript.json.corrupt`).

**Durability.**
- Autosave: any mutation of the manifest schedules a save 0.5 s later (debounced); flushed immediately on project switch, window close, app deactivation and `applicationWillTerminate`.
- Writes are atomic: write `project.json.tmp`, `fsync`, then `FileManager.replaceItemAt`. Before replacing, the current file is copied to `project.json.bak` at most once per minute.
- Load failure: try `.bak`; if that fails too, call `ProjectStore.recover(projectID)`, which rebuilds a manifest from `transcripts/*/transcript.json` headers (`source` gives the media reference; clip order by file date; edit state empty) after moving the broken manifest into `Quarantine/`. If there is nothing to recover from, the whole folder goes to `Quarantine/` and the user gets an alert with "Reveal in Finder".
- Save failure (disk full, permissions): keep state in memory, show a persistent red banner "Not saved: <reason>", retry every 10 s and on every later mutation.

**Media resolution** (`MediaResolver`, on project open and on app activation): resolve the bookmark (follows moves and renames on the same volume) → else the stored path → else *missing*. When a file is found, compare `fileSize`; if it differs, recompute `quickHash` and flag the clip *changed*. Missing and changed clips are covered in section 13.

---

## 6. Concurrency model (Swift 6 strict)

| Isolation | Types | Notes |
|---|---|---|
| `@MainActor` + `@Observable` | `AppModel`, `ProjectSession`, `PlayerController`, all views | Single source of truth for the open project. Mutations happen here, synchronously, then schedule autosave and a preview rebuild. |
| `actor` | `ProjectStore` (all disk I/O), `RateGate` (per-host "do not send before" timestamp shared by concurrent requests) | `ProjectStore` serializes writes so a debounced autosave can never interleave with an artifact write. |
| `nonisolated` `async` functions on `Sendable` structs | `MediaProbe`, `AudioAnalyzer`, `AudioChunkWriter`, `WhisperClient`, `AnthropicClient`, `LLMAnalyzer`, `Exporter`, `CompositionBuilder` | Stateless services; run off the main actor. Inputs and outputs are `Sendable` value types. |
| pure synchronous functions | `CutPlanner`, `TimelineMap`, detectors, `TranscriptAssembler`, `SRTWriter` | Called from a detached task when the input is large (more than 2,000 tokens), otherwise inline. |

AVFoundation objects (`AVURLAsset`, `AVAssetTrack`, `AVComposition`) are created and consumed inside one function. The one object that crosses to the main actor is the builder's result:

```swift
struct BuiltComposition: @unchecked Sendable {   // immutable snapshots: composition.copy(), videoComposition?.copy(), audioMix?.copy()
    let composition: AVComposition
    let videoComposition: AVVideoComposition?
    let audioMix: AVAudioMix?
    let map: TimelineMap
}
```

Do not enable upcoming-feature flags that change default isolation; write isolation explicitly.

**Jobs, progress, cancellation.**

```swift
enum JobKind { case probe, analyzeAudio, transcribe, detect, llm, export }
enum JobPhase { case running(fraction: Double, detail: String), failed(JobError), cancelled }
typealias ProgressSink = @Sendable (Double, String) -> Void     // fraction 0...1, human detail
```

- `ProjectSession` owns `jobs: [JobKey: JobState]` (`JobKey` = clip id + kind, or `.export`) and one `Task` per running job. Starting a job that is already running is a no-op.
- Services report through `ProgressSink`; the session hops to the main actor and coalesces updates to at most 10 per second.
- Cancellation is plain task cancellation. Loops over sample buffers call `try Task.checkCancellation()` each buffer; `URLSession` async calls cancel with the task; export wraps the session in `withTaskCancellationHandler { session.cancelExport() }` and deletes the partial file.
- Concurrency limits: 3 Whisper chunk uploads at once per project, 2 LLM chunk requests at once (bounded `TaskGroup`).

**Resume after relaunch.** No "in progress" flag is ever persisted. A clip's stage is *derived from artifacts on disk* by `ClipPipeline.stage(for:)`:

```
noAudio → needsAnalysis → analyzed → transcribing(k of n chunks cached) → transcribed → (llmDone)
```

- Audio analysis is free and runs automatically on import and on open when missing.
- Each Whisper chunk response is written to `transcripts/<clipID>/chunk-NNN.json` together with its request key `{model, language, promptVersion, chunkStart, chunkEnd, mediaQuickHash}` as soon as it arrives. On resume, chunks whose key matches are skipped: **a chunk is never billed twice.**
- Paid work never starts by itself. After relaunch an interrupted clip shows "Continue transcription (3 of 5 chunks done)".
- Changing the language or model does not invalidate anything automatically; the clip inspector shows the params used and a "Re-transcribe…" button with a confirmation.
- LLM results are cached per chunk the same way (`analysis/<clipID>/llm-NNN.json`, key = model + prompt version + hash of the chunk's word texts).

---

## 7. Media pipeline

### 7.1 Import and probe
Accept `.mov .mp4 .m4v` (anything `AVURLAsset` reports as playable with a video track) via the + button, the File menu, or drag and drop onto the sidebar. Audio-only files are rejected with a message. `MediaProbe` loads: duration, video track `naturalSize`, `preferredTransform`, `nominalFrameRate`, `minFrameDuration`, format description codec; audio track sample rate and channels. `isVariableFrameRate = abs(nominalFPS - 1/minFrameDuration.seconds) / nominalFPS > 0.01`. Oriented size = `CGRect(origin: .zero, size: naturalSize).applying(preferredTransform).size` (absolute values, rounded to even).

### 7.2 Audio analysis (`AudioAnalyzer`), no network
1. `AVAssetReaderTrackOutput` on the first audio track with output settings LPCM 16 kHz, mono, 16-bit, interleaved (the reader resamples and downmixes). Use each buffer's presentation timestamp, not a running sample count, to place samples: an audio track may not start at t = 0.
2. Envelope: RMS over 20 ms windows, hop 10 ms, converted to dBFS, stored one byte per frame (`clamp(dB + 100, 0...100)`), about 360 KB per hour.
3. Threshold: `noiseFloor` = 10th percentile of frame dB; `threshold = clamp(noiseFloor + 10, -55 ... -30)` unless `silenceThresholdDB` is set.
4. Silent runs: maximal runs of frames below threshold, where bursts above threshold shorter than 40 ms do not end a run; keep runs of at least 0.15 s. These are the gap tokens. Changing the threshold recomputes runs; gap token ids then change and gap marks/manual decisions for that clip are dropped (confirm in the UI first).
5. Chunk plan: starting at 0, each chunk ends at the midpoint of the **longest silent run whose midpoint lies between 8 and 12 minutes** after the chunk start; if there is none, at the lowest-energy frame in that window. The last chunk absorbs a remainder shorter than 2 minutes. Stored in `analysis.json` and never recomputed while chunk transcripts exist.

Measured on the test video: decode + AAC encode of 7.7 minutes takes about 0.65 s.

### 7.3 Upload chunks (`AudioChunkWriter`)
`AVAssetReader` with `timeRange` = chunk range → `AVAssetWriter(fileType: .m4a)` with `kAudioFormatMPEG4AAC`, 16 kHz, 1 channel, `AVEncoderBitRateKey: 32000`. About 0.25 MB per minute, so a 12-minute chunk is about 3 MB, far below 25 MB. Before upload assert `fileSize < 24 MB`; if violated (should be impossible) halve the chunk. (AAC encoder priming is recorded in the file's edit list; a spike decoding the file with ffmpeg showed content aligned with the source, and section 9's edge snapping absorbs residual tens of milliseconds.)

### 7.4 Transcription (`WhisperClient`, `TranscriptAssembler`)
`POST https://api.openai.com/v1/audio/transcriptions`, `Authorization: Bearer <key>`, multipart body built as a temp file and sent with `URLSession.upload(for:fromFile:)` (upload progress from `URLSessionTaskDelegate`), request timeout 300 s. Fields:

| Field | Value |
|---|---|
| `file` | `chunk-NNN.m4a` (`audio/mp4`) |
| `model` | `whisper-1` |
| `response_format` | `verbose_json` |
| `timestamp_granularities[]` | `word` **and** `segment` (two form fields) |
| `language` | the effective language (project override, else global), **omitted only when "Auto"** |
| `prompt` | `Umm, let me think like, hmm... Okay, here's what I'm, like, thinking.` (keeps Whisper from deleting disfluencies; `promptVersion = 1`) |

Response fields used: `language`, `duration`, `words[] {word, start, end}`, `segments[] {start, end, text, avg_logprob, no_speech_prob}`.

Assembly per clip:
1. Offset: add the chunk's `start` to every word and segment time.
2. Sanitize: drop words with empty text; force `end >= start + 0.02`; clamp to `[0, clip.duration]`; sort; make starts non-decreasing; trim overlaps so `words[i].end <= words[i+1].start`.
3. Hallucination guard: drop any word whose interval lies entirely inside a silent run of 1.0 s or more (Whisper invents text over silence, typically at chunk tails). Log the count.
4. Punctuation: `whisper-1` word entries are expected to carry no punctuation (**verify on the first real response**). Walk each segment's `text` split on whitespace in parallel with the words in that segment's time range; when the normalized forms match, use the segment spelling (with its punctuation and capitalization) as `Word.text`. On any mismatch fall back to the raw word for the rest of that segment.
5. If a response has no `words` but has `segments`, distribute each segment's words evenly across its span (flagged in the log).
6. `detectedLanguage` = the response `language`. In Auto mode the clip row shows it with a "Wrong? Re-transcribe as…" menu.

Zero words is a valid result ("No speech detected"); the clip still has gap tokens.

---

## 8. Detection (local, pure functions)

Normalization (`TextNormalizer`): lowercase, strip everything except letters, digits and apostrophes, fold curly apostrophes. Sentence-final punctuation and commas are read from the original `Word.text` before stripping.

### 8.1 Silence
For every silent run with `duration >= minSilence`: mark `gN` with `{silence, cut: true, "silence 1.4 s"}`. Runs touching the clip start or end are marked when they are at least 0.3 s. The actual removed range is narrower than the run (pads, section 9).

### 8.2 Fillers
- **Always fillers** (single normalized token in `alwaysFillers`, plus any token matching `^(u+h*m+|u+h+|e+r+m*|h+m+|m+h*m+)$`): `{filler, cut: true, reason: <word>}`.
- **Contextual fillers** (phrases matched longest first over consecutive unmarked words, as in the predecessor): `{filler, cut: false, reason: "maybe filler: like"}`, a flag only. Upgraded to `cut: true` locally only when the phrase is **isolated**: the previous word ends with `,` or sentence punctuation, or a silent run of at least 0.15 s precedes it, *and* the phrase's own last word ends with `,` or is followed by such a run. `so`, `well`, `right` are upgraded only at the start of a sentence and when isolated. Everything else is left for the LLM pass.

### 8.3 Retakes
Tokens for this detector are normalized words with *always fillers* removed. A **phrase** ends at sentence-final punctuation (`. ? !`) or before a silent run of at least 0.35 s.

**(a) Stutter / immediate repeat.** For each position `i`, find the largest `n` in `1...8` with `tokens[i..<i+n] == tokens[i+n..<i+2n]`. Mark the first copy `{retake, cut: true, "repeated: <text>"}`. For `n == 1` only when the word is at most 4 letters and not in the allow-list `that, had, very, really, no, yeah, bye, ha, so, far, more, again, is, do`; other single-word repeats are flagged with `cut: false`.

**(b) False start.** For phrase `A` and each of the next 3 phrases `B` starting within 30 s of `A`'s end: let `p` = length of the common token prefix. `A` is a false start of `B` when `|A| <= 8`, `p >= 2`, `|A| - p <= 1` (A is essentially a prefix of B, at most one botched trailing word) and `|B| > p`. Mark all of `A`: `{retake, cut: true, "false start of w<B.first>…"}`.

**(c) Repeated take.** For the same candidate pairs with `|A| >= 4`: `sim = 2 * LCS(A, B') / (|A| + |B'|)` over tokens, where `B'` is `B` truncated to `|A| + 3` tokens; require `min(|A|,|B|) / max(|A|,|B|) >= 0.5`. If `sim >= retakeSimilarity` (0.75): `A` is an earlier take of `B`, `cut: true`. If `0.6 <= sim < 0.75`: flag with `cut: false`. (Two sentences that merely open alike, "We need to build X. We need to test Y.", score 0.6 and fail the prefix rule, so they are flagged at most.)

**Grouping.** Takes chain transitively (`A→B`, `B→C` gives one group with a shared `group` id); **the last take is kept**, every earlier one is cut. Phrases lying *between* two takes of the same group are also cut when they total at most 12 words (abandoned filler such as "sorry, let me say that again"), with reason "between takes"; longer intervening material is left alone. Never let one group remove more than 45 s; beyond that, demote the whole group to `cut: false`.

Clicking any word of a group shows the group in the inspector with "Keep this take instead" (sets `manual` on both takes).

### 8.4 Runner
`DetectionRunner.run(clip, transcript?, analysis, settings, existing: EditState) -> EditState` removes marks whose source is `silence`, `filler` or `retake` for that clip, runs the enabled detectors, and inserts the new marks. It never touches `llm` marks or `manual`. It runs automatically after analysis, after transcription, and when a cleanup setting changes (one undo step each).

---

## 9. Timeline math

Three time domains:
- **Source time** `(clip, t)`: seconds in the clip file.
- **Joined time** `J`: all clips back to back, nothing cut. `J = clipOffset[k] + t`.
- **Output time** `O`: after cuts. What the preview plays and what gets exported.

### 9.1 `CutPlanner`: decisions → keep ranges (per clip)

Input: tokens with `decision.isCut`, word times, silent runs, envelope, `CleanupSettings`, clip frame grid.

1. **Raw cut intervals.** Cut word → `[word.start, word.end]`. Cut gap → `[run.start, run.end]`.
2. **Coalesce** intervals that touch or are closer than 0.05 s. Also treat a non-cut gap token shorter than `minSilence` that lies between two cut words as cut (so "um … uh" goes as one piece).
3. **Extend through silence.** For each interval edge, if a silent run begins within 0.05 s of it (or contains it), move the edge to the far end of that run. Removing a word thus also removes the pause it left behind.
4. **Classify and adjust each edge** against the kept content next to it:
   - *Silence edge* (the edge now sits inside or at the boundary of a silent run): pull it back toward the interval so the kept speech retains breathing room: start edge `= max(start, run.start + padAfterSpeech)`, end edge `= min(end, run.end - padBeforeSpeech)`. A surviving pause is therefore `padAfterSpeech + padBeforeSpeech` = 0.25 s by default.
   - *Speech edge* (kept word directly adjacent, no silence): **snap** to the lowest-energy envelope frame within ±0.08 s, without crossing the midpoint of the adjacent kept word.
   - *Clip edge*: an interval starting within 0.1 s of 0 starts at 0; one ending within 0.1 s of the clip end ends at the clip end.
5. **Drop** intervals shorter than 0.06 s after adjustment.
6. **Minimum kept island.** A kept stretch between two cuts shorter than 0.20 s is removed (the cuts merge) unless it contains the midpoint of a kept word; in that case it is widened to at least that word's `[start, end]`.
7. **Quantize** all edges to the clip's frame grid (`round(t * fps) / fps`, built as `CMTime(value: frame * minFrameDuration.value, timescale: minFrameDuration.timescale)`); for VFR clips quantize to 1/600 s. Video and audio are cut at the identical `CMTimeRange`, so they cannot drift.
8. **Complement** within `[0, clip.duration]` → sorted keep ranges. Zero keep ranges means the clip contributes nothing.

Clips with no audio or no decisions yield one keep range covering the clip.

### 9.2 `TimelineMap`

```swift
struct TimelineSegment { let clipIndex: Int; let srcStart, srcEnd: Double; let joinedStart: Double; let outStart: Double }
struct TimelineMap {
    let segments: [TimelineSegment]            // kept segments in output order
    let clipJoinedOffsets: [Double]; let joinedDuration: Double; let outputDuration: Double
    func output(forSource t: Double, clip: Int) -> Double?        // nil when t is cut
    func outputSnapped(forSource t: Double, clip: Int) -> Double  // cut → start of the next kept segment (or end)
    func source(forOutput o: Double) -> (clip: Int, t: Double)
    func joined(forSource t: Double, clip: Int) -> Double
    func source(forJoined j: Double) -> (clip: Int, t: Double)
}
```

Within a segment: `O = outStart + (t - srcStart)`; `outStart` of a segment is the sum of the durations of all earlier segments. Lookups are binary searches (by `outStart`, or by `(clipIndex, srcStart)`). Uses: playhead → current word (output → source → binary search over word starts), click word → seek, scrubber cut-density strip, SRT cue times, "saves 1:42" summary (`joinedDuration - outputDuration`).

### 9.3 Composition (`CompositionBuilder`), one builder for preview and export

`build(clips, keepRanges, canvas, mode: .cut | .original) -> BuiltComposition`

- One composition video track and one composition audio track. For each clip in order, for each keep range, insert the same `CMTimeRange` of the source video track and source audio track at the running cursor; advance the cursor by the range duration. Prefer the batch `insertTimeRanges(_:of:at:)`. `mode == .original` uses one full range per clip.
- Ranges are clamped to each source track's own `timeRange`; where the audio track is shorter, or the clip has no audio, nothing is inserted on the audio track for that span (an empty edit results). If no clip has audio, the composition has no audio track.
- **Uniform fast path:** when every clip has the same oriented size, transform and nominal fps (always true for one clip), set `videoTrack.preferredTransform` to the clip's and use **no** video composition.
- **Mixed clips:** `AVMutableVideoComposition` with `renderSize` = canvas (default: first clip's oriented size, rounded to even), `frameDuration = 1 / min(60, max clip fps)`, colour properties set to Rec. 709, and **one instruction per clip span** (not per kept segment) whose layer instruction sets the aspect-fit transform; black background gives the letterbox/pillarbox:

  ```swift
  let r = CGRect(origin: .zero, size: natural).applying(pt)          // pt = preferredTransform
  let s = min(W / r.width, H / r.height)
  let fit = pt.concatenating(.init(translationX: -r.minX, y: -r.minY))
              .concatenating(.init(scaleX: s, y: s))
              .concatenating(.init(translationX: (W - r.width * s) / 2, y: (H - r.height * s) / 2))
  ```
  Verify that a single composition track holding segments with different format descriptions renders correctly; if it does not, alternate clips between two video tracks (A/B) with the same per-span instructions.
- **De-click audio mix:** an `AVMutableAudioMix` with volume ramps of 8 ms (1→0 at the end of each kept segment, 0→1 at the start of the next) at every internal cut boundary. Applied to both the player item and the export session.

### 9.4 Preview (`PlayerController`)

- Two modes, toggled in the transport bar: **Cleaned** (default, plays the cut composition, playhead is output time) and **Original** (plays the joined composition, playhead is joined time; cut words are drawn struck through and are still seekable, so the user can hear what was removed).
- On any change to decisions, clip order or cleanup settings: transcript styling updates immediately; a rebuild is scheduled with a 120 ms debounce. The rebuild runs `CutPlanner` + `CompositionBuilder` off the main actor, then on the main actor: remember `(clip, t)` under the playhead and the play rate, `replaceCurrentItem(with:)`, seek to `outputSnapped(forSource:)` with zero tolerance, restore the rate. A newer rebuild request cancels an older one. Budget: under 50 ms to build 500 segments (**measure**; it is edit-list manipulation only).
- A periodic time observer (every 1/30 s) publishes the playhead; the transcript highlights the current token through a temporary text attribute (no re-layout).
- Click a kept word: seek to its output time. Click a cut word in Cleaned mode: seek to the cut point (`outputSnapped`). Option-click a cut word: "audition", i.e. switch to Original, play from 1 s before to 1 s after the cut range, switch back.

---

## 10. LLM analysis pass (optional)

Runs per clip after local detection when an Anthropic key is present and the user presses **Analyze with Claude** (or has "run automatically after transcription" enabled). Its job is what heuristics cannot do: decide contextual fillers, find retakes and false starts the rules missed, spot abandoned tangents.

**Request** (`AnthropicClient`): `POST https://api.anthropic.com/v1/messages`, headers `x-api-key`, `anthropic-version: 2026-10-21`, `content-type: application/json`; timeout 300 s; non-streaming.

```json
{
  "model": "claude-haiku-5-5",
  "max_tokens": 16000,
  "system": "<system prompt below>",
  "messages": [{"role": "user", "content": "<chunk text below>"}],
  "output_config": {
    "effort": "medium",
    "format": {"type": "json_schema", "schema": {
      "type": "object", "additionalProperties": false, "required": ["cuts"],
      "properties": {"cuts": {"type": "array", "items": {
        "type": "object", "additionalProperties": false,
        "required": ["start", "end", "kind", "confidence", "reason"],
        "properties": {
          "start": {"type": "integer"}, "end": {"type": "integer"},
          "kind": {"type": "string", "enum": ["filler", "false_start", "retake", "tangent"]},
          "confidence": {"type": "string", "enum": ["high", "low"]},
          "reason": {"type": "string"}}}}}}}
  }
}
```

Do **not** send `temperature`, `top_p`, `top_k` or an assistant prefill (current models reject them with a 400), and omit `thinking` (adaptive thinking is the default; depth is controlled by `effort`). When the configured model is `claude-opus-5-5` or `claude-sonnet-5-5`, additionally send header `anthropic-beta: server-side-fallback-2026-07-01` and body field `"fallbacks": "default"`; not for Haiku.

**System prompt** (prompt version 1; keep it in one constant):

```
You clean up transcripts of talking-head and screen-recording videos. You receive a transcript
as numbered words. Decide which words should be CUT so the video flows as if recorded in one
clean take. Cut only:
- filler: words used as verbal filler that carry no meaning in context (um, uh, "like", "you know",
  "I mean", "sort of", "basically", "so", "well", "right"). Words marked with * were flagged as
  possible fillers; cut one only if it really is filler here. "like" as verb or comparison, "so" as
  a real connective, "right" as an adjective are NOT filler.
- false_start: the speaker begins a sentence, abandons it, and restarts. Cut the abandoned part.
- retake: the speaker says the same sentence or idea two or more times in a row to get it right.
  Keep the LAST complete take, cut the earlier ones and any "sorry, let me redo that" in between.
- tangent: clearly off-script asides addressed to no audience (e.g. "wait, is this recording?").
Never cut to shorten, summarise or improve style. When unsure, do not cut, or use confidence "low".
"(1.2s)" marks a pause; pauses are handled elsewhere, do not report them.
Report inclusive word-index ranges. Only indices on lines not marked CONTEXT may be reported.
The remaining words must still read as grammatical speech.
```

**User message format.** One phrase per line (phrases as in 8.3), every word prefixed with its index, starred when it carries a contextual-filler flag, pauses of 0.35 s or more inline:

```
CONTEXT 310:that's 311:the 312:idea.
313:So 314:the 315:thing 316:is (0.9s)
317:so* 318:the 319:thing 320:about 321:CompCert 322:is 323:that 324:it's 325:like* 326:formally 327:verified.
CONTEXT 328:Now 329:let's 330:look 331:at ...
```

**Chunking.** Per clip; a chunk is at most 2,000 words, split at phrase boundaries, preferring the boundary with the longest pause in the last 300 words. Each chunk carries up to 100 words of preceding and following `CONTEXT` lines. Clips of 2,000 words or fewer are one request. (About 4 tokens per word: a full chunk is roughly 10k input tokens.)

**Response handling, in order:**
1. HTTP error → section 11 policy.
2. `stop_reason == "refusal"` → skip the chunk, record "Claude declined this section" on the clip (non-fatal).
3. `stop_reason == "max_tokens"` → split the chunk in half at a phrase boundary and retry each half once.
4. Take the first content block with `type == "text"` (thinking blocks may precede it). Decode the JSON. If decoding fails (possible only when a custom model ignores the schema): strip code fences, take the substring from the first `{` to the last `}`, retry decoding; then retry the request once; then skip the chunk with a visible warning. Local detection results always remain.
5. A 400 whose `error.type` is `invalid_request_error` on the first chunk → retry once **without** `output_config.format` (older or custom models), relying on the prompt plus step 4.
6. **Validate each item independently**, dropping bad ones: integers; `start <= end`; both inside the chunk's non-context index range; span at most 400 words; kind in the enum. Clamp `reason` to 120 characters.
7. Sanity cap: if the valid cuts cover more than 50 % of the chunk's words, demote all of them to `cut: false`.
8. Convert to marks: each word in a range gets `{source: .llm, cut: confidence == "high", reason: "<kind>: <reason>", group: <per-item id>}`. Existing `llm` marks for the chunk's words are replaced. Starred words the model did not cut keep their local `cut: false` flag.

Applying an LLM result is one undo step. The inspector shows "Claude: 23 cuts (4 low-confidence, not applied)".

---

## 11. Network policy, keys, settings

`HTTPClient` maps every failure into one taxonomy and owns retries:

| Condition | Class | Behaviour |
|---|---|---|
| `URLError` (offline, timeout, connection lost) | `.network` | retry at 1, 2, 4, 8 s (+ up to 25 % jitter), 4 retries, then fail the job with "Check your connection" and a Retry button |
| 401 (both APIs), 403 | `.invalidKey` / `.forbidden` | no retry; fail every queued request for that provider; banner with "Open Settings" |
| 404 from Anthropic | `.modelUnavailable` | no retry; "Model id not available: <id>" |
| 400 | `.badRequest(message)` | no retry (except rule 10.5); show the server message |
| 413 | `.tooLarge` | Whisper: halve the chunk and re-plan that chunk only; Anthropic: halve the chunk |
| 429 | `.rateLimited` | honour `retry-after` (seconds; default 10); `RateGate` holds *all* requests to that host until then; 5 retries. OpenAI body `error.code == "insufficient_quota"` is **not** retried: "OpenAI quota exhausted" |
| 500, 502, 503, 504, 529 | `.server` | same backoff as `.network` |

Branch on status code and `error.type`/`error.code`, never on message text. Log request ids (`x-request-id`, `request-id`), never keys or bodies. Completed chunks stay cached whatever happens to their siblings.

`KeyStore`: `read(.openai) / write / clear / isSet`, files `keys/openai`, `keys/anthropic`, mode 0600 inside a 0700 directory, trimmed on read and write. Headless runs may override with `OPENAI_API_KEY` / `ANTHROPIC_API_KEY`. Keys never touch `UserDefaults`, `settings.json`, logs or the repo. The Settings pane shows a secure field with a "Test" button (OpenAI: `GET /v1/models`; Anthropic: `GET /v1/models`), a status dot, and never echoes a stored key back (it shows `sk-…last4`).

---

## 12. UI

Single main window (`NavigationSplitView` with sidebar, detail and a trailing inspector) plus a standard Settings scene (⌘,).

```
┌──────────────┬───────────────────────────────────────────────────┬────────────────────┐
│ PROJECTS   + │  ┌─────────────────────────────────────────────┐  │ Cleanup│Clip│Project│
│ ▸ CompCert   │  │                                             │  │────────────────────│
│   Demo reel  │  │                 video preview               │  │ ☑ Silences ≥ 0.60 s│
│   Standup    │  │                                             │  │   12 found, −0:41  │
│──────────────│  └─────────────────────────────────────────────┘  │ ☑ Fillers          │
│ CLIPS      + │  ◀◀ ▶ ▶▶  01:12 / 05:58  [Cleaned|Original] 1x    │   31 cut, 9 maybe  │
│ ≡ 1 intro    │  ▁▂▇▇▁▇▇▇▁▁▇▇▇▇▁▇▇▁▁▇▇▇▇▇  (scrubber; cuts shaded)│ ☑ Retakes          │
│     0:42 ✓   │───────────────────────────────────────────────────│   4 groups, −0:37  │
│ ≡ 2 main.mov │  ── 1 intro ───────────────────────────────────   │ ───────────────    │
│     7:41 ◐60%│  Hello and welcome. ~~Um~~ today we're going to   │ [Analyze w/ Claude]│
│ ≡ 3 outro    │  look at CompCert, ⟨1.4s⟩ ~~so the thing is~~ so  │  23 cuts, 4 maybe  │
│     ⚠ missing│  the thing about CompCert is that it's _like_     │ ───────────────    │
│              │  formally verified.                               │ Original   7:41    │
│ [Transcribe] │  ── 2 main.mov ────────────────────────────────   │ Cleaned    5:58    │
│              │  …                                                │ [Reset to suggest.]│
└──────────────┴───────────────────────────────────────────────────┴────────────────────┘
 toolbar: [+ Add clips]  [Transcribe all]  [↶] [↷]                       [Export…]  ● Saved
```

**Sidebar.** Top list: projects (rename inline, delete with confirmation → moves the project folder to the Trash; "Reveal in Finder"). Bottom list: clips of the open project with drag-to-reorder (`.onMove`), thumbnail, duration, and a stage chip: `✓` transcribed, `◐ 60 %` running, `Transcribe` button, `⚠ missing`, `no audio`. Context menu: Remove, Locate…, Re-transcribe…, Reveal in Finder.

**Player.** `AVPlayerLayer` in an `NSViewRepresentable`. Transport: play/pause (Space), jump to previous/next cut (↑/↓), ±5 s (J/L), rate menu (1x, 1.25x, 1.5x, 2x), Cleaned/Original toggle (O). The scrubber draws the envelope with cut regions shaded (Original mode) or tick marks at cut points (Cleaned mode).

**Transcript editor.** One `NSTextView` (TextKit 1, non-editable, selectable) for the whole project, clip headers as paragraphs. An array of `(charRange, clipIndex, TokenID)` sorted by location maps characters to tokens (binary search). Rendering: kept = normal; cut = struck through and dimmed, tinted by source (filler orange, silence grey, retake purple, llm blue, manual red); flagged-but-kept = dotted underline in the source colour; gap tokens = inline pills `⟨1.4s⟩` (only for runs of at least 0.35 s, or any run that carries a mark); current word = background highlight via temporary attribute. SwiftUI flow layouts of thousands of word views were rejected: too slow for an hour of speech, and range selection comes for free with a text view.

| Gesture | Action |
|---|---|
| Click | seek to the token |
| Drag / shift-click | select a token range (selection snaps to whole tokens) |
| ⌫ or X | cut the selection (or the token under the playhead) |
| Return or K | keep (restore) the selection |
| Option-click | toggle one token; on a cut token: audition |
| Right-click | Cut / Restore · "Restore this whole cut" · "Keep this take instead" · "Cut every '<word>'" · "Never treat '<word>' as filler" |
| ⌘Z / ⇧⌘Z | undo / redo |

**Inspector.**
- *Cleanup*: the three detector toggles with thresholds (min silence slider 0.3–3.0 s, pads, retake sensitivity), filler list editors, counts and time saved per detector, review list of flagged-but-not-cut items (click to jump, ✓ to cut, ✕ to dismiss), "Analyze with Claude", "Reset to suggestions".
- *Clip*: path, size, codec, fps, transcription params and detected language, "Re-transcribe…", "Locate…".
- *Project*: name, canvas (Match first clip / 1920×1080 / 1080×1920 / 3840×2160), language override.

**Settings window.**

```
┌ Settings ─────────────────────────────────────────────┐
│ OpenAI API key     [ sk-…a91f        ] (Test) ● valid │
│ Anthropic API key  [                 ] (Test) ○ unset │
│ Transcription language  [ English (en)        ▾ ]     │   ← Auto is the last entry, with a warning line
│ Analysis model          [ claude-haiku-5-5    ▾ ]     │   ← editable combo box
│ ☑ Run Claude analysis automatically after transcription│
│ Defaults for new projects: silence 0.60 s · fillers… │
└───────────────────────────────────────────────────────┘
```

**Export sheet.**

```
┌ Export ───────────────────────────────────────────────┐
│ Format   (•) MP4   ( ) MOV                            │
│ Quality  [ H.264, source size (1920×1080)        ▾ ]  │   H.264 source · HEVC source · 1080p · 720p
│ ☐ Also write subtitles (.srt)                         │
│ Cleaned length 5:58 (was 7:41) · ~420 MB free needed  │
│ ⚠ 1 clip not transcribed, it will be exported uncut   │
│ ████████████░░░░░░░░ 61 %               [Cancel]      │
│                              [Cancel]  [Export…]      │   Export… opens NSSavePanel
└───────────────────────────────────────────────────────┘
```

Presets map to `AVAssetExportPresetHighestQuality`, `AVAssetExportPresetHEVCHighestQuality`, `AVAssetExportPreset1920x1080`, `AVAssetExportPreset1280x720`; check `AVAssetExportSession.compatibility` for the chosen file type and hide incompatible entries. `Exporter` writes to `<dest>.partial`, reports `states(updateInterval: 0.25)` progress, and renames on success. On finish: "Reveal in Finder". `AVAssetWriter` is deliberately not built in v1; it is the escape hatch if bitrate control is ever required.

**SRT** (`SRTWriter`): kept words only, times mapped through `TimelineMap` to output time. A cue ends at sentence-final punctuation, at a kept pause of at least 0.6 s, at a clip boundary, at 12 words or 84 characters, or after 6 s, whichever comes first. Minimum cue duration 0.7 s, never overlapping the next cue. Also available alone from File ▸ Export Subtitles….

**Undo.** `UndoStack<EditSnapshot>` where `EditSnapshot = (clips: [Clip], edit: EditState)`, limit 200. Every user-visible mutation goes through `ProjectSession.perform(_ label: String) { … }`, which pushes the pre-state. Undoable: toggles, bulk actions, detector re-runs, LLM application, clip add/remove/reorder. Not undoable: transcription, settings, relinking. Removing a clip keeps its artifacts on disk until the project is closed, so undo restores the transcript without re-billing; orphaned artifact folders are purged on project open.

---

## 13. Edge cases

| Case | Handling |
|---|---|
| Clip with no audio track | Stage `noAudio`; no tokens; plays and exports whole. Composition leaves the audio track empty for its span. |
| All clips lack audio | Composition has no audio track; Transcribe disabled. |
| Variable frame rate | Detected at probe. Cut edges quantized to 1/600 s. Mixed-clip path exports CFR via `frameDuration`; single-clip path keeps source timing. |
| HEVC / ProRes / 10-bit sources | Decoded natively. Uniform path: the preset decides the output codec. Mixed path renders Rec. 709 SDR (HDR is tone-mapped; noted in the export sheet when an HDR source is present). |
| Rotated iPhone video | Oriented size and the fit transform (9.3) use `preferredTransform`; uniform path copies it to the composition track. Thumbnails use `appliesPreferredTrackTransform = true`. |
| Mixed resolution / fps / orientation | Canvas = first clip (or the project setting); others aspect-fit with black bars; fps = highest clip fps, capped at 60. |
| 0-word transcript | "No speech detected"; gap tokens still work; no LLM request is sent for that clip. |
| Very short clip (under 1 s) | No chunking, one chunk; if under 0.1 s of audio, skip transcription. |
| Network failure / timeout | Section 11 backoff; job ends `failed` with Retry; cached chunks are kept. |
| Rate limits | `retry-after` + shared `RateGate`; progress detail shows "Rate limited, retrying in 12 s". |
| Invalid / missing key | No request without a key (button reads "Add OpenAI key…"). 401 fails fast and points to Settings. |
| Wrong language transcript | Language always sent; Auto shows the detected language with one-click re-transcribe. |
| Whisper hallucination over silence | Words inside silent runs of at least 1 s are dropped at assembly. |
| LLM malformed / refused / over-eager output | Section 10, steps 2–7. Never blocks; never applies more than 50 % cuts automatically. |
| Everything cut | Preview shows "Nothing left to play"; Export disabled with the same message. |
| Cancelled export | `cancelExport()`, delete `.partial`, sheet returns to its idle state, no error alert. |
| Export failure | Delete `.partial`; show `error.localizedDescription` and the underlying `AVError` code; log it. |
| Disk full | Export: preflight `volumeAvailableCapacityForImportantUsage` against `1.2 × Σ(source bytes × keptFraction)`; warn but allow. Autosave: red "Not saved" banner with retry; artifact writes fail the job with a clear error. |
| Project file corruption | `.bak` → `recover()` from transcript headers → quarantine (section 5). Never delete. |
| Newer schema version | Open refused, file untouched. |
| Re-importing the same file | Detected by `quickHash`. Allowed (a new clip instance with a new id); the existing clip's `audio/` and `transcripts/` folders are **copied** to the new id so nothing is re-billed; toast "Already in project, transcript reused". |
| Source moved or renamed | Bookmark resolves it; stored path is updated silently. |
| Source deleted / volume unmounted | Clip marked *missing*: transcript remains viewable and editable, preview skips the clip, Export is blocked with a list of missing clips. "Locate…" accepts a file with the same `quickHash` silently; a different file only after a warning, and only if its duration is within 0.1 s. Re-checked on app activation. |
| Source modified in place | Size/hash mismatch → *changed* badge: "Source changed since transcription", offering Re-transcribe or Ignore (stores the new fingerprint). |
| Audio and video tracks of different length | Ranges clamped per track (9.3). |
| Audio track not starting at 0 | Envelope placement uses buffer timestamps (7.2). |
| Two instances of the app | Not supported; a lock file `Projects/<id>/.lock` (pid) makes the second instance open the project read-only with a notice. |
| App killed mid-transcription | Chunk cache makes it resumable; nothing is marked in progress on disk. |
| Thousands of cuts | Composition build measured in the checklist; instructions stay per clip, audio-mix ramps per cut. |

---

## 14. Implementation plan

Each milestone ends in something runnable; do not start the next until its checks pass. Unit tests accompany the Core code of each milestone.

**M0 — Scaffold.** `Package.swift`, `build.sh`, signing helper, `Info.plist`, entitlements, `main.swift` + empty `GoatlingApp` window, `Log`, `AppPaths`, `AGENTS.md`. *Check:* `./build.sh --run` opens a window; `swift test` runs one trivial test; `codesign --verify` passes.

**M1 — Library, import, joined playback.** Model types, `ProjectStore` (save/load/atomic/.bak), `SettingsStore`, `MediaProbe`, `MediaResolver`, `Thumbnailer`, `CompositionBuilder` in `.original` mode with mixed-clip support, `PlayerController`, sidebar (projects, clips, reorder, add, remove), autosave, reopen last project. Headless `probe`. *Check:* add the test video twice plus one differently sized clip, reorder, play across boundaries, quit, relaunch: identical state.

**M2 — Audio analysis, silence cuts, cleaned preview, undo.** `AudioAnalyzer`, `SilenceDetector`, `EditState`, `CutPlanner`, `TimelineMap`, `.cut` composition with de-click mix, debounced item swap, Cleaned/Original toggle, transcript view showing gap pills and "speech" spans (no words yet), manual toggle, `UndoStack`, Cleanup inspector (silence part). *Check:* silence removal on the test video plays gaplessly without clicks; toggling a gap updates within about 0.2 s; undo/redo; state survives relaunch.

**M3 — Export.** `Exporter`, export sheet, progress, cancel, disk preflight, headless `e2e --no-transcribe`. *Check:* exported duration equals `TimelineMap.outputDuration` within 0.1 s; file plays in QuickTime; cancel leaves no file.

**M4 — Settings and transcription.** `KeyStore`, Settings window, `HTTPClient` + `RateGate`, `MultipartFile`, `AudioChunkWriter`, `WhisperClient`, `TranscriptAssembler`, `ClipPipeline` stages and resume, word rendering and click-to-seek in the transcript view, current-word highlight. *Check:* transcribe the test video; kill the app mid-way on a multi-chunk run and confirm only missing chunks are uploaded afterwards; language field present in every request (log the form fields, not the key).

**M5 — Fillers and retakes.** `TextNormalizer`, `FillerDetector`, `RetakeDetector`, `DetectionRunner`, source colouring, review list, context-menu bulk actions, retake group UI. *Check:* unit tests from fixtures (below); on the test video, spot-check ten cuts by audition.

**M6 — LLM pass.** `AnthropicClient`, `LLMAnalyzer` (chunking, schema, validation), caching, inspector button and summary. *Check:* fixtures for malformed/out-of-range/over-eager responses; a live run on the test video; re-running uses the cache (no request in the log).

**M7 — SRT, missing media, polish.** `SRTWriter`, relink flow, changed-source detection, corruption recovery, lock file, keyboard shortcuts, empty states, error banners. *Check:* the full verification checklist.

**Unit test fixtures to write (Core, no network):**
- `CutPlanner`: single filler mid-phrase (speech edges snap); silence with pads; filler between two short pauses (pause collapses to 0.25 s); adjacent cuts merge; tiny kept island removed vs. widened around a kept word; cut at clip start/end; frame quantization; everything cut.
- `TimelineMap`: round trips source→output→source for kept times; cut times return `nil`/snap; multi-clip offsets; empty clip.
- `FillerDetector`: "I like it" (kept, flagged) vs ", like," (cut); "so" mid-sentence; multi-word "you know".
- `RetakeDetector`: stutter "I think I think"; "that that" allowed; false start "So the thing is / So the thing about X is…"; anaphora "We need to build X. We need to test Y." not cut; three takes keep the last; 45 s cap.
- `TranscriptAssembler`: chunk offsets; overlap trimming; hallucinated tail dropped; punctuation alignment and its fallback; segments-only response.
- `LLMAnalyzer`: valid response; indices in context lines rejected; `start > end`; over 50 % demotion; fenced JSON recovery; `max_tokens` split.
- `ProjectStore`: atomic save/load round trip; `.bak` fallback; recover from transcript headers; newer `schemaVersion` refused; manual decisions survive a `DetectionRunner` re-run.

---

## 15. Verification checklist (run before calling it done)

Test video: `/Users/fish/Tribe-Video-Cleaner/uploads/input-f2e84192-0883-4f07-8330-09a29348a2c4.mov` (H.264 1920×1080, constant 60 fps, AAC 48 kHz stereo, 461.48 s, 35 MB, English, about CompCert). Never commit it, transcripts of it, or keys.

Build and static:
- [ ] `swift build -c release` has zero warnings about concurrency; `swift test` passes.
- [ ] `./build.sh --clean --run` launches; `codesign --verify --verbose=1 build/Goatling.app` passes.
- [ ] `grep -rn "sk-" Sources Tests docs` finds no keys; `defaults read com.goatling.app` contains no keys; `stat -f %Lp ~/Library/Application\ Support/Goatling/keys/*` prints `600`.
- [ ] `otool -L build/Goatling.app/Contents/MacOS/Goatling` shows only system libraries; no ffmpeg invocation in `Sources/`.

Offline end-to-end (no keys):
- [ ] `Goatling --headless e2e <test video> --no-transcribe --out /tmp/goat-silence.mp4` prints a JSON summary with `silentRuns`, `cutCount`, `expectedDuration`; `ffprobe` duration of the output is within 0.1 s of `expectedDuration` and shorter than 461 s; video is 1920×1080.
- [ ] Listening at five cut points: no clicks, no clipped syllables.

Full end-to-end (keys set in Settings):
- [ ] Import the test video; transcription sends `language=en`; the transcript is English and starts in the right place (first word highlights in sync with speech).
- [ ] Word timing: clicking ten random words seeks to audio within about 0.1 s of the word.
- [ ] Local detection marks fillers, silences and at least plausibly-correct retakes; no bare "like"/"so" used as a real word is auto-cut.
- [ ] "Analyze with Claude" completes with `claude-haiku-5-5`; summary counts shown; low-confidence items are flagged, not cut. Run it again: no network request (cache hit).
- [ ] Toggle a word, a gap and a whole retake group; undo ×3, redo ×3; the preview follows each change in under about 0.3 s and playback resumes at the same place.
- [ ] Quit (⌘Q) and relaunch: same project, same clip order, same decisions, same transcript, **no** API calls in the log.
- [ ] Force-quit (`kill -9`) one second after a toggle; relaunch: the toggle is there or cleanly absent, the project opens, no corruption alert.
- [ ] Export MP4 (H.264 source) and MOV (HEVC): both play in QuickTime; durations match the sheet's "Cleaned length" within 0.1 s; A/V in sync at the end of the file.
- [ ] Export with SRT: cue times line up with speech in the exported file at the start, middle and end.
- [ ] Cancel an export at about 50 %: no output file, no `.partial` left behind.

Joining and odd media:
- [ ] Make variants with ffmpeg (verification only): a 720p 30 fps copy, a portrait copy with a rotation tag (`-metadata:s:v rotate=90`), a copy with no audio (`-an`), an HEVC copy. Build a project with all of them plus the original: plays continuously, letterboxed/pillarboxed correctly, right way up; exports at the canvas size; the no-audio clip is silent, not shifted.
- [ ] Re-add the same file: transcript reused, no upload in the log.

Failure handling:
- [ ] Wrong OpenAI key → one request, clear "invalid key" banner linking to Settings, no retry storm. Same for Anthropic.
- [ ] Network off during transcription → retries, then a failed job with Retry; turning the network on and pressing Retry uploads only missing chunks.
- [ ] Kill the app during a multi-chunk transcription (use a clip longer than 12 min, e.g. the test video concatenated three times with ffmpeg) → relaunch shows "Continue transcription (k of n)".
- [ ] Rename the source file in Finder → project still plays. Move it to the Trash and empty it → clip shows *missing*, export blocked, "Locate…" with a copy restores it.
- [ ] Corrupt `project.json` by hand (truncate it) → the app opens from `.bak`; delete `.bak` as well and truncate again → the project is recovered from transcript headers, and the broken file is in `Quarantine/`.
- [ ] Set `"schemaVersion": 99` → open refused, file unchanged.

Performance (test video, release build):
- [ ] Audio analysis under 3 s; composition rebuild under 50 ms with every detector enabled; transcript view scrolls smoothly; memory stays flat while toggling 100 times.


## Phase 5c — source blade walls and part decisions

`EditState.splits[clipID]` stores sorted source seconds. Optional parallel `splitIDs[clipID]` holds positive integer wall IDs, preserved while moving or inserting before a wall. Both decode to empty when absent. Positions without IDs receive deterministic IDs on decode; edits sort positions and IDs together. IDs are allocated above current walls and retained part decisions, so a referenced identity is never recycled. No schema bump or cached transcript rewrite is required.

The effective Phase 5 partition is subdivided **after** energy/word timing resolution. `TokenID.part(base, leftWallID)` encodes as `p<ID>:<base>` (e.g. `p7:w12`). A leading fragment uses key `0`; later fragments of the same base pause use `-1`, `-2`, etc. Positive keys identify the wall to the part's left, independent of its array position. Base IDs remain immutable. Part state resolves the base marks/manual decision, replacing its manual decision only when that part has its own explicit keep/cut. Detector reruns do not overwrite part manual decisions.

Walls remain source-anchored through timing refinement. The owning base token scopes each part decision: a wall that enters another word does not transfer the old word's override to it. A split too close to a newly refined edge is dormant until it can leave at least 20 ms on each side. Leading parts follow the base's leading fragment; fragmented-pause leading keys depend on fragment order. Ordinary edge drags clamp at internal blade walls plus 20 ms rather than swallowing them. Full transcript replacement or energy-run reidentification clears the corresponding part decisions alongside the existing base decisions, using the existing explicit reset/backup flows; ordinary timing refinement does not.

Remove split merges with the left part's effective decision. Different decisions produce an explicit merged manual decision; matching decisions preserve the left inheritance/manual choice. Other parts retain identity. Removing a final split normally transfers the result to the base token. For a fragmented pause, a leading part override can remain without an internal wall so merging one fragment cannot change another. These retained leading identities are included in the partition cache key; changing only a part's keep/cut value does not otherwise rebuild geometry.

CutPlanner excludes split pieces from automatic padding/snapping/short-island operations and applies their decisions at shared, nearest-frame-rounded walls. Kept unsplit speech (including conservative overlapping-ASR protection) remains protected outward to frame boundaries; this safety constraint can shorten a blade cut at an unsplit neighbour. A 20 ms source part can round to zero duration at a low frame rate. Legacy free-range cuts retain their existing explicit precedence. SRT emits a word once if any part survives and intersects the output map, using edited text. Script dividers divide graphemes in proportion to part duration; they are visual editing aids, not phoneme alignment, cached transcript changes or subtitle characters.
