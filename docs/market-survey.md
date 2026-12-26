# OpenRally Market Survey: Open-Source SwingVision Alternatives & Ecosystem

> **Scope:** Fact-finding survey across GitHub, HuggingFace, Reddit (`r/10s`), Talk Tennis, Hacker News, and indie/agentically coded 2025–2026 projects covering single-camera racket-sport tracking, dead-time/rally slicing, and Apple Watch tennis scorekeeping.

---

## Executive Verdict

**No viable open-source iOS + Apple Watch alternative to SwingVision exists today.**

The open-source ecosystem is fragmented into four disconnected silos, with **zero** repositories combining mobile capture persistence, dead-time slicing, single-camera ball tracking, and Apple Watch scoring:

1. **One early on-device iOS/CoreML CV prototype** ([AtomGradient/Swing](https://github.com/AtomGradient/Swing)), which proves WASB/HRNet + Apple Vision runs natively on iPhone, but lacks crash-safe recording persistence, dead-time slicing, Apple Watch scorekeeping, and an evaluation harness.
2. **A wave of 2025–2026 local desktop/CLI rally slicers** ([iroblesrazzaq/RallyClip](https://github.com/iroblesrazzaq/RallyClip), [bobobo2026/tennis-evolution](https://github.com/bobobo2026/tennis-evolution), [nematatu/rallycut](https://github.com/nematatu/rallycut), [jhsgumban/tennis-hit-clipper](https://github.com/jhsgumban/tennis-hit-clipper)), none of which run on iOS or integrate with Apple Watch.
3. **Dozens of offline Python CV/ball-tracking pipelines** ([ArtLabss/tennis-tracking](https://github.com/ArtLabss/tennis-tracking), [abdullahtarek/tennis_analysis](https://github.com/abdullahtarek/tennis_analysis), [yastrebksv/TennisProject](https://github.com/yastrebksv/TennisProject), plus pickleball/padel YOLO & TrackNet repos), mostly academic or tutorial code tuned for elevated broadcast TV cameras rather than amateur fence/tripod mounts.
4. **A handful of small Apple Watch scorekeepers** ([EMRahman/DeuceMate](https://github.com/EMRahman/DeuceMate), [AustinConlon/Deuce](https://github.com/AustinConlon/Deuce), [yowmamasita/Padel-Scorer](https://github.com/yowmamasita/Padel-Scorer)), none linked to camera recording or video timelines.

**Strategic Recommendation:** Build **OpenRally greenfield** as an **MIT-licensed, user-owned native iOS + watchOS app** paired with a **decoupled Python eval/training loop**, while selectively adopting proven architectural patterns (CoreML multi-frame conversion, multi-signal rally slicing, lossless HDR-preserving segment export, and offline-resilient `WatchConnectivity` sync) from permissive repositories.

---

## Coverage Matrix vs. OpenRally's 4 Core Requirements

*Requirements:* **(1)** Single-camera ball-tracking · **(2)** Camera Roll / Photos persistence · **(3)** Video slicing / dead-time removal · **(4)** Apple Watch point scoring.

| Project | Platform | License | Popularity / Activity | Req 1: Ball Tracking | Req 2: Photos Persistence | Req 3: Dead-Time Slicing | Req 4: Apple Watch Scoring |
|---|---|---|---|---|---|---|---|
| [AtomGradient/Swing](https://github.com/AtomGradient/Swing) *(TennisVision)* | iOS (Swift + Python scripts) | MIT *(component wrappers/models)* | Niche / recent edge-AI suite | **Yes** (WASB/HRNet CoreML) | Partial (imports from `PHPhotoLibrary`; raw capture save unverified) | No | No |
| [iroblesrazzaq/RallyClip](https://github.com/iroblesrazzaq/RallyClip) | macOS Apple Silicon (`.dmg`) + Python | **AGPL-3.0** | ~54 stars, ~353 commits, active 2025–2026 | No (uses player/court/pose signals) | No (local MP4 files/folders) | **Yes** (auto + manual boundary UI, clips, CSV) | No |
| [bobobo2026/tennis-evolution](https://github.com/bobobo2026/tennis-evolution) | Python CLI + local Web UI + MCP | **MIT** | ~0 stars, ~31 commits, 2026 (agentic) | No (imports timestamps / `sliceapp`) | No (preserves iPhone 10-bit HDR via FFmpeg) | **Partial** (lossless `-c copy` reel builder + overlays) | No |
| [nematatu/rallycut](https://github.com/nematatu/rallycut) *(badminton)* | Python CLI (`onnxruntime` + FFmpeg) | **MIT** | Active 2025–2026 | No *(deliberately skips brittle ball tracking)* | No (video files) | **Yes** (~13 MB ONNX biomechanics + 4-band audio + geometry) | No |
| [jhsgumban/tennis-hit-clipper](https://github.com/jhsgumban/tennis-hit-clipper) | Python CLI (`SciPy` + FFmpeg) | Unspecified | Small personal utility | No | No | **Yes** (audio band-pass + adaptive MAD hits) | No |
| [zanyaziz/TennisHighlights](https://github.com/zanyaziz/TennisHighlights) | Python (local Mac/PC) | None detected | 1+ stars | No | No | **Yes** (dual `librosa` audio + court-mask frame diff) | No |
| [lwc-alex/tennis-rally-detector](https://github.com/lwc-alex/tennis-rally-detector) | Python (YOLOv8) | **MIT** | Small repo | Partial (YOLOv8 ball presence) | No | **Yes** (ball-presence state machine + longest rallies) | No |
| [ArtLabss/tennis-tracking](https://github.com/ArtLabss/tennis-tracking) | Python (offline) | **The Unlicense** | ~730 stars, maintained 2021–2024 | **Yes** (TrackNet/YOLO + bounce) | No | No | No |
| [abdullahtarek/tennis_analysis](https://github.com/abdullahtarek/tennis_analysis) | Python (offline) | **None** | ~918 stars, ~2 commits (tutorial) | **Yes** (YOLOv5/v8 + CNN court) | No | No | No |
| [yastrebksv/TennisProject](https://github.com/yastrebksv/TennisProject) | Python (offline) | **None** | ~247 stars | **Yes** (TrackNet + CatBoost bounce) | No | No | No |
| [EMRahman/DeuceMate](https://github.com/EMRahman/DeuceMate) | watchOS + iOS (SwiftUI) | Open-source *(verify root)* | ~1 star, recent App Store companion | No | No | No | **Yes** (tennis & padel + iPhone sync + HealthKit) |
| [AustinConlon/Deuce](https://github.com/AustinConlon/Deuce) | watchOS + iOS (Swift) | Verify root | Small OSS project | No | No | No | **Yes** (tennis scorekeeper) |
| [yowmamasita/Padel-Scorer](https://github.com/yowmamasita/Padel-Scorer) | watchOS (Swift) | Verify root | ~1 star | No | No | No | **Yes** (padel only) |
| [rialonsom/LocalTennis](https://github.com/rialonsom/LocalTennis) | iOS (SwiftUI + ActivityKit) | Unspecified | Small OSS project | No | No | No | Planned (Live Activities / Dynamic Island today) |
| [michaelfalco/SwingCounter](https://github.com/michaelfalco/SwingCounter) | watchOS + Python | None detected | 5 stars | No | No | No | Partial (CoreMotion IMU swing counter, not score) |

---

## Detailed Breakdown by Category

### 1. On-Device iOS / CoreML SwingVision Prototypes

* **[AtomGradient/Swing](https://github.com/AtomGradient/Swing) (TennisVision)**
  * **Architecture:** 100% on-device iOS written in SwiftUI using `AVCaptureSession`, `PHPhotoLibrary` video import, CoreML `.mlprogram` (`compute_units = .all` targeting the Apple Neural Engine), and Apple Vision for 12-joint body pose estimation. Runs a WASB (HRNet) 3-frame stacked input (9 channels) into `BallTracker.mlpackage`, extracting peak coordinates from the sigmoid heatmap via Accelerate (`vDSP_maxvi`), alongside `CourtDetector.mlpackage`. Includes Python conversion scripts (`Scripts/convert_wasb.py`, `Scripts/convert_court_detector.py`).
  * **Strengths:** Concrete proof that WASB/HRNet ball tracking + `vDSP_maxvi` decoding + Apple Vision pose runs live on iPhone; clean `[0, 1]` normalized coordinate pipeline.
  * **Gaps:** Live-overlay demo only—lacks crash-safe match capture persistence to Camera Roll, dead-time slicing, Apple Watch scorekeeping, and any quantitative evaluation or model-tuning harness.
* **Apple Vision Trajectory References:** [MIZUNO-CORPORATION/IdentifyingBallTrajectoriesinVideo](https://github.com/MIZUNO-CORPORATION/IdentifyingBallTrajectoriesinVideo) and Apple's WWDC *Building a Feature-Rich App for Sports Analysis* sample demonstrate ROI handling and `VNDetectTrajectoriesRequest` coordinate mapping, though Apple's built-in trajectory detector alone struggles with small, fast-moving, occluded far-court tennis balls.

### 2. Open-Source Dead-Time Removal & Rally-Slicing Tools (2025–2026 Indie & Agentic)

* **[iroblesrazzaq/RallyClip](https://github.com/iroblesrazzaq/RallyClip)** ([rallyclip.app](https://rallyclip.app)) — *AGPL-3.0, ~54 stars, ~353 commits*
  * **Architecture:** Local macOS Apple Silicon app (`pywebview` + Python `uv` + PyTorch/Ultralytics + ONNX/CoreML runtime). Combines YOLO near/far player window filtering, court detection, and temporal pose/convnet signals to find point boundaries. Supports manual boundary review/edits and exports continuous highlight videos, individual point clips, or CSV timestamps.
  * **Strengths:** Most mature open-source tennis dead-time remover; strong post-match review UX.
  * **Gaps:** **AGPL-3.0 copyleft** (incompatible with MIT code reuse); macOS desktop post-match only; no iOS capture, no Watch scoring, and no ball-trajectory analytics.
* **[bobobo2026/tennis-evolution](https://github.com/bobobo2026/tennis-evolution)** — *MIT, ~31 commits, 2026 (agentically built)*
  * **Architecture:** Local-first Python + FFmpeg pipeline with a zero-dependency web UI (`http.server`) and an MCP server / Claude Code skills. Uses lossless keyframe-aligned cuts (`-c copy`), preserves iPhone 10-bit HDR color tags, and burns Pillow PNG corner overlays (hit counts, wall clock, source timestamps).
  * **Strengths:** Directly tackles real iPhone video pitfalls (10-bit HDR preservation, zero-loss cutting) and modern agent-friendly tooling.
  * **Gaps:** Depends on external or manual highlight intervals (JSON, text, or `sliceapp`) rather than built-in ball/rally detection; desktop/CLI only.
* **[nematatu/rallycut](https://github.com/nematatu/rallycut)** — *MIT, active 2025–2026*
  * **Architecture:** Local Python CLI (`onnxruntime` + `numpy` + FFmpeg) targeting badminton. Deliberately skips brittle frame-by-frame shuttlecock tracking in favor of a **~13 MB ONNX model** fusing 5 Hz player biomechanics, 4-band audio onsets, and scene geometry. Outputs `match.rallies.mp4` + `match.rallies.json` with configurable `--before`/`--after` padding and filters out warmups, pickups, spectators, court moppers, and replays.
  * **Strengths:** Best architectural lesson in the market—lightweight multi-signal dead-time removal works reliably on compressed phone footage and bad angles where ball trackers drop out.
  * **Gaps:** Badminton-tuned, desktop CLI only, no iOS/Watch integration.
* **[jhsgumban/tennis-hit-clipper](https://github.com/jhsgumban/tennis-hit-clipper)** — *Python + SciPy + FFmpeg*
  * Pure audio impact detector using a band-pass filter and adaptive Median Absolute Deviation (MAD) threshold to clip training rallies. Great zero-training baseline signal, though vulnerable to wind and adjacent-court pops when used alone.
* **[zanyaziz/TennisHighlights](https://github.com/zanyaziz/TennisHighlights)** — *Python, 1+ stars, no license*
  * Dual-signal cross-validation combining `librosa` audio hit detection with OpenCV frame-differencing inside a user-defined court mask for GoPro/sideline footage.
* **[lwc-alex/tennis-rally-detector](https://github.com/lwc-alex/tennis-rally-detector)** — *MIT, Python + Ultralytics YOLOv8*
  * Marks active rallies via continuous ball presence and generates top-longest rally reels; sensitive to missed detections on fast or occluded balls.
* **Adjacent Community Tools (Non-OSS or Manual):** Players on `r/10s` and Talk Tennis frequently compare against [sliceapp.so](https://sliceapp.so) (free local in-browser audio rally cutter), [mifi/lossless-cut](https://github.com/mifi/lossless-cut) (OSS desktop manual cutter), Kinovea (FOSS Windows manual coaching player), and budget closed-source alternatives such as [RallyCut.ai](https://rallycut.ai), [Rallytics](https://rallytics.app), [UNFORCE](https://unforce.io), and [TenFifty5](https://ten-fifty5.com).

### 3. Offline Python Single-Camera Tracking Pipelines & HuggingFace Ecosystem

* **Established Tennis Pipelines:**
  * [ArtLabss/tennis-tracking](https://github.com/ArtLabss/tennis-tracking) *(The Unlicense, ~730 stars, maintained 2021–2024)* — Classic monocular "Python Hawk-Eye" combining TrackNet/YOLO ball tracking, player detection, court lines, bounce detection, and minimap rendering.
  * [abdullahtarek/tennis_analysis](https://github.com/abdullahtarek/tennis_analysis) *(No license, ~918 stars, ~2 commits)* — Viral tutorial pipeline using YOLOv8 players, fine-tuned YOLOv5 ball tracking, and CNN court keypoints.
  * [yastrebksv/TennisProject](https://github.com/yastrebksv/TennisProject) *(No license, ~247 stars)* — TrackNet ball tracker, CNN court detector ([yastrebksv/TennisCourtDetector](https://github.com/yastrebksv/TennisCourtDetector)), and CatBoostRegressor bounce detector.
  * Additional YOLOv8/TrackNet + homography pipelines: [ameynarwadkar/Tennis-Analysis-System](https://github.com/ameynarwadkar/Tennis-Analysis-System) (96+ stars), [BimsaraS99/tennis-analyzer-YOLOv8](https://github.com/BimsaraS99/tennis-analyzer-YOLOv8) (42+ stars), [HarshTomar1234/Tennis-Vision](https://github.com/HarshTomar1234/Tennis-Vision), [anushacodes/tennis-analysis-with-cv](https://github.com/anushacodes/tennis-analysis-with-cv), [longlivewama/CourtVision-AI](https://github.com/longlivewama/CourtVision-AI), and [jack16888/RacketVision](https://github.com/jack16888/RacketVision).
* **Pickleball, Padel & Multi-Sport Repos:**
  * [Rozay-DEV-24/Videometrics_for_Racket_Sports-MVP](https://github.com/Rozay-DEV-24/Videometrics_for_Racket_Sports-MVP) (Tennis/Padel/Pickleball, FastAPI + YOLO + ByteTrack + React)
  * [kpp91302/Pickleball-Analytics](https://github.com/kpp91302/Pickleball-Analytics) (12-point homography, kitchen intrusion, rally tempo), [AndrewDettor/TrackNet-Pickleball](https://github.com/AndrewDettor/TrackNet-Pickleball) (TrackNetV2), and [5urabhi/Pickle_ball_tracking](https://github.com/5urabhi/Pickle_ball_tracking)
  * [adsp-polito/2025-P10-Ball-Player-Tracking-Padel](https://github.com/adsp-polito/2025-P10-Ball-Player-Tracking-Padel) (2025, *PadelTracker100* ~100k frames, single-camera benchmarks), [andresgilvicente/padel-ai-system](https://github.com/andresgilvicente/padel-ai-system) (YOLOv8 Pose + Kalman), and [michele98/ball_tracking_padel](https://github.com/michele98/ball_tracking_padel) (TrackNetV2)
* **HuggingFace Models, Pipelines & Datasets:**
  * [Bot-Derpy/racquet-sports-analyzer](https://huggingface.co/Bot-Derpy/racquet-sports-analyzer) (classical CV + YOLO-pose/ViTPose + dual-signal ball-reversal/wrist-velocity hit detection), [marcoaloisi/tennisvision-ball](https://huggingface.co/marcoaloisi/tennisvision-ball) (fine-tuned small-ball YOLO), [Davidsv/CourtSide-Computer-Vision-v1](https://huggingface.co/Davidsv/CourtSide-Computer-Vision-v1) (YOLOv11), [OmarhAhmed/ai-padel-coach](https://huggingface.co/OmarhAhmed/ai-padel-coach), and [linfeng302/RacketVision](https://huggingface.co/linfeng302/RacketVision) (multi-sport dataset/benchmark).
  * SwingVision CSV companion visualizer: [KazuKich/SwingVisionSight](https://github.com/KazuKich/SwingVisionSight).
* **Underlying Open-Source Ball-Tracking Model Backbones (cross-referenced with ML survey):**
  * **[nttcom/WASB-SBDT](https://github.com/nttcom/WASB-SBDT)** (*MIT*, ~1.48M params, 3 RGB frames @ 288×512, **Tennis F1 95.6%** @ 4px) — best lightweight CoreML/ANE candidate.
  * **[AR4152/TrackNetV4](https://github.com/AR4152/TrackNetV4)** (*MIT*, +2-param Motion Attention Maps on TrackNetV2, **Tennis F1 97.5%** game-split) — strongest permissive upgrade mechanism for fine-tuning.
  * **[qaz812345/TrackNetV3](https://github.com/qaz812345/TrackNetV3)** (*MIT*, U-Net MIMO + InpaintNet, 8 frames + median bg = 27ch, Badminton F1 98.56%) & **[AugustRushG/TOTNet](https://github.com/AugustRushG/TOTNet)** (*MIT*, 3D CNN occlusion-aware) — heavier for mobile ANE.
* **Shared Weakness Across All Python Pipelines:** Offline GPU-heavy batch scripts trained overwhelmingly on high-angle broadcast TV footage, with no mobile capture UX and no evaluation suites for amateur fence-camera failure modes (far-court 2px balls, adjacent courts, white shoes, backlit glare, chain-link fence occlusion).

### 4. Open-Source Apple Watch Scorekeepers & Sync Libraries

* **[EMRahman/DeuceMate](https://github.com/EMRahman/DeuceMate)** — SwiftUI watchOS + iOS companion + HealthKit (~1 star). Tracks tennis and padel scores, server turns, tiebreaks, and post-match analytics. Closest open-source reference for Watch + iPhone scoring UX.
* **[AustinConlon/Deuce](https://github.com/AustinConlon/Deuce)** — Open-source Apple Watch & iPhone tennis scorekeeper.
* **[yowmamasita/Padel-Scorer](https://github.com/yowmamasita/Padel-Scorer)** — Lightweight watchOS padel scoring app (~1 star).
* **[rialonsom/LocalTennis](https://github.com/rialonsom/LocalTennis)** — SwiftUI point-by-point tennis match engine using WidgetKit and ActivityKit (Live Activities / Dynamic Island; watchOS planned).
* **[michaelfalco/SwingCounter](https://github.com/michaelfalco/SwingCounter)** (5 stars, CoreMotion IMU swing counting) & **pavelshadrin/tennis-motion** (CoreMotion `Codable` Watch↔iPhone payload patterns) — useful architectural references if OpenRally later incorporates Watch IMU swing timestamps.
* **[ts95/WatchConnectivitySwift](https://github.com/ts95/WatchConnectivitySwift)** — Modern `async/await` + Swift strict concurrency wrapper over Apple's `WCSession`, directly relevant to reliable Watch-to-iPhone point-marker delivery.
* *Caveat:* [Zhirnoff/TennisScoreWizard](https://github.com/Zhirnoff/TennisScoreWizard) hosts help documentation and release notes for a **closed-source** App Store app—not open-source application code.

---

## License Landmines & Legal Hygiene

OpenRally is **MIT-licensed** and designed to remain cleanly distributable on the App Store and modifiable by the community. Strict license hygiene is essential because several high-profile tennis repos carry copyleft, proprietary, or missing-license risks:

| Status | Repositories / Components | License Issue | OpenRally Policy |
|---|---|---|---|
| **Red — Do Not Use / Copy** | [iroblesrazzaq/RallyClip](https://github.com/iroblesrazzaq/RallyClip), [Ultralytics YOLOv8/v11](https://github.com/ultralytics/ultralytics) | **AGPL-3.0** copyleft (incompatible with MIT; App Store commercial terms conflict) | Never copy code or bundle Ultralytics weights; use permissive detectors ([RF-DETR](https://github.com/roboflow/rf-detr) / YOLOX, Apache-2.0) or Apple Vision if object detection is needed. |
| **Red — Proprietary** | [thaonan/TrackNetV5-SDK](https://github.com/thaonan/TrackNetV5-SDK), academic broadcast datasets (TrackNet / TrackNetV2 footage) | Proprietary / academic non-commercial restrictions | Do not depend on TrackNetV5-SDK or redistribute broadcast footage; build OpenRally's own clean fence-camera eval set. |
| **Yellow — Missing License** | [abdullahtarek/tennis_analysis](https://github.com/abdullahtarek/tennis_analysis), [yastrebksv/TennisProject](https://github.com/yastrebksv/TennisProject), [yastrebksv/TennisCourtDetector](https://github.com/yastrebksv/TennisCourtDetector), [Gi-gigi/TrackNetV6](https://github.com/Gi-gigi/TrackNetV6), [zanyaziz/TennisHighlights](https://github.com/zanyaziz/TennisHighlights), [jhsgumban/tennis-hit-clipper](https://github.com/jhsgumban/tennis-hit-clipper), [michaelfalco/SwingCounter](https://github.com/michaelfalco/SwingCounter) | **No `LICENSE` file** (default all-rights-reserved under copyright) | Treat as architectural inspiration only—clean-room reimplement any DSP/CV algorithms in Swift/Python. |
| **Green — Permissive** | [nttcom/WASB-SBDT](https://github.com/nttcom/WASB-SBDT) (MIT), [AR4152/TrackNetV4](https://github.com/AR4152/TrackNetV4) (MIT), [qaz812345/TrackNetV3](https://github.com/qaz812345/TrackNetV3) (MIT), [AugustRushG/TOTNet](https://github.com/AugustRushG/TOTNet) (MIT), [AtomGradient/Swing](https://github.com/AtomGradient/Swing) (MIT wrappers), [bobobo2026/tennis-evolution](https://github.com/bobobo2026/tennis-evolution) (MIT), [nematatu/rallycut](https://github.com/nematatu/rallycut) (MIT), [lwc-alex/tennis-rally-detector](https://github.com/lwc-alex/tennis-rally-detector) (MIT), [ArtLabss/tennis-tracking](https://github.com/ArtLabss/tennis-tracking) (Unlicense) | Permissive MIT / Unlicense | Safe for dependency/weight integration (respecting upstream attribution and non-commercial dataset caveats on pretrained broadcast weights). |

---

## Concrete Build-vs-Reuse Recommendations for OpenRally

### 1. Build Greenfield (Core Differentiators)
No existing open-source project solves OpenRally's foundational product loop. Build these cleanly in native Swift 6 (`OpenRallyCore` + iOS + watchOS):
* **Crash-Safe Capture & Camera Roll Persistence:** Capture-first, process-later architecture writing segmented `.mov` chunks so overheating, phone calls, or low battery never corrupt a 2-hour match, automatically merging and saving raw + sliced exports into a dedicated `OpenRally` Apple Photos album.
* **Unified Match Sidecar Timeline (JSON/JSONL):** A versioned, user-owned bundle pairing video segments, Watch point events (with clock-offset alignment), multi-signal slicing runs, and per-backend ball observations—enabling direct apples-to-apples **ablation** and offline Python model evaluation.
* **Glanceable Apple Watch Scorer with Offline Queue:** Deterministic tennis scoring state machine with an offline-resilient `WatchConnectivity` event queue so point taps taken at the far baseline (outside Bluetooth range of a fence-mounted iPhone) reconcile seamlessly upon reconnection.

### 2. Learn From & Selectively Adopt Patterns (Permissive Reference Architecture)
* **On-Device Ball Tracking ([AtomGradient/Swing](https://github.com/AtomGradient/Swing) + [nttcom/WASB-SBDT](https://github.com/nttcom/WASB-SBDT) + [AR4152/TrackNetV4](https://github.com/AR4152/TrackNetV4)):** Convert MIT-licensed WASB-SBDT to CoreML `.mlprogram` (passing 3 separate `ImageType` `CVPixelBuffer` inputs concatenated in MIL to avoid CPU packing overhead) and decode heatmaps with Accelerate `vDSP_maxvi`. Keep the tracker behind a pluggable `BallTrackingEngine` protocol (`none`, `classical-motion-color`, `wasb-coreml`) for honest ablation.
* **Multi-Signal Dead-Time Slicing ([nematatu/rallycut](https://github.com/nematatu/rallycut) + [jhsgumban/tennis-hit-clipper](https://github.com/jhsgumban/tennis-hit-clipper)):** Never couple rally slicing solely to fragile ball tracking. Fuse **Apple Watch point markers**, **vDSP 1.5–8 kHz audio hit bursts**, and **court-ROI motion energy** so dead-time removal works reliably on day 1 before any custom model fine-tuning—and lets the heavier CoreML ball tracker skip 70–80% of dead-time frames.
* **Lossless HDR-Preserving Export ([bobobo2026/tennis-evolution](https://github.com/bobobo2026/tennis-evolution)):** Use `AVMutableComposition` / passthrough export on iOS to preserve iPhone 10-bit HDR color metadata and export sliced match reels rapidly without generational quality loss.
* **Watch-to-iPhone Sync ([ts95/WatchConnectivitySwift](https://github.com/ts95/WatchConnectivitySwift) + [EMRahman/DeuceMate](https://github.com/EMRahman/DeuceMate)):** Pair `WCSession.sendMessage` with guaranteed background `transferUserInfo` + UUID deduplication and monotonic sequence ordering.

### 3. OpenRally's Strategic Moat
Community discussions on `r/10s`, Talk Tennis, and Hacker News consistently identify **amateur dataset scarcity** and **cloud compute cost** as the two blockers preventing an open-source SwingVision alternative. OpenRally sidesteps both:
* **Zero cloud compute:** 100% local capture, slicing, and CoreML inference on the user's iPhone.
* **Built-in data flywheel:** Every match recorded with OpenRally's iPhone + Apple Watch pair naturally generates timestamped Watch point-end anchors and Match Sidecar JSON/JSONL traces—bootstrapping real back-fence 60fps rally boundaries and hard-negative clips for continuous model evaluation and fine-tuning.
