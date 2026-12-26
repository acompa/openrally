# OpenRally ML Toolkit (`ml/`)

Python 3.11+ tooling for converting MIT-licensed `WASB-SBDT` ball-tracking weights to Apple Neural Engine (ANE)-optimized CoreML (`.mlpackage`) and running reproducible ablation evaluations on exported OpenRally Match Sidecar bundles.

## Environment Setup (`uv`)

Lightweight evaluation only (no PyTorch or CoreML Tools required):

```bash
cd ml
uv sync
```

Full CoreML conversion environment (macOS recommended for `.mlpackage` validation):

```bash
cd ml
uv sync --extra convert --extra dev
```

## 1. Convert WASB-SBDT to CoreML (`convert_wasb.py`)

`convert_wasb.py` wraps a 3-frame (9-channel) `WASB-SBDT` HRNet PyTorch model so the exported `BallTracker.mlpackage` accepts **three separate `ImageType` (`CVPixelBuffer`) inputs** (`frame_prev`, `frame_curr`, `frame_next` at `288x512`) concatenated inside the MIL graph, preventing CPU `MLMultiArray` packing overhead on iOS.

Before exporting, it audits the module graph for `ConvTranspose2d` layers that can silently fall back off the ANE onto CPU/GPU.

```bash
# Convert from a local checkout of MIT-licensed nttcom/WASB-SBDT + checkpoint
uv run --extra convert python convert_wasb.py \
  --checkpoint /path/to/wasb_tennis_best.pth.tar \
  --wasb-repo /path/to/WASB-SBDT \
  --output BallTracker.mlpackage \
  --precision fp16 \
  --quantize none \
  --strict-ane

# Or convert a pre-traced TorchScript module (taking [1, 9, 288, 512])
uv run --extra convert python convert_wasb.py \
  --torchscript /path/to/wasb_traced.pt \
  --output BallTracker.mlpackage \
  --quantize w8a16
```

### Licensing Note

Only bundle checkpoints from permissively licensed upstreams (such as MIT-licensed [`nttcom/WASB-SBDT`](https://github.com/nttcom/WASB-SBDT) or weights trained on OpenRally's own datasets). Do not convert or bundle AGPL-3.0, proprietary, or unlicensed weights.

## 2. Run Ablation Evaluations (`ablation_eval.py`)

`ablation_eval.py` ingests an OpenRally Match Sidecar bundle (`sidecar.json`, `match.sidecar.json`, or `*_sidecar.json` plus referenced `tracks_*.jsonl` / `tracks/*.jsonl` and optional `ground_truth/ball_gt.jsonl` & `ground_truth/rallies_gt.jsonl`) and reports:

- **Ball-tracking ablations** (`none`, `classical-motion-color`, `wasb-coreml`, etc.): Precision, Recall, `F1@tau` (default `4.0 px` @ `512x288`), `PR-AUC`, `RMSE (px)`, occluded recall, distractor FP breakdown (`shoes`, `adjacent_court`, `court_line`, `cloud_glare`), and latency (`ms/frame`).
- **Rally-slicing ablations** (`watch-only`, `audio-only`, `motion-only`, `fused`): Rally temporal IoU, active-play recall, dead-time leakage ratio, dead-time removed ratio, and runtime.

```bash
# Run built-in synthetic fixture self-test (also works with bare python3)
python3 ablation_eval.py --self-test

# Evaluate an exported Match Sidecar directory (Markdown or JSON output)
uv run python ablation_eval.py \
  --sidecar-dir /path/to/OpenRally_Match_UUID \
  --tau-px 4.0 \
  --format markdown
```

## Lint & Syntax Checks

```bash
python3 -m py_compile convert_wasb.py ablation_eval.py
uv run --extra dev ruff check .
uv run --extra dev ruff format --check .
```
