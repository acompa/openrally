# OpenRally

OpenRally is an MIT-licensed, open-source iOS 18+ and watchOS 11+ tennis recording, automatic dead-time rally slicing, on-device ball tracking, and Apple Watch scorekeeping app—paired with a Python CoreML conversion and ablation-evaluation loop.

## Core Design Principles

- **Capture-first, process-later reliability**: Record matches at 1080p60 HEVC in crash-safe 60-second segments with sun-safe screen dimming, persist both raw footage and sliced highlights to an `OpenRally` Photos album, and run heavy CV/ML post-match so court sessions never overheat or drop video.
- **Ablation-first slicing & ball tracking**: Compare dead-time removal signal combinations (`watch-only`, `audio-only`, `motion-only`, `fused`) and pluggable ball-tracking backends (`none`, `classical-motion-color`, `wasb-coreml`) side-by-side against exported Match Sidecar bundles.
- **Glanceable Apple Watch scoring**: Log points from the far baseline with an offline-resilient event queue that reconciles over `WatchConnectivity` once back in range.
- **User-owned data & open evals**: Every match exports a versioned JSON/JSONL Match Sidecar bundle so you can measure precision/recall, false positives, and rally IoU, then train and ship better CoreML models.

## Repository Layout

| Path | Description |
| --- | --- |
| `Packages/OpenRallyCore/` | Pure Swift 6 domain package (tennis rules, Watch sync queue, Match Sidecar schema, multi-signal rally slicing, pluggable ball trackers, theme tokens). |
| `Apps/OpenRallyiOS/` | iOS 18+ SwiftUI app for court capture, post-match slicing/tracking, and lean rally review. |
| `Apps/OpenRallyWatch/` | watchOS 11+ SwiftUI companion app for point scoring and offline event sync. |
| `ml/` | `uv`-managed Python tools for converting WASB-SBDT checkpoints to CoreML and running ablation evals on Match Sidecar exports. |
| `docs/` | Market survey and full technical architecture & phased roadmap. |
| `scripts/` | Local verification and pre-commit gate scripts. |
| `project.yml` | XcodeGen specification generating `OpenRally.xcodeproj`. |

## Quickstart

### Prerequisites

- macOS with Xcode (iOS 18+ and watchOS 11+ SDKs)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- [pre-commit](https://pre-commit.com/) (`brew install pre-commit`)
- [uv](https://docs.astral.sh/uv/) (`brew install uv`) for `ml/` tooling

### 1. Install Git Hooks & Open the Xcode Project

```bash
pre-commit install --hook-type pre-commit --hook-type commit-msg
xcodegen generate
open OpenRally.xcodeproj
```

Select the `OpenRallyiOS` scheme (iOS Simulator or iPhone) or `OpenRallyWatch` scheme (watchOS Simulator or Apple Watch) and run.

### 2. Run Swift Core Tests & Headless Simulator Builds

```bash
./scripts/check_swift_tests.sh
./scripts/check_xcodegen.sh
./scripts/check_ios_watch_build.sh
```

### 3. ML CoreML Conversion & Ablation Evaluation

See [ml/README.md](ml/README.md) for full details. Quick commands:

```bash
# Run ablation evaluation on a Match Sidecar export (or built-in self-test)
uv run --directory ml python ablation_eval.py --self-test

# Convert an MIT-licensed WASB-SBDT PyTorch checkpoint to CoreML
uv run --directory ml python convert_wasb.py --help
```

## Documentation

- [Market Survey](docs/market-survey.md) — Landscape of open-source SwingVision alternatives, slicers, Watch scorekeepers, and license analysis.
- [Architecture & Roadmap](docs/architecture-and-plan.md) — On-device capture reliability, multi-signal slicing, CoreML ANE optimization, Match Sidecar schema, and milestone plan.
- [ML Conversion & Ablation Guide](ml/README.md) — CoreML export and ablation evaluation CLI usage.
- [Agent & Contributor Workflow](AGENTS.md) — Trunk-based development on `main`, pre-commit gates, and `Docs-Audit:` commit requirements.

## License

MIT — see [LICENSE](LICENSE).
