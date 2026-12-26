#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Alejandro Companioni / OpenRally Contributors
"""Convert MIT-licensed WASB-SBDT PyTorch checkpoints to ANE-ready CoreML.

Exports ``BallTracker.mlpackage`` with three separate ``ImageType`` (``CVPixelBuffer``)
inputs (``frame_prev``, ``frame_curr``, ``frame_next`` at ``288x512``) concatenated
inside the MIL graph to avoid CPU-side ``MLMultiArray`` packing overhead on iOS.
"""

from __future__ import annotations

import argparse
import importlib
import sys
from pathlib import Path
from typing import Any

try:
    import click
except ImportError:  # pragma: no cover - stdlib CLI fallback
    click = None  # type: ignore[assignment]

DEFAULT_HEIGHT = 288
DEFAULT_WIDTH = 512


def audit_ane_layers(module: Any) -> list[str]:
    """Return qualified names of layers known to trigger ANE fallbacks.

    Specifically checks for ``ConvTranspose2d`` layers, which often silently
    demote subgraphs from the Apple Neural Engine to CPU/GPU unless replaced
    with ``Upsample + Conv2d``.
    """
    flagged: list[str] = []
    for name, submodule in module.named_modules():
        cls_name = type(submodule).__name__
        if cls_name in {"ConvTranspose2d", "ConvTranspose3d"}:
            flagged.append(f"{name or '<root>'} ({cls_name})")
    return flagged


def _load_wasb_model(
    checkpoint: Path | None,
    wasb_repo: Path | None,
    torchscript: Path | None,
    verify_dummy: bool,
    height: int,
    width: int,
) -> Any:
    """Load a 9-channel WASB-SBDT PyTorch model lazily."""
    import torch
    import torch.nn as nn

    if verify_dummy:
        # Tiny ANE-friendly stand-in (no ConvTranspose2d) for pipeline verification.
        return nn.Sequential(
            nn.Conv2d(9, 16, kernel_size=3, padding=1),
            nn.ReLU(inplace=True),
            nn.Conv2d(16, 3, kernel_size=1),
        ).eval()

    if torchscript is not None:
        if not torchscript.exists():
            raise FileNotFoundError(f"TorchScript file not found: {torchscript}")
        return torch.jit.load(str(torchscript), map_location="cpu").eval()

    if checkpoint is None or wasb_repo is None:
        raise ValueError(
            "Provide either --torchscript, --verify-dummy, or both --checkpoint and --wasb-repo."
        )
    if not checkpoint.exists():
        raise FileNotFoundError(f"Checkpoint file not found: {checkpoint}")
    if not wasb_repo.exists():
        raise FileNotFoundError(f"WASB-SBDT repository path not found: {wasb_repo}")

    repo_str = str(wasb_repo.resolve())
    src_str = str((wasb_repo / "src").resolve())
    for candidate in (src_str, repo_str):
        if Path(candidate).exists() and candidate not in sys.path:
            sys.path.insert(0, candidate)

    # Attempt standard nttcom/WASB-SBDT HRNet module import.
    hrnet_mod = importlib.import_module("models.hrnet")
    hrnet_cls = getattr(hrnet_mod, "HRNet", None)
    if hrnet_cls is None:
        raise RuntimeError(
            "Could not locate `HRNet` class in `models.hrnet` inside --wasb-repo. "
            "Alternatively export a traced TorchScript module and pass --torchscript."
        )

    cfg = {
        "frames_in": 3,
        "frames_out": 3,
        "inp_height": height,
        "inp_width": width,
        "out_height": height,
        "out_width": width,
        "rgb_diff": False,
        "out_scales": [0],
    }
    model = hrnet_cls(cfg)
    raw = torch.load(str(checkpoint), map_location="cpu", weights_only=False)
    state_dict = raw.get("model_state_dict", raw.get("state_dict", raw))
    cleaned = {k.removeprefix("module."): v for k, v in state_dict.items()}
    model.load_state_dict(cleaned, strict=False)
    return model.eval()


def convert_wasb_to_coreml(
    output: Path,
    checkpoint: Path | None = None,
    wasb_repo: Path | None = None,
    torchscript: Path | None = None,
    height: int = DEFAULT_HEIGHT,
    width: int = DEFAULT_WIDTH,
    precision: str = "fp16",
    quantize: str = "none",
    apply_sigmoid: bool = True,
    strict_ane: bool = False,
    verify_dummy: bool = False,
) -> Path:
    """Trace and convert a 3-frame WASB model into an ANE-ready ``.mlpackage``."""
    try:
        import coremltools as ct
        import torch
        import torch.nn as nn
    except ImportError as exc:
        raise RuntimeError(
            "CoreML conversion requires optional dependencies (`torch` and `coremltools`). "
            "Install them with: `uv sync --extra convert`"
        ) from exc

    backbone = _load_wasb_model(
        checkpoint=checkpoint,
        wasb_repo=wasb_repo,
        torchscript=torchscript,
        verify_dummy=verify_dummy,
        height=height,
        width=width,
    )

    flagged_layers = audit_ane_layers(backbone)
    if flagged_layers:
        warning_msg = (
            "ANE audit warning: detected transposed convolution layer(s) that may silently "
            "fall back to CPU/GPU on Apple Neural Engine (replace with Upsample + Conv2d): "
            + ", ".join(flagged_layers)
        )
        if strict_ane:
            raise RuntimeError(warning_msg)
        print(f"[WARN] {warning_msg}", file=sys.stderr)
    else:
        print("[OK] ANE audit passed: no ConvTranspose2d/3d layers found.")

    class ThreeFrameWASBWrapper(nn.Module):
        """Concatenate three ImageType RGB buffers inside the CoreML MIL graph."""

        def __init__(self, inner: nn.Module, use_sigmoid: bool) -> None:
            super().__init__()
            self.inner = inner
            self.use_sigmoid = use_sigmoid

        def forward(
            self,
            frame_prev: torch.Tensor,
            frame_curr: torch.Tensor,
            frame_next: torch.Tensor,
        ) -> torch.Tensor:
            stacked = torch.cat([frame_prev, frame_curr, frame_next], dim=1)
            out = self.inner(stacked)
            if isinstance(out, dict):
                out = out[0] if 0 in out else next(iter(out.values()))
            elif isinstance(out, list | tuple):
                out = out[0]
            if self.use_sigmoid:
                out = torch.sigmoid(out)
            return out

    wrapper = ThreeFrameWASBWrapper(backbone, use_sigmoid=apply_sigmoid).eval()
    example_prev = torch.zeros((1, 3, height, width), dtype=torch.float32)
    example_curr = torch.zeros((1, 3, height, width), dtype=torch.float32)
    example_next = torch.zeros((1, 3, height, width), dtype=torch.float32)

    with torch.no_grad():
        traced = torch.jit.trace(wrapper, (example_prev, example_curr, example_next))

    ct_precision = ct.precision.FLOAT16 if precision == "fp16" else ct.precision.FLOAT32
    image_inputs = [
        ct.ImageType(
            name=name,
            shape=(1, 3, height, width),
            scale=1.0 / 255.0,
            color_layout=ct.colorlayout.RGB,
        )
        for name in ("frame_prev", "frame_curr", "frame_next")
    ]

    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct_precision,
        inputs=image_inputs,
        outputs=[ct.TensorType(name="heatmaps")],
    )

    if quantize in {"w8a16", "w8a8"}:
        from coremltools.optimize.coreml import (
            OpLinearQuantizerConfig,
            OptimizationConfig,
            linear_quantize_weights,
        )

        op_cfg = OpLinearQuantizerConfig(
            mode="linear_symmetric",
            dtype="int8",
            granularity="per_channel",
        )
        mlmodel = linear_quantize_weights(mlmodel, OptimizationConfig(global_config=op_cfg))
        if quantize == "w8a8":
            print(
                "[INFO] Applied per-channel INT8 weight quantization (`w8a16`). "
                "Full `w8a8` activation quantization requires a calibration dataset pass.",
                file=sys.stderr,
            )

    mlmodel.author = "OpenRally Contributors"
    mlmodel.license = "MIT"
    mlmodel.short_description = (
        f"3-frame WASB-SBDT tennis ball heatmap tracker ({width}x{height}, {precision}, "
        f"quantize={quantize})."
    )
    mlmodel.user_defined_metadata["openrally.schema_version"] = "1"
    mlmodel.user_defined_metadata["openrally.backend_id"] = "wasb-coreml"
    mlmodel.user_defined_metadata["openrally.input_resolution"] = f"{width}x{height}"
    mlmodel.user_defined_metadata["openrally.sigmoid_applied"] = str(apply_sigmoid).lower()

    output.parent.mkdir(parents=True, exist_ok=True)
    mlmodel.save(str(output))
    print(f"[OK] Saved CoreML package to {output}")
    return output


def _build_argparse() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Convert MIT-licensed WASB-SBDT PyTorch weights to CoreML (.mlpackage)."
    )
    parser.add_argument("--checkpoint", type=Path, default=None, help="WASB .pth/.pth.tar file.")
    parser.add_argument(
        "--wasb-repo",
        type=Path,
        default=None,
        help="Local checkout of MIT-licensed nttcom/WASB-SBDT.",
    )
    parser.add_argument(
        "--torchscript",
        type=Path,
        default=None,
        help="Optional pre-traced TorchScript model taking [1, 9, H, W].",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("BallTracker.mlpackage"),
        help="Destination .mlpackage path.",
    )
    parser.add_argument("--height", type=int, default=DEFAULT_HEIGHT)
    parser.add_argument("--width", type=int, default=DEFAULT_WIDTH)
    parser.add_argument("--precision", choices=["fp16", "fp32"], default="fp16")
    parser.add_argument("--quantize", choices=["none", "w8a16", "w8a8"], default="none")
    parser.add_argument("--no-sigmoid", action="store_true", help="Export raw heatmap logits.")
    parser.add_argument(
        "--strict-ane",
        action="store_true",
        help="Fail conversion if ConvTranspose2d/3d layers are detected.",
    )
    parser.add_argument(
        "--verify-dummy",
        action="store_true",
        help="Convert a tiny dummy 9-channel CNN to validate CoreML tooling without weights.",
    )
    return parser


if click is not None:

    @click.command()
    @click.option(
        "--checkpoint",
        type=click.Path(path_type=Path),
        default=None,
        help="Path to MIT-licensed WASB-SBDT checkpoint (.pth/.pth.tar).",
    )
    @click.option(
        "--wasb-repo",
        type=click.Path(path_type=Path),
        default=None,
        help="Path to local checkout of nttcom/WASB-SBDT.",
    )
    @click.option(
        "--torchscript",
        type=click.Path(path_type=Path),
        default=None,
        help="Optional pre-traced TorchScript model taking [1, 9, H, W].",
    )
    @click.option(
        "--output",
        type=click.Path(path_type=Path),
        default=Path("BallTracker.mlpackage"),
        show_default=True,
        help="Destination .mlpackage path.",
    )
    @click.option("--height", type=int, default=DEFAULT_HEIGHT, show_default=True)
    @click.option("--width", type=int, default=DEFAULT_WIDTH, show_default=True)
    @click.option(
        "--precision",
        type=click.Choice(["fp16", "fp32"]),
        default="fp16",
        show_default=True,
    )
    @click.option(
        "--quantize",
        type=click.Choice(["none", "w8a16", "w8a8"]),
        default="none",
        show_default=True,
    )
    @click.option("--no-sigmoid", is_flag=True, help="Export raw logits instead of sigmoid maps.")
    @click.option(
        "--strict-ane",
        is_flag=True,
        help="Fail conversion if ConvTranspose2d/3d layers are detected.",
    )
    @click.option(
        "--verify-dummy",
        is_flag=True,
        help="Convert a tiny dummy 9-channel CNN to test the CoreML pipeline without weights.",
    )
    def main(
        checkpoint: Path | None,
        wasb_repo: Path | None,
        torchscript: Path | None,
        output: Path,
        height: int,
        width: int,
        precision: str,
        quantize: str,
        no_sigmoid: bool,
        strict_ane: bool,
        verify_dummy: bool,
    ) -> None:
        """Convert WASB-SBDT PyTorch weights to an ANE-ready CoreML .mlpackage."""
        convert_wasb_to_coreml(
            output=output,
            checkpoint=checkpoint,
            wasb_repo=wasb_repo,
            torchscript=torchscript,
            height=height,
            width=width,
            precision=precision,
            quantize=quantize,
            apply_sigmoid=not no_sigmoid,
            strict_ane=strict_ane,
            verify_dummy=verify_dummy,
        )

else:

    def main() -> None:
        args = _build_argparse().parse_args()
        convert_wasb_to_coreml(
            output=args.output,
            checkpoint=args.checkpoint,
            wasb_repo=args.wasb_repo,
            torchscript=args.torchscript,
            height=args.height,
            width=args.width,
            precision=args.precision,
            quantize=args.quantize,
            apply_sigmoid=not args.no_sigmoid,
            strict_ane=args.strict_ane,
            verify_dummy=args.verify_dummy,
        )


if __name__ == "__main__":
    main()
