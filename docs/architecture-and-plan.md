# OpenRally Architecture & Implementation Plan

OpenRally is an MIT-licensed, user-owned iOS 18+ and watchOS 11+ single-camera tennis recording, dead-time slicing, ball-tracking, and Apple Watch scoring app paired with a decoupled Python evaluation and training loop.

This document defines the v1 system architecture, thermal and storage reliability model, multi-signal slicing and ball-tracking ablation design, CoreML/ANE optimization checklist, Match Sidecar v1 schema, and phased roadmap.

---

## 1. Product Principles & System Overview

OpenRally is designed around five non-negotiable constraints:

1. **Capture-first, process-later:** Recording match video outdoors in direct sunlight is thermally constrained. Capture runs zero neural networks; all heavy CV and slicing run post-match with thermal backoff and checkpointing.
2. **Never lose match footage:** Recordings stage as finalized 60-second `.mov` chunks and automatically persist both raw footage and sliced reels to an `OpenRally` album in Apple Photos before staging cleanup.
3. **Ablation as a first-class feature:** Both dead-time slicing (`watch-only`, `audio-only`, `motion-only`, `fused`) and ball tracking (`none`, `classical-motion-color`, `wasb-coreml`) are pluggable and recorded in a structured Match Sidecar bundle so improvements are measured rather than guessed.
4. **Tennis-only v1, multi-sport ready:** Scoring and court geometry ship for tennis behind an extensible `MatchRules` protocol so padel, pickleball, and badminton plug in later without rewriting capture or sync.
5. **Strict permissive licensing:** OpenRally code is MIT-licensed. External ML backbones and weights are vetted for permissive licenses (MIT / Apache-2.0); AGPL-3.0, proprietary, and unlicensed repos are excluded.

### System Architecture

```mermaid
flowchart TB
    subgraph Watch["OpenRallyWatch (watchOS 11+)"]
        WUI["Glanceable Score HUD\n(Point Won/Lost + Undo)"]
        WEngine["TennisMatchEngine\n(OpenRallyCore)"]
        WQueue["OfflineEventQueue\n(UUID dedup + seq)"]
        WClock["ClockOffsetEstimator\n(RTT NTP ping/pong)"]
        WUI --> WEngine --> WQueue
    end

    subgraph iOS["OpenRallyiOS (iOS 18+)"]
        Capture["SegmentedCapturePipeline\n1080p60 HEVC · 60s .mov chunks\nSun-safe dimmed OLED HUD"]
        Photos["PhotosLibraryStore\n'OpenRally' Album\n(Raw + Sliced Export)"]
        Sidecar["MatchSidecar Bundle\nmatch.sidecar.json + tracks/*.jsonl"]
        Post["Post-Match Batch Pipeline\nAVAssetReader -> Bounded Actor Queue\nProcessInfo.thermalState Checkpointing"]
        Slicer["Multi-Signal Rally Slicer\nWatch + vDSP Audio + Court-ROI Motion"]
        Tracker["BallTrackingEngine\nnone | classical | wasb-coreml"]
        Player["Lean Review Player\nRally Jump · Auto-Skip Dead Time\nScore & Track Overlay · Export"]

        Capture --> Photos
        Capture --> Sidecar
        Capture --> Post
        Post --> Slicer --> Tracker --> Sidecar
        Sidecar --> Player
        Player --> Photos
    end

    subgraph Core["Packages/OpenRallyCore (Pure Swift 6)"]
        CoreMods["Scoring · WatchSync · Sidecar\nAudioHitDetector (vDSP) · RallyIntervalFuser\nClassicalBallTracker · WASBHeatmapDecoder"]
    end

    subgraph ML["ml/ (Python 3.11+ Eval & CoreML Loop)"]
        Convert["convert_wasb.py\nWASB-SBDT PyTorch -> BallTracker.mlpackage"]
        Eval["ablation_eval.py\nSidecar JSON/JSONL -> Ablation Tables"]
    end

    WQueue -- "WCSession sendMessage +\ntransferUserInfo fallback" --> Sidecar
    WClock <--> Sidecar
    Core -. "Shared Library" .-> Watch
    Core -. "Shared Library" .-> iOS
    Sidecar -- "Export Bundle" --> Eval
    Convert -- ".mlpackage" --> Tracker
```

---

## 2. On-Device Media & Thermal Reliability Design

### Why Live-CV Tennis Apps Overheat and Lose Footage

Running 1080p60 camera capture, hardware HEVC encoding, continuous 60fps neural-network inference, and peak outdoor display brightness simultaneously pushes an iPhone mounted on a sunlit back fence into `.serious` / `.critical` thermal states within 10–25 minutes. When iOS jetsam terminates an app holding a single open `AVAssetWriter` file, the MP4/MOV `moov` atom is never finalized and the entire match is lost.

### OpenRally's Reliability Architecture

1. **60-Second Crash-Safe Segmented Staging (`AVAssetWriter`):**
   - Video is recorded at **1080p60 HEVC** (default, preserving 10-bit HDR metadata where available) into rolling 60-second `.mov` segments stored in the app's match staging directory.
   - Each completed segment finalizes its container cleanly and appends a `VideoSegmentRecord` (`index`, `filename`, `startOffsetSeconds`, `durationSeconds`, `byteSize`, `finalized: true`) to `match.sidecar.json`.
   - Worst-case crash or battery depletion loses only the in-progress `<60s` tail rather than the whole match.
2. **Sun-Safe Dimmed Recording HUD:**
   - During capture, the UI drops into a minimal warm-dark OLED scrim (`#0B0A08`) with low brightness and a compact score/segment status indicator. Zero CoreML models execute during capture.
3. **Automatic Camera Roll Persistence (`OpenRally` Album):**
   - On match stop (or crash recovery on next launch), finalized segments are stitched losslessly via `AVMutableComposition` and saved to a dedicated `OpenRally` `PHAssetCollection` album in Photos.
   - Sliced highlight reels are exported to the same album using passthrough/hardware HEVC export. Staging chunks are purged only after Photos reports verified asset creation.
4. **Thermal-Aware Resumable Post-Match Processing:**
   - Frame decoding uses `AVAssetReader` (`kCVPixelFormatType_32BGRA` or bi-planar YpCbCr) feeding a **bounded Swift actor queue (5–10 frames in-flight)** to cap memory and prevent jetsam OOM.
   - The batch runner continuously observes `ProcessInfo.processInfo.thermalState`:
     - `.nominal` / `.fair`: Run full configured stride (e.g., 60fps or step=2 30fps on active intervals).
     - `.serious`: Step down processing stride (e.g., 20–30fps) and yield between batches.
     - `.critical`: Pause cleanly, flush processed intervals/observations and a resume cursor to disk, and notify the user to cool the device before resuming.
5. **Coarse-to-Fine Compute Savings (60–75% Frame Reduction):**
   - Amateur tennis matches consist of **~70–80% dead time** (ball pickup, towel breaks, changeovers).
   - OpenRally runs fast dead-time slicing first (Watch markers + `vDSP` audio + 2–5 FPS court-ROI motion) and schedules the ball-tracking engine **only over candidate active-play intervals** (plus configurable margin), cutting total CoreML inference time and battery burn by ~3–4×.

---

## 3. Watch Connectivity & Offline-Resilient Sync

When the iPhone is mounted behind the baseline fence (15–30 m away) and the player walks to the far side of the court, Bluetooth LE reachability drops routinely.

- **Glanceable Scorer Only (v1):** The Watch app exposes only point outcome (`Me` / `Opponent`), `Undo`, and live score/server display—no shot-type tagging friction between points.
- **Dual-Channel Durable Delivery:** Point taps are persisted immediately in `OfflineEventQueue` (assigned a `UUID` and monotonic `sequenceNumber`), sent via `WCSession.sendMessage` when reachable, and queued via `transferUserInfo` as a guaranteed background fallback. Reconnecting from the far baseline reconciles queued events deterministically with UUID deduplication and undo replay.
- **Clock Alignment (`ClockOffsetEstimator`):** Periodic lightweight `.clockPing` / `.clockPong` exchanges compute an RTT-filtered NTP-style `clockOffsetSeconds` between Watch and iPhone clocks so every `WatchPointEvent` maps accurately onto the recording timeline.

---

## 4. Multi-Signal Rally Slicing & Ablation Matrix

OpenRally v1 replaces fiddly mobile trim handles with **automatic rally interval generation + simple per-rally include/exclude toggling**. Every slicing run is parameterized by `SlicingAblationConfig` and logged to `match.sidecar.json` so different signal combinations can be ablated directly on real matches.

| Preset (`signalConfig`) | Active Signals | How Rally Bounds Are Derived | Primary Strength | Primary Failure Mode | Compute Cost |
|---|---|---|---|---|---|
| `watch-only` | `watchMarker` | Anchor each `WatchPointEvent` end timestamp with a configurable pre-point lookback window and post-point padding. | Zero adjacent-court interference; exact point-to-score alignment. | Missed/delayed taps; requires wearing Apple Watch; fixed lookback can clip very long rallies. | Negligible (<1 ms) |
| `audio-only` | `audioHit` | `Accelerate` (`vDSP`) 1.5–8 kHz bandpass -> 10 ms RMS envelope -> rolling median + MAD adaptive threshold -> 250 ms refractory peaks; bridge gaps `< maxGapBridgeSeconds`. | Works without Watch; fast pure-CPU DSP; accurate start/end bounds on isolated courts. | Adjacent-court racket hits and wind gusts trigger false active segments. | Very low (~10–50× real-time) |
| `motion-only` | `courtMotion` | Sample masked 4-corner `CourtROI` at 2–5 FPS for frame-diff motion energy / Apple Vision player occupancy. | Rejects empty court, changeovers, and adjacent courts outside ROI. | Players walking briskly inside court to collect balls can look active. | Low (~5–15× real-time) |
| `fused` | `watchMarker` + `audioHit` + `courtMotion` (+ optional `ballTrack`) | Combines available signals with confidence weighting, hysteresis (e.g., audio bursts gated by `CourtROI` activity), Watch-anchored rally end snaps, gap bridging, and pre/post padding. | Rejects neighbor-court audio bleed while preserving exact serve start and point end. | Requires calibrated `CourtROI` (one-time 4-corner tap) for best spatial gating. | Low–Moderate |

---

## 5. Pluggable Ball-Tracking Architecture & Evaluation Plan

### Tracker Backends (`BallTrackingEngine`)

All trackers implement the `Sendable` `BallTrackingEngine` protocol in `OpenRallyCore` and emit normalized `BallObservation` JSONL records:

| Backend ID | Implementation | Dependencies / Size | Purpose in Ablation Ladder |
|---|---|---|---|
| `none` | `NoneBallTracker` (`OpenRallyCore`) | Zero | Measures pure slicing/export baseline and pipeline overhead. |
| `classical-motion-color` | `ClassicalBallTracker` (`OpenRallyCore`) | Zero (pure Swift) | Honest classical baseline: `CourtROI` masking + temporal frame differencing + tennis-ball yellow-green HSV/RGB scoring + 2D constant-velocity Kalman filter + track continuity filter. |
| `wasb-coreml` | `CoreMLWASBTracker` (iOS) + `WASBHeatmapDecoder` (`OpenRallyCore`) | `BallTracker.mlpackage` (~3 MB FP16, ~1.48M params) | Primary v1 neural tracker based on MIT-licensed **WASB-SBDT** (4-stage HRNet, 3×288×512 -> Gaussian heatmap decoded via `vDSP_maxvi`). |
| `wasb-motion-attention-coreml` *(M2)* | Fine-tuned WASB + TrackNetV4 motion-attention prompt | ~3 MB FP16 | Domain-adapted model trained on OpenRally's amateur 60fps fence-camera dataset (+2 learnable params from MIT TrackNetV4). |

### License Hygiene & Model Selection Rationale

- **Approved (Permissive MIT / Apache-2.0):**
  - `nttcom/WASB-SBDT` (**MIT**, ~1.48M params, Tennis F1 **95.6%** step=1 / **94.0%** step=3 @ $\tau=4\text{ px}$ on 288×512) — 7× smaller than TrackNetV2 (~10.7M params) and ideal for ANE memory bandwidth.
  - `AR4152/TrackNetV4` (**MIT**, +2-param motion-attention prompt, Tennis F1 **97.5%** game-split / **97.0%** clip-split) — planned M2 enhancement on top of WASB.
  - `qaz812345/TrackNetV3` (**MIT**, 8-frame + background U-Net + InpaintNet, Badminton F1 **98.56%**) — reference for offline trajectory inpainting.
  - `AugustRushG/TOTNet` (**MIT**, 3D-conv occlusion tracking, RMSE 7.19, occluded acc 0.80) — reference for occlusion augmentation & visibility-weighted loss.
  - `RF-DETR` / `YOLOX` (**Apache-2.0**) — permissive options if single-frame player/racket detection is ever needed beyond Apple Vision.
- **Excluded (Do NOT vendor code or weights):**
  - `Ultralytics` YOLOv8/v11 (**AGPL-3.0** — incompatible with MIT App Store distribution without commercial license).
  - `thaonan/TrackNetV5-SDK` (**Proprietary**, Shanghai Code Zero Sports Tech — academic study only).
  - `yastrebksv/TennisProject`, `TennisCourtDetector`, `TrackNet`, `Gi-gigi/TrackNetV6`, `kzheng18/court-vision`, `jhsgumban/tennis-hit-clipper` (**No upstream LICENSE file** — all rights reserved by default).

### Evaluation Metrics & Domain-Gap Safeguards

Academic tennis datasets (e.g., TrackNet 19,835-frame Universiade 30fps broadcast set) come from high elevated TV cameras. Amateur iPhone footage is mounted at low fence/tripod height at 60fps, causing severe far-court shrinkage (1–3 px balls) and background hazards. OpenRally's `ml/ablation_eval.py` therefore tracks:

1. **Ball-Tracking Metrics:**
   - **Precision, Recall, F1@$\tau$:** Standard Euclidean threshold $\tau = 4\text{ px}$ at $512 \times 288$ reference resolution (also configurable for $\tau = 5\text{ px}$).
   - **PR-AUC (Average Precision):** Primary threshold-free metric. ROC-AUC is avoided because massive True Negative pixel/frame counts inflate ROC curves on tiny-object detection.
   - **Localization RMSE (px):** Root mean square error on matched true positives.
   - **Occluded Recall:** Recall specifically on partially/fully occluded ground-truth frames (visibility class 3).
   - **Per-Category False-Positive Breakdown:** Explicit FP counts for `shoes` (moving white shoes/socks), `adjacent_court` (balls on neighboring courts), `court_line` (lines & net tape), `cloud_glare` (sunlit clouds/specular flashes), and `other`.
2. **Rally-Slicing Metrics:**
   - **Rally Temporal IoU:** Intersection-over-union between predicted active intervals and ground-truth rallies.
   - **Active-Play Recall:** Fraction of true rally time retained (high priority—users forgive 2s of extra dead time far more than a clipped winner).
   - **Dead-Time Leakage Ratio:** Fraction of true dead-time seconds erroneously retained in the sliced reel.
   - **Dead-Time Removed Ratio:** Total fraction of raw match duration stripped out.
3. **System Metrics:** Per-frame latency (`ms/frame`), total processing elapsed time, peak memory, and thermal state transitions.

---

## 6. CoreML & Apple Neural Engine (ANE) Optimization Checklist

Before shipping any `.mlpackage` inside `OpenRallyiOS`, verify every item below:

- [ ] **Three separate `ImageType` (`CVPixelBuffer`) inputs, concatenated inside MIL:** Export `frame_prev`, `frame_curr`, and `frame_next` as three `coremltools.ImageType(shape=(1, 3, 288, 512), scale=1/255.0)` inputs and fuse via `torch.cat(..., dim=1)` inside the model wrapper. Avoid CPU-side `MLMultiArray` packing in Swift (which costs 5–15 ms/frame and breaks zero-copy IOSurface ANE transfers).
- [ ] **Zero `ConvTranspose2d` layers in the decoder:** Audit with `ml/convert_wasb.py --strict-ane`. Any `ConvTranspose2d` with unsupported strides/padding can silently fall back to CPU/GPU on ANE (2–5× latency penalty). Replace with `Upsample(bilinear/nearest) + Conv2d` during training/refactoring.
- [ ] **Static shapes & `MLProgram` targeting iOS 18:** Fixed `(1, 3, 288, 512)` spatial shapes; no dynamic resizing or runtime meshgrids.
- [ ] **FP16 baseline + optional per-channel INT8 quantization:** Convert with `compute_precision=ct.precision.FLOAT16` (~3 MB for WASB). Test `w8a16` / `w8a8` per-channel quantization via `coremltools.optimize.coreml` on A17 Pro / A18 devices while verifying F1@4px drop stays `< 0.5%`.
- [ ] **Verify ~100% ANE dispatch:** Inspect `.mlpackage` in Xcode's **Core ML Performance Report** and verify at runtime via `MLComputePlan`. Target **2–6 ms/inference** on iPhone 14/15/16 Pro.
- [ ] **Asynchronous model loading & warmup:** Instantiate `MLModel(contentsOf:configuration:)` with `computeUnits = .all` off the main thread so first-launch ANE specialization never stalls the UI.
- [ ] **Vectorized heatmap decoding:** Run `WASBHeatmapDecoder` using Accelerate `vDSP_maxvi` over the `288×512` output plane rather than nested Swift pixel loops.

---

## 7. Match Sidecar Schema (v1) — Swift ↔ Python Contract

Each recorded match produces a self-contained exportable bundle directory:

```text
OpenRally_Match_<UUID>/
├── sidecar.json                       # MatchSidecar (schemaVersion = 1); ml/ablation_eval.py also accepts match.sidecar.json or *_sidecar.json
├── tracks_none.jsonl                  # BallObservation JSONL (or tracks/<backend>.jsonl)
├── tracks_classical-motion-color.jsonl
├── tracks_wasb-coreml.jsonl
└── ground_truth/                      # Optional human-verified eval labels
    ├── ball_gt.jsonl
    └── rallies_gt.jsonl
```

### `match.sidecar.json` (camelCase JSON matching `OpenRallyCore`)

```json
{
  "schemaVersion": 1,
  "matchID": "8F3C2B10-4D2E-4A7B-9C1A-2E4F5A6B7C8D",
  "createdAt": "2026-12-26T18:00:00Z",
  "sport": "tennis",
  "captureConfig": {
    "width": 1920,
    "height": 1080,
    "fps": 60,
    "codec": "hevc",
    "segmentDurationSeconds": 60
  },
  "segments": [
    {
      "index": 0,
      "filename": "seg_0000.mov",
      "startOffsetSeconds": 0.0,
      "durationSeconds": 60.0,
      "byteSize": 94371840,
      "finalized": true
    }
  ],
  "courtROI": {
    "topLeft": { "x": 0.22, "y": 0.28 },
    "topRight": { "x": 0.78, "y": 0.28 },
    "bottomRight": { "x": 0.94, "y": 0.88 },
    "bottomLeft": { "x": 0.06, "y": 0.88 }
  },
  "watchEvents": [
    {
      "id": "11111111-2222-3333-4444-555555555555",
      "matchID": "8F3C2B10-4D2E-4A7B-9C1A-2E4F5A6B7C8D",
      "winner": "me",
      "watchTimestamp": 1798308042.5,
      "monotonicUptime": 4215.2,
      "sequenceNumber": 1,
      "isUndo": false
    }
  ],
  "slicingRuns": [
    {
      "summary": {
        "backendID": "none",
        "signalConfig": "fused",
        "elapsedMilliseconds": 412.5,
        "framesProcessed": 7200,
        "detectionsCount": 18,
        "activeDurationSeconds": 34.0,
        "deadTimeRemovedRatio": 0.7167
      },
      "intervals": [
        {
          "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
          "startSeconds": 10.0,
          "endSeconds": 19.5,
          "confidence": 0.92,
          "contributingSignals": ["watchMarker", "audioHit", "courtMotion"],
          "pointEventID": "11111111-2222-3333-4444-555555555555",
          "isIncluded": true
        }
      ]
    }
  ],
  "trackingRuns": [
    {
      "summary": {
        "backendID": "wasb-coreml",
        "signalConfig": "fused",
        "elapsedMilliseconds": 1240.0,
        "framesProcessed": 2040,
        "detectionsCount": 1890,
        "activeDurationSeconds": 34.0,
        "deadTimeRemovedRatio": 0.7167
      },
      "observationsFile": "tracks/wasb-coreml.jsonl"
    }
  ],
  "selectedRallyIDs": ["AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"],
  "clockOffsetSeconds": 0.042
}
```

### `tracks/<backend>.jsonl` (One `BallObservation` JSON object per line)

```json
{"frameIndex": 600, "timestampSeconds": 10.0, "normalizedX": 0.482, "normalizedY": 0.315, "confidence": 0.94, "isInterpolated": false}
```

### Optional `ground_truth/` Labels (for `ml/ablation_eval.py`)

- `ground_truth/ball_gt.jsonl`: `{"frameIndex": 600, "visible": true, "visibilityClass": 1, "normalizedX": 0.481, "normalizedY": 0.316}` (plus optional `"distractorZones": [{"category": "shoes", "normalizedX": 0.31, "normalizedY": 0.74, "radiusNormalized": 0.03}]` for automatic FP categorization).
- `ground_truth/rallies_gt.jsonl`: `{"startSeconds": 10.5, "endSeconds": 18.8}`.

---

## 8. Phased Milestone Roadmap

### M0 — End-to-End Foundation & Zero-Training Demos *(Current Milestone)*
- Pure Swift 6 `OpenRallyCore` (`Scoring`, `WatchSync`, `Sidecar`, `AudioHitDetector`, `RallyIntervalFuser`, `NoneBallTracker`, `ClassicalBallTracker`, `WASBHeatmapDecoder`, `OpenRallyThemeTokens`).
- Native `OpenRallyiOS` segmented 1080p60 recorder, sun-safe dimmed HUD, `OpenRally` Photos persistence, 4-preset dead-time slicer, lean review player (rally jump + auto-skip dead time + score/overlay toggle), and Sidecar export.
- Native `OpenRallyWatch` glanceable scorer + `OfflineEventQueue` + `ClockOffsetEstimator`.
- Python `ml/` tooling (`pyproject.toml`, `convert_wasb.py`, `ablation_eval.py --self-test`).
- **Exit Criteria:** All `swift test` checks pass, iOS & watchOS targets build cleanly, `ablation_eval.py --self-test` verifies end-to-end metrics, and a recorded match can be sliced and exported without any downloaded neural weights.

### M1 — WASB CoreML Integration & Real-Match Baseline Ablation
- Convert MIT `nttcom/WASB-SBDT` (`wasb_tennis_best.pth.tar`) into `BallTracker.mlpackage` using `ml/convert_wasb.py` (3× `ImageType` inputs, FP16, ANE audit).
- Profile on iPhone 15/16 Pro with Xcode Core ML Performance Report & `MLComputePlan` (target `<6 ms/frame` on ANE).
- Wire `CoreMLWASBTracker` into post-match batch runner (active intervals only + thermal checkpointing).
- Run first real-court ablation on 5+ amateur matches comparing `none` vs `classical-motion-color` vs `wasb-coreml` and `watch-only` vs `audio-only` vs `motion-only` vs `fused`.

### M2 — Amateur Fence-Camera Eval Set & Domain Fine-Tuning
- Curate a permissively licensed (CC0/MIT) OpenRally fence/tripod 60fps eval benchmark spanning hard/clay/indoor courts, backlighting, and multi-court backgrounds—bootstrapped directly from OpenRally Match Sidecar bundles.
- Fine-tune WASB-SBDT on amateur footage, optionally integrating TrackNetV4's +2-param MIT motion-attention prompt and TOTNet-style occlusion augmentation to cut far-court FN and shoe/adjacent-court FP.
- Quantize (`w8a16` / `w8a8`) and verify against the M1 baseline using `ml/ablation_eval.py`.

### M3 — Court Homography, Bounce Detection & Multi-Sport Expansion
- Train a clean-room MIT 14-keypoint court detector (replacing manual 4-corner ROI) + RANSAC homography into court meters.
- Add a lightweight scale-free trajectory bounce classifier (GBDT / 1D-CNN on normalized kinematics) for bounce markers and approximate in/out review.
- Add optional Apple Watch `CMBatchedSensorManager` wrist-swing timestamps as a 5th slicing signal and extend `MatchRules` to padel and pickleball.
