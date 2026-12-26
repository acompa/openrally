#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Alejandro Companioni / OpenRally Contributors
"""Ablation evaluator for OpenRally Match Sidecar v1 bundles.

Evaluates ball-tracking backends (``none``, ``classical-motion-color``, ``wasb-coreml``)
and rally-slicing signal configurations (``watch-only``, ``audio-only``, ``motion-only``,
``fused``) from OpenRally Match Sidecar JSON/JSONL exports.

Supports ``click`` + ``pydantic`` when installed via ``uv``, with a pure-stdlib fallback
so ``python3 ablation_eval.py --self-test`` runs anywhere without network access.
"""

from __future__ import annotations

import argparse
import json
import math
import tempfile
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

try:
    import click
except ImportError:  # pragma: no cover - stdlib fallback
    click = None  # type: ignore[assignment]

try:
    from pydantic import BaseModel, ConfigDict, Field
except ImportError:  # pragma: no cover - stdlib fallback
    BaseModel = None  # type: ignore[assignment]
    ConfigDict = None  # type: ignore[assignment]
    Field = None  # type: ignore[assignment]

DEFAULT_REF_WIDTH = 512
DEFAULT_REF_HEIGHT = 288
DEFAULT_TAU_PX = 4.0


# ---------------------------------------------------------------------------
# Data Models (aligned with OpenRallyCore MatchSidecar v1 camelCase JSON)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class VideoSegmentRecord:
    index: int
    filename: str
    start_offset_seconds: float
    duration_seconds: float
    byte_size: int = 0
    finalized: bool = True


@dataclass(frozen=True)
class BallObservation:
    frame_index: int
    timestamp_seconds: float
    normalized_x: float
    normalized_y: float
    confidence: float
    is_interpolated: bool = False


@dataclass(frozen=True)
class DistractorZone:
    category: str
    normalized_x: float
    normalized_y: float
    radius_normalized: float = 0.03


@dataclass(frozen=True)
class GroundTruthBallFrame:
    frame_index: int
    visible: bool
    normalized_x: float | None = None
    normalized_y: float | None = None
    visibility_class: int = 1  # 0=absent, 1=clear, 2=blurred, 3=occluded
    distractor_zones: tuple[DistractorZone, ...] = ()


@dataclass(frozen=True)
class TimeInterval:
    start_seconds: float
    end_seconds: float


@dataclass(frozen=True)
class RallyInterval:
    id: str
    start_seconds: float
    end_seconds: float
    confidence: float = 1.0
    contributing_signals: tuple[str, ...] = ()
    point_event_id: str | None = None
    is_included: bool = True


@dataclass(frozen=True)
class AblationRunSummary:
    backend_id: str
    signal_config: str
    elapsed_milliseconds: float
    frames_processed: int
    detections_count: int
    active_duration_seconds: float
    dead_time_removed_ratio: float


@dataclass(frozen=True)
class SlicingAblationRun:
    summary: AblationRunSummary
    intervals: tuple[RallyInterval, ...]


@dataclass(frozen=True)
class TrackingAblationRun:
    summary: AblationRunSummary
    observations_file: str | None = None
    observations: tuple[BallObservation, ...] = ()


@dataclass(frozen=True)
class MatchSidecar:
    schema_version: int
    match_id: str
    created_at: str
    sport: str
    segments: tuple[VideoSegmentRecord, ...]
    slicing_runs: tuple[SlicingAblationRun, ...] = ()
    tracking_runs: tuple[TrackingAblationRun, ...] = ()
    clock_offset_seconds: float = 0.0

    @property
    def total_duration_seconds(self) -> float:
        if not self.segments:
            return 0.0
        return max(seg.start_offset_seconds + seg.duration_seconds for seg in self.segments)


if BaseModel is not None:

    class _PydanticSidecarEnvelope(BaseModel):
        """Strict Pydantic v2 validator for MatchSidecar v1 JSON."""

        model_config = ConfigDict(extra="allow", populate_by_name=True)

        schemaVersion: int = Field(ge=1)
        matchID: str
        createdAt: str
        sport: str = "tennis"
        segments: list[dict[str, Any]] = Field(default_factory=list)
        slicingRuns: list[dict[str, Any]] = Field(default_factory=list)
        trackingRuns: list[dict[str, Any]] = Field(default_factory=list)
        clockOffsetSeconds: float = 0.0


def _pick(data: dict[str, Any], *keys: str, default: Any = None) -> Any:
    for key in keys:
        if key in data and data[key] is not None:
            return data[key]
    return default


def _parse_summary(
    raw: dict[str, Any],
    fallback_backend_id: str | None = None,
    fallback_signal_config: str | None = None,
) -> AblationRunSummary:
    backend_val = _pick(raw, "backendID", "backend_id", default=fallback_backend_id)
    signal_val = _pick(raw, "signalConfig", "signal_config", default=fallback_signal_config)
    return AblationRunSummary(
        backend_id=str(backend_val if backend_val is not None else "none"),
        signal_config=str(signal_val if signal_val is not None else "unknown"),
        elapsed_milliseconds=float(
            _pick(raw, "elapsedMilliseconds", "elapsed_milliseconds", default=0.0)
        ),
        frames_processed=int(_pick(raw, "framesProcessed", "frames_processed", default=0)),
        detections_count=int(_pick(raw, "detectionsCount", "detections_count", default=0)),
        active_duration_seconds=float(
            _pick(raw, "activeDurationSeconds", "active_duration_seconds", default=0.0)
        ),
        dead_time_removed_ratio=float(
            _pick(raw, "deadTimeRemovedRatio", "dead_time_removed_ratio", default=0.0)
        ),
    )


def _parse_observation(raw: dict[str, Any]) -> BallObservation:
    return BallObservation(
        frame_index=int(_pick(raw, "frameIndex", "frame_index")),
        timestamp_seconds=float(_pick(raw, "timestampSeconds", "timestamp_seconds", default=0.0)),
        normalized_x=float(_pick(raw, "normalizedX", "normalized_x")),
        normalized_y=float(_pick(raw, "normalizedY", "normalized_y")),
        confidence=float(_pick(raw, "confidence", default=1.0)),
        is_interpolated=bool(_pick(raw, "isInterpolated", "is_interpolated", default=False)),
    )


def load_observations_jsonl(path: Path) -> tuple[BallObservation, ...]:
    observations: list[BallObservation] = []
    with path.open("r", encoding="utf-8") as handle:
        for line in handle:
            stripped = line.strip()
            if not stripped:
                continue
            observations.append(_parse_observation(json.loads(stripped)))
    return tuple(observations)


def _resolve_sidecar_json(sidecar_path: Path) -> Path:
    """Resolve a sidecar JSON file from either a direct file path or a bundle directory.

    Checks ``match.sidecar.json`` first, then ``sidecar.json`` (written by iOS
    ``MatchRepository``), then the first sorted ``*_sidecar.json`` match.
    """
    if not sidecar_path.is_dir():
        return sidecar_path
    for filename in ("match.sidecar.json", "sidecar.json"):
        candidate = sidecar_path / filename
        if candidate.is_file():
            return candidate
    globbed = sorted(p for p in sidecar_path.glob("*_sidecar.json") if p.is_file())
    if globbed:
        return globbed[0]
    raise FileNotFoundError(
        f"No sidecar JSON found in {sidecar_path} "
        "(expected match.sidecar.json, sidecar.json, or *_sidecar.json)."
    )


def load_sidecar(sidecar_dir: Path) -> MatchSidecar:
    """Load a sidecar JSON bundle and resolve any referenced JSONL track files."""
    json_path = _resolve_sidecar_json(sidecar_dir)
    base_dir = json_path.parent
    raw = json.loads(json_path.read_text(encoding="utf-8"))

    if BaseModel is not None:
        _PydanticSidecarEnvelope.model_validate(raw)

    segments = tuple(
        VideoSegmentRecord(
            index=int(_pick(s, "index", default=idx)),
            filename=str(_pick(s, "filename", default=f"seg_{idx:04d}.mov")),
            start_offset_seconds=float(
                _pick(s, "startOffsetSeconds", "start_offset_seconds", default=0.0)
            ),
            duration_seconds=float(_pick(s, "durationSeconds", "duration_seconds", default=0.0)),
            byte_size=int(_pick(s, "byteSize", "byte_size", default=0)),
            finalized=bool(_pick(s, "finalized", default=True)),
        )
        for idx, s in enumerate(_pick(raw, "segments", default=[]))
    )

    slicing_runs: list[SlicingAblationRun] = []
    for run in _pick(raw, "slicingRuns", "slicing_runs", default=[]):
        run_config = _pick(run, "config", default={})
        fallback_signal = (
            _pick(run_config, "presetName", "preset_name") if isinstance(run_config, dict) else None
        )
        summary = _parse_summary(
            _pick(run, "summary", default=run),
            fallback_signal_config=fallback_signal,
        )
        intervals = tuple(
            RallyInterval(
                id=str(_pick(iv, "id", default="")),
                start_seconds=float(_pick(iv, "startSeconds", "start_seconds")),
                end_seconds=float(_pick(iv, "endSeconds", "end_seconds")),
                confidence=float(_pick(iv, "confidence", default=1.0)),
                contributing_signals=tuple(
                    _pick(iv, "contributingSignals", "contributing_signals", default=[])
                ),
                point_event_id=_pick(iv, "pointEventID", "point_event_id"),
                is_included=bool(_pick(iv, "isIncluded", "is_included", default=True)),
            )
            for iv in _pick(run, "intervals", default=[])
        )
        slicing_runs.append(SlicingAblationRun(summary=summary, intervals=intervals))

    tracking_runs: list[TrackingAblationRun] = []
    for run in _pick(raw, "trackingRuns", "tracking_runs", default=[]):
        summary = _parse_summary(
            _pick(run, "summary", default=run),
            fallback_backend_id=_pick(run, "backendID", "backend_id"),
        )
        obs_file = _pick(run, "observationsFile", "observations_file")
        inline_obs = _pick(run, "observations", default=[])
        if inline_obs:
            observations = tuple(_parse_observation(item) for item in inline_obs)
        elif obs_file:
            resolved = base_dir / obs_file
            observations = load_observations_jsonl(resolved) if resolved.exists() else ()
        else:
            observations = ()
        tracking_runs.append(
            TrackingAblationRun(
                summary=summary,
                observations_file=obs_file,
                observations=observations,
            )
        )

    return MatchSidecar(
        schema_version=int(_pick(raw, "schemaVersion", "schema_version", default=1)),
        match_id=str(_pick(raw, "matchID", "match_id", default="unknown")),
        created_at=str(_pick(raw, "createdAt", "created_at", default="")),
        sport=str(_pick(raw, "sport", default="tennis")),
        segments=segments,
        slicing_runs=tuple(slicing_runs),
        tracking_runs=tuple(tracking_runs),
        clock_offset_seconds=float(
            _pick(raw, "clockOffsetSeconds", "clock_offset_seconds", default=0.0)
        ),
    )


def load_ball_gt(path: Path) -> dict[int, GroundTruthBallFrame]:
    gt: dict[int, GroundTruthBallFrame] = {}
    with path.open("r", encoding="utf-8") as handle:
        for line in handle:
            stripped = line.strip()
            if not stripped:
                continue
            item = json.loads(stripped)
            zones = tuple(
                DistractorZone(
                    category=str(_pick(z, "category", default="other")),
                    normalized_x=float(_pick(z, "normalizedX", "normalized_x")),
                    normalized_y=float(_pick(z, "normalizedY", "normalized_y")),
                    radius_normalized=float(
                        _pick(z, "radiusNormalized", "radius_normalized", default=0.03)
                    ),
                )
                for z in _pick(item, "distractorZones", "distractor_zones", default=[])
            )
            frame = GroundTruthBallFrame(
                frame_index=int(_pick(item, "frameIndex", "frame_index")),
                visible=bool(_pick(item, "visible", default=True)),
                normalized_x=_pick(item, "normalizedX", "normalized_x"),
                normalized_y=_pick(item, "normalizedY", "normalized_y"),
                visibility_class=int(_pick(item, "visibilityClass", "visibility_class", default=1)),
                distractor_zones=zones,
            )
            gt[frame.frame_index] = frame
    return gt


def load_rallies_gt(path: Path) -> tuple[TimeInterval, ...]:
    raw_text = path.read_text(encoding="utf-8").strip()
    if not raw_text:
        return ()
    if raw_text.startswith("["):
        items = json.loads(raw_text)
    else:
        items = [json.loads(line) for line in raw_text.splitlines() if line.strip()]
    return tuple(
        TimeInterval(
            start_seconds=float(_pick(item, "startSeconds", "start_seconds")),
            end_seconds=float(_pick(item, "endSeconds", "end_seconds")),
        )
        for item in items
    )


# ---------------------------------------------------------------------------
# Evaluation Metrics
# ---------------------------------------------------------------------------


@dataclass
class BallTrackingEvalRow:
    backend_id: str
    frames_processed: int
    detections: int
    ms_per_frame: float
    precision: float | None = None
    recall: float | None = None
    f1_at_tau: float | None = None
    pr_auc: float | None = None
    rmse_px: float | None = None
    occluded_recall: float | None = None
    fp_breakdown: dict[str, int] = field(default_factory=dict)


@dataclass
class SlicingEvalRow:
    signal_config: str
    intervals_count: int
    active_duration_s: float
    dead_time_removed_ratio: float
    elapsed_ms: float
    rally_iou: float | None = None
    active_recall: float | None = None
    dead_time_leakage: float | None = None


def _pixel_distance(
    nx1: float,
    ny1: float,
    nx2: float,
    ny2: float,
    ref_width: int,
    ref_height: int,
) -> float:
    dx = (nx1 - nx2) * ref_width
    dy = (ny1 - ny2) * ref_height
    return math.hypot(dx, dy)


def _classify_fp(obs: BallObservation, gt: GroundTruthBallFrame | None) -> str:
    if gt is None or not gt.distractor_zones:
        return "other"
    for zone in gt.distractor_zones:
        dist = math.hypot(
            obs.normalized_x - zone.normalized_x,
            obs.normalized_y - zone.normalized_y,
        )
        if dist <= zone.radius_normalized:
            return zone.category
    return "other"


def _compute_pr_auc(scored_is_tp: list[tuple[float, bool]], total_positives: int) -> float:
    if total_positives == 0 or not scored_is_tp:
        return 0.0
    ordered = sorted(scored_is_tp, key=lambda pair: pair[0], reverse=True)
    tp = 0
    fp = 0
    precisions: list[float] = []
    recalls: list[float] = []
    for _, is_tp in ordered:
        if is_tp:
            tp += 1
        else:
            fp += 1
        precisions.append(tp / (tp + fp))
        recalls.append(tp / total_positives)

    # Monotonic precision envelope (standard AP integration).
    for idx in range(len(precisions) - 2, -1, -1):
        if precisions[idx] < precisions[idx + 1]:
            precisions[idx] = precisions[idx + 1]

    ap = 0.0
    prev_recall = 0.0
    for prec, rec in zip(precisions, recalls, strict=True):
        ap += prec * (rec - prev_recall)
        prev_recall = rec
    return ap


def evaluate_ball_tracking_run(
    run: TrackingAblationRun,
    ball_gt: dict[int, GroundTruthBallFrame] | None,
    tau_px: float = DEFAULT_TAU_PX,
    ref_width: int = DEFAULT_REF_WIDTH,
    ref_height: int = DEFAULT_REF_HEIGHT,
) -> BallTrackingEvalRow:
    ms_per_frame = (
        run.summary.elapsed_milliseconds / run.summary.frames_processed
        if run.summary.frames_processed > 0
        else 0.0
    )
    row = BallTrackingEvalRow(
        backend_id=run.summary.backend_id,
        frames_processed=run.summary.frames_processed,
        detections=len(run.observations) or run.summary.detections_count,
        ms_per_frame=ms_per_frame,
    )
    if not ball_gt:
        return row

    # Keep highest-confidence prediction per frame.
    pred_by_frame: dict[int, BallObservation] = {}
    for obs in run.observations:
        existing = pred_by_frame.get(obs.frame_index)
        if existing is None or obs.confidence > existing.confidence:
            pred_by_frame[obs.frame_index] = obs

    tp = 0
    fp = 0
    fn = 0
    occ_total = 0
    occ_hit = 0
    sq_errors: list[float] = []
    scored_matches: list[tuple[float, bool]] = []
    fp_breakdown: dict[str, int] = {}

    all_frames = sorted(set(ball_gt.keys()) | set(pred_by_frame.keys()))
    total_positives = sum(1 for g in ball_gt.values() if g.visible and g.normalized_x is not None)

    for frame_idx in all_frames:
        gt = ball_gt.get(frame_idx)
        pred = pred_by_frame.get(frame_idx)
        gt_has_ball = (
            gt is not None
            and gt.visible
            and gt.normalized_x is not None
            and gt.normalized_y is not None
        )
        is_occluded = gt_has_ball and gt is not None and gt.visibility_class == 3
        if is_occluded:
            occ_total += 1

        if pred is None:
            if gt_has_ball:
                fn += 1
            continue

        if (
            gt_has_ball
            and gt is not None
            and gt.normalized_x is not None
            and gt.normalized_y is not None
        ):
            err = _pixel_distance(
                pred.normalized_x,
                pred.normalized_y,
                gt.normalized_x,
                gt.normalized_y,
                ref_width,
                ref_height,
            )
            if err <= tau_px:
                tp += 1
                sq_errors.append(err * err)
                scored_matches.append((pred.confidence, True))
                if is_occluded:
                    occ_hit += 1
            else:
                fp += 1
                fn += 1
                scored_matches.append((pred.confidence, False))
                cat = _classify_fp(pred, gt)
                fp_breakdown[cat] = fp_breakdown.get(cat, 0) + 1
        else:
            fp += 1
            scored_matches.append((pred.confidence, False))
            cat = _classify_fp(pred, gt)
            fp_breakdown[cat] = fp_breakdown.get(cat, 0) + 1

    precision = tp / (tp + fp) if (tp + fp) > 0 else 0.0
    recall = tp / (tp + fn) if (tp + fn) > 0 else 0.0
    f1 = (2 * precision * recall / (precision + recall)) if (precision + recall) > 0 else 0.0

    row.precision = precision
    row.recall = recall
    row.f1_at_tau = f1
    row.pr_auc = _compute_pr_auc(scored_matches, total_positives)
    row.rmse_px = math.sqrt(sum(sq_errors) / len(sq_errors)) if sq_errors else None
    row.occluded_recall = (occ_hit / occ_total) if occ_total > 0 else None
    row.fp_breakdown = fp_breakdown
    return row


def _merge_intervals(intervals: list[TimeInterval]) -> list[TimeInterval]:
    cleaned = sorted(
        (iv for iv in intervals if iv.end_seconds > iv.start_seconds),
        key=lambda iv: iv.start_seconds,
    )
    if not cleaned:
        return []
    merged = [cleaned[0]]
    for current in cleaned[1:]:
        prev = merged[-1]
        if current.start_seconds <= prev.end_seconds:
            merged[-1] = TimeInterval(
                start_seconds=prev.start_seconds,
                end_seconds=max(prev.end_seconds, current.end_seconds),
            )
        else:
            merged.append(current)
    return merged


def _intervals_duration(intervals: list[TimeInterval]) -> float:
    return sum(iv.end_seconds - iv.start_seconds for iv in intervals)


def _intervals_intersection(a: list[TimeInterval], b: list[TimeInterval]) -> float:
    total = 0.0
    i = 0
    j = 0
    while i < len(a) and j < len(b):
        start = max(a[i].start_seconds, b[j].start_seconds)
        end = min(a[i].end_seconds, b[j].end_seconds)
        if end > start:
            total += end - start
        if a[i].end_seconds < b[j].end_seconds:
            i += 1
        else:
            j += 1
    return total


def evaluate_slicing_run(
    run: SlicingAblationRun,
    rallies_gt: tuple[TimeInterval, ...] | None,
    total_duration_seconds: float,
) -> SlicingEvalRow:
    pred_merged = _merge_intervals(
        [TimeInterval(iv.start_seconds, iv.end_seconds) for iv in run.intervals if iv.is_included]
    )
    pred_dur = _intervals_duration(pred_merged)
    dead_removed = (
        1.0 - (pred_dur / total_duration_seconds)
        if total_duration_seconds > 0
        else run.summary.dead_time_removed_ratio
    )
    row = SlicingEvalRow(
        signal_config=run.summary.signal_config,
        intervals_count=len(pred_merged),
        active_duration_s=pred_dur,
        dead_time_removed_ratio=max(0.0, min(1.0, dead_removed)),
        elapsed_ms=run.summary.elapsed_milliseconds,
    )
    if not rallies_gt:
        return row

    gt_merged = _merge_intervals(list(rallies_gt))
    gt_dur = _intervals_duration(gt_merged)
    inter = _intervals_intersection(pred_merged, gt_merged)
    union = pred_dur + gt_dur - inter
    dead_total = max(0.0, total_duration_seconds - gt_dur)
    leaked_dead = max(0.0, pred_dur - inter)

    row.rally_iou = (inter / union) if union > 0 else 0.0
    row.active_recall = (inter / gt_dur) if gt_dur > 0 else 0.0
    row.dead_time_leakage = (leaked_dead / dead_total) if dead_total > 0 else 0.0
    return row


# ---------------------------------------------------------------------------
# Formatting
# ---------------------------------------------------------------------------


def _fmt_pct(value: float | None) -> str:
    return "-" if value is None else f"{value * 100:.1f}%"


def _fmt_float(value: float | None, decimals: int = 2) -> str:
    return "-" if value is None else f"{value:.{decimals}f}"


def render_markdown_report(
    sidecar: MatchSidecar,
    tracking_rows: list[BallTrackingEvalRow],
    slicing_rows: list[SlicingEvalRow],
    tau_px: float,
) -> str:
    lines: list[str] = [
        f"# OpenRally Ablation Report (`{sidecar.match_id}`)",
        "",
        f"- **Sport:** {sidecar.sport} | **Duration:** {sidecar.total_duration_seconds:.1f}s "
        f"| **Schema:** v{sidecar.schema_version} | **Threshold:** $\\tau={tau_px:.1f}$ px",
        "",
        "## Ball-Tracking Ablation",
        "",
        "| Backend | Frames | Detections | ms/frame | Precision | Recall | "
        f"F1@{tau_px:.0f}px | PR-AUC | RMSE (px) | Occluded Recall | FP Breakdown |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    for row in tracking_rows:
        fp_str = (
            ", ".join(f"{k}:{v}" for k, v in sorted(row.fp_breakdown.items()))
            if row.fp_breakdown
            else "-"
        )
        lines.append(
            f"| `{row.backend_id}` | {row.frames_processed} | {row.detections} | "
            f"{row.ms_per_frame:.2f} | {_fmt_pct(row.precision)} | {_fmt_pct(row.recall)} | "
            f"{_fmt_pct(row.f1_at_tau)} | {_fmt_pct(row.pr_auc)} | {_fmt_float(row.rmse_px)} | "
            f"{_fmt_pct(row.occluded_recall)} | {fp_str} |"
        )

    lines.extend(
        [
            "",
            "## Rally-Slicing Ablation",
            "",
            "| Signal Config | Intervals | Active (s) | Dead-Time Removed | "
            "Rally IoU | Active Recall | Dead-Time Leakage | Elapsed (ms) |",
            "|---|---:|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for row in slicing_rows:
        lines.append(
            f"| `{row.signal_config}` | {row.intervals_count} | {row.active_duration_s:.1f} | "
            f"{_fmt_pct(row.dead_time_removed_ratio)} | {_fmt_pct(row.rally_iou)} | "
            f"{_fmt_pct(row.active_recall)} | {_fmt_pct(row.dead_time_leakage)} | "
            f"{row.elapsed_ms:.1f} |"
        )
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Synthetic Fixture Self-Test
# ---------------------------------------------------------------------------


def _write_synthetic_fixture(root: Path) -> tuple[Path, Path, Path]:
    tracks_dir = root / "tracks"
    gt_dir = root / "ground_truth"
    tracks_dir.mkdir(parents=True, exist_ok=True)
    gt_dir.mkdir(parents=True, exist_ok=True)

    # 120s synthetic tennis match (2 x 60s segments) with 4 true rallies (~34s active, ~86s dead).
    gt_rallies = [
        {"startSeconds": 8.0, "endSeconds": 16.0},
        {"startSeconds": 35.0, "endSeconds": 45.0},
        {"startSeconds": 68.0, "endSeconds": 76.0},
        {"startSeconds": 98.0, "endSeconds": 106.0},
    ]
    (gt_dir / "rallies_gt.jsonl").write_text(
        "\n".join(json.dumps(r) for r in gt_rallies) + "\n", encoding="utf-8"
    )

    # 120 labeled frames (60 visible including 10 occluded, 60 dead-time/absent with distractors).
    gt_ball_rows: list[dict[str, Any]] = []
    classical_obs: list[dict[str, Any]] = []
    wasb_obs: list[dict[str, Any]] = []

    for frame in range(120):
        t = frame / 60.0
        distractors = [
            {
                "category": "shoes",
                "normalizedX": 0.25,
                "normalizedY": 0.78,
                "radiusNormalized": 0.03,
            },
            {
                "category": "adjacent_court",
                "normalizedX": 0.90,
                "normalizedY": 0.35,
                "radiusNormalized": 0.03,
            },
        ]
        if frame < 60:
            gt_x = 0.20 + 0.01 * frame
            gt_y = 0.30 + 0.15 * math.sin(frame / 8.0)
            vis_cls = 3 if frame % 6 == 0 else 1
            gt_ball_rows.append(
                {
                    "frameIndex": frame,
                    "visible": True,
                    "visibilityClass": vis_cls,
                    "normalizedX": gt_x,
                    "normalizedY": gt_y,
                    "distractorZones": distractors,
                }
            )
            # Classical tracker misses occluded frames and some far-court frames, drifts slightly.
            if vis_cls != 3 and frame % 4 != 0:
                classical_obs.append(
                    {
                        "frameIndex": frame,
                        "timestampSeconds": t,
                        "normalizedX": gt_x + 0.004,
                        "normalizedY": gt_y - 0.004,
                        "confidence": 0.65,
                        "isInterpolated": False,
                    }
                )
            # WASB CoreML catches nearly all visible + 80% of occluded frames with tight error.
            if not (vis_cls == 3 and frame in (0, 6)):
                wasb_obs.append(
                    {
                        "frameIndex": frame,
                        "timestampSeconds": t,
                        "normalizedX": gt_x + 0.0015,
                        "normalizedY": gt_y + 0.001,
                        "confidence": 0.94 if vis_cls == 1 else 0.78,
                        "isInterpolated": False,
                    }
                )
        else:
            gt_ball_rows.append(
                {
                    "frameIndex": frame,
                    "visible": False,
                    "visibilityClass": 0,
                    "normalizedX": None,
                    "normalizedY": None,
                    "distractorZones": distractors,
                }
            )
            # Inject realistic shoe & adjacent-court FPs for classical tracker, far fewer for WASB.
            if frame in (62, 65, 70, 75):
                classical_obs.append(
                    {
                        "frameIndex": frame,
                        "timestampSeconds": t,
                        "normalizedX": 0.252,
                        "normalizedY": 0.782,
                        "confidence": 0.52,
                        "isInterpolated": False,
                    }
                )
            if frame in (80, 84, 88):
                classical_obs.append(
                    {
                        "frameIndex": frame,
                        "timestampSeconds": t,
                        "normalizedX": 0.901,
                        "normalizedY": 0.351,
                        "confidence": 0.49,
                        "isInterpolated": False,
                    }
                )
            if frame == 92:
                wasb_obs.append(
                    {
                        "frameIndex": frame,
                        "timestampSeconds": t,
                        "normalizedX": 0.902,
                        "normalizedY": 0.349,
                        "confidence": 0.41,
                        "isInterpolated": False,
                    }
                )

    (gt_dir / "ball_gt.jsonl").write_text(
        "\n".join(json.dumps(r) for r in gt_ball_rows) + "\n", encoding="utf-8"
    )
    (tracks_dir / "none.jsonl").write_text("", encoding="utf-8")
    (tracks_dir / "classical-motion-color.jsonl").write_text(
        "\n".join(json.dumps(r) for r in classical_obs) + "\n", encoding="utf-8"
    )
    (tracks_dir / "wasb-coreml.jsonl").write_text(
        "\n".join(json.dumps(r) for r in wasb_obs) + "\n", encoding="utf-8"
    )

    sidecar_payload = {
        "schemaVersion": 1,
        "matchID": "SELFTEST-0001",
        "createdAt": "2026-12-26T18:00:00Z",
        "sport": "tennis",
        "segments": [
            {
                "index": 0,
                "filename": "seg_0000.mov",
                "startOffsetSeconds": 0.0,
                "durationSeconds": 60.0,
                "byteSize": 94371840,
                "finalized": True,
            },
            {
                "index": 1,
                "filename": "seg_0001.mov",
                "startOffsetSeconds": 60.0,
                "durationSeconds": 60.0,
                "byteSize": 94371840,
                "finalized": True,
            },
        ],
        "slicingRuns": [
            {
                "summary": {
                    "backendID": "none",
                    "signalConfig": "watch-only",
                    "elapsedMilliseconds": 1.2,
                    "framesProcessed": 7200,
                    "detectionsCount": 4,
                    "activeDurationSeconds": 40.0,
                    "deadTimeRemovedRatio": 0.6667,
                },
                "intervals": [
                    {"id": "w1", "startSeconds": 6.0, "endSeconds": 16.0, "isIncluded": True},
                    {"id": "w2", "startSeconds": 35.0, "endSeconds": 45.0, "isIncluded": True},
                    {"id": "w3", "startSeconds": 66.0, "endSeconds": 76.0, "isIncluded": True},
                    {"id": "w4", "startSeconds": 96.0, "endSeconds": 106.0, "isIncluded": True},
                ],
            },
            {
                "summary": {
                    "backendID": "none",
                    "signalConfig": "audio-only",
                    "elapsedMilliseconds": 118.4,
                    "framesProcessed": 7200,
                    "detectionsCount": 24,
                    "activeDurationSeconds": 42.0,
                    "deadTimeRemovedRatio": 0.65,
                },
                "intervals": [
                    {"id": "a1", "startSeconds": 7.5, "endSeconds": 16.5, "isIncluded": True},
                    {"id": "a2", "startSeconds": 22.0, "endSeconds": 28.0, "isIncluded": True},
                    {"id": "a3", "startSeconds": 34.5, "endSeconds": 45.5, "isIncluded": True},
                    {"id": "a4", "startSeconds": 67.5, "endSeconds": 76.5, "isIncluded": True},
                    {"id": "a5", "startSeconds": 97.5, "endSeconds": 106.5, "isIncluded": True},
                ],
            },
            {
                "summary": {
                    "backendID": "none",
                    "signalConfig": "motion-only",
                    "elapsedMilliseconds": 310.0,
                    "framesProcessed": 600,
                    "detectionsCount": 14,
                    "activeDurationSeconds": 41.0,
                    "deadTimeRemovedRatio": 0.6583,
                },
                "intervals": [
                    {"id": "m1", "startSeconds": 7.0, "endSeconds": 17.0, "isIncluded": True},
                    {"id": "m2", "startSeconds": 34.0, "endSeconds": 46.0, "isIncluded": True},
                    {"id": "m3", "startSeconds": 67.0, "endSeconds": 78.0, "isIncluded": True},
                    {"id": "m4", "startSeconds": 98.0, "endSeconds": 106.0, "isIncluded": True},
                ],
            },
            {
                "summary": {
                    "backendID": "none",
                    "signalConfig": "fused",
                    "elapsedMilliseconds": 430.0,
                    "framesProcessed": 7200,
                    "detectionsCount": 28,
                    "activeDurationSeconds": 36.0,
                    "deadTimeRemovedRatio": 0.70,
                },
                "intervals": [
                    {"id": "f1", "startSeconds": 7.5, "endSeconds": 16.2, "isIncluded": True},
                    {"id": "f2", "startSeconds": 34.8, "endSeconds": 45.2, "isIncluded": True},
                    {"id": "f3", "startSeconds": 67.8, "endSeconds": 76.3, "isIncluded": True},
                    {"id": "f4", "startSeconds": 97.8, "endSeconds": 106.2, "isIncluded": True},
                ],
            },
        ],
        "trackingRuns": [
            {
                "summary": {
                    "backendID": "none",
                    "signalConfig": "fused",
                    "elapsedMilliseconds": 4.8,
                    "framesProcessed": 120,
                    "detectionsCount": 0,
                    "activeDurationSeconds": 36.0,
                    "deadTimeRemovedRatio": 0.70,
                },
                "observationsFile": "tracks/none.jsonl",
            },
            {
                "summary": {
                    "backendID": "classical-motion-color",
                    "signalConfig": "fused",
                    "elapsedMilliseconds": 180.0,
                    "framesProcessed": 120,
                    "detectionsCount": len(classical_obs),
                    "activeDurationSeconds": 36.0,
                    "deadTimeRemovedRatio": 0.70,
                },
                "observationsFile": "tracks/classical-motion-color.jsonl",
            },
            {
                "summary": {
                    "backendID": "wasb-coreml",
                    "signalConfig": "fused",
                    "elapsedMilliseconds": 468.0,
                    "framesProcessed": 120,
                    "detectionsCount": len(wasb_obs),
                    "activeDurationSeconds": 36.0,
                    "deadTimeRemovedRatio": 0.70,
                },
                "observationsFile": "tracks/wasb-coreml.jsonl",
            },
        ],
        "clockOffsetSeconds": 0.035,
    }
    (root / "match.sidecar.json").write_text(
        json.dumps(sidecar_payload, indent=2) + "\n", encoding="utf-8"
    )
    return root, gt_dir / "ball_gt.jsonl", gt_dir / "rallies_gt.jsonl"


def run_self_test(output_format: str = "markdown") -> None:
    """Create a synthetic Match Sidecar bundle, evaluate it, and assert invariants."""
    with tempfile.TemporaryDirectory(prefix="openrally_ablation_") as tmp:
        root, ball_gt_path, rallies_gt_path = _write_synthetic_fixture(Path(tmp))
        sidecar = load_sidecar(root)
        ball_gt = load_ball_gt(ball_gt_path)
        rallies_gt = load_rallies_gt(rallies_gt_path)

        tracking_rows = [evaluate_ball_tracking_run(run, ball_gt) for run in sidecar.tracking_runs]
        slicing_rows = [
            evaluate_slicing_run(run, rallies_gt, sidecar.total_duration_seconds)
            for run in sidecar.slicing_runs
        ]

        by_backend = {row.backend_id: row for row in tracking_rows}
        assert by_backend["none"].f1_at_tau == 0.0
        assert (by_backend["classical-motion-color"].f1_at_tau or 0.0) > 0.5
        assert (by_backend["wasb-coreml"].f1_at_tau or 0.0) > (
            by_backend["classical-motion-color"].f1_at_tau or 0.0
        )
        assert by_backend["classical-motion-color"].fp_breakdown.get("shoes", 0) == 4
        assert by_backend["classical-motion-color"].fp_breakdown.get("adjacent_court", 0) == 3

        by_signal = {row.signal_config: row for row in slicing_rows}
        assert (by_signal["fused"].rally_iou or 0.0) > (by_signal["audio-only"].rally_iou or 0.0)
        assert (by_signal["fused"].dead_time_leakage or 1.0) < (
            by_signal["audio-only"].dead_time_leakage or 0.0
        )

        # Verify iOS MatchRepository bundle layout (`sidecar.json` + top-level fallbacks).
        ios_bundle = Path(tmp) / "ios_bundle"
        ios_bundle.mkdir(parents=True, exist_ok=True)
        (ios_bundle / "tracks_wasb-coreml.jsonl").write_text(
            json.dumps(
                {
                    "frameIndex": 1,
                    "timestampSeconds": 0.0167,
                    "normalizedX": 0.5,
                    "normalizedY": 0.4,
                    "confidence": 0.91,
                    "isInterpolated": False,
                }
            )
            + "\n",
            encoding="utf-8",
        )
        ios_sidecar_payload = {
            "schemaVersion": 1,
            "matchID": "IOS-BUNDLE-0001",
            "createdAt": "2026-12-26T18:05:00Z",
            "sport": "tennis",
            "segments": [
                {
                    "index": 0,
                    "filename": "seg_0000.mov",
                    "startOffsetSeconds": 0.0,
                    "durationSeconds": 18.0,
                    "byteSize": 1024,
                    "finalized": True,
                }
            ],
            "slicingRuns": [
                {
                    "config": {"presetName": "fused"},
                    "intervals": [
                        {"id": "r1", "startSeconds": 1.0, "endSeconds": 5.0, "isIncluded": True}
                    ],
                    "summary": {
                        "elapsedMilliseconds": 12.0,
                        "framesProcessed": 1080,
                        "detectionsCount": 1,
                        "activeDurationSeconds": 4.0,
                        "deadTimeRemovedRatio": 0.7778,
                    },
                }
            ],
            "trackingRuns": [
                {
                    "backendID": "wasb-coreml",
                    "observationsFile": "tracks_wasb-coreml.jsonl",
                    "summary": {
                        "elapsedMilliseconds": 4.2,
                        "framesProcessed": 1,
                        "detectionsCount": 1,
                        "activeDurationSeconds": 4.0,
                        "deadTimeRemovedRatio": 0.7778,
                    },
                }
            ],
            "clockOffsetSeconds": 0.012,
        }
        (ios_bundle / "sidecar.json").write_text(
            json.dumps(ios_sidecar_payload, indent=2) + "\n", encoding="utf-8"
        )
        ios_loaded = load_sidecar(ios_bundle)
        assert ios_loaded.match_id == "IOS-BUNDLE-0001"
        assert ios_loaded.slicing_runs[0].summary.signal_config == "fused"
        assert ios_loaded.tracking_runs[0].summary.backend_id == "wasb-coreml"
        assert len(ios_loaded.tracking_runs[0].observations) == 1

        # Verify `*_sidecar.json` directory fallback.
        prefixed_bundle = Path(tmp) / "prefixed_bundle"
        prefixed_bundle.mkdir(parents=True, exist_ok=True)
        (prefixed_bundle / "match_0001_sidecar.json").write_text(
            json.dumps(ios_sidecar_payload), encoding="utf-8"
        )
        assert load_sidecar(prefixed_bundle).match_id == "IOS-BUNDLE-0001"

        _emit_output(sidecar, tracking_rows, slicing_rows, DEFAULT_TAU_PX, output_format)
        print("\n[OK] ablation_eval.py --self-test passed all assertions.")


def _emit_output(
    sidecar: MatchSidecar,
    tracking_rows: list[BallTrackingEvalRow],
    slicing_rows: list[SlicingEvalRow],
    tau_px: float,
    output_format: str,
) -> None:
    if output_format == "json":
        payload = {
            "matchID": sidecar.match_id,
            "schemaVersion": sidecar.schema_version,
            "tauPx": tau_px,
            "ballTracking": [asdict(r) for r in tracking_rows],
            "rallySlicing": [asdict(r) for r in slicing_rows],
        }
        print(json.dumps(payload, indent=2))
    else:
        print(render_markdown_report(sidecar, tracking_rows, slicing_rows, tau_px))


def run_evaluation(
    sidecar_dir: Path | None,
    ball_gt_path: Path | None,
    rallies_gt_path: Path | None,
    tau_px: float,
    ref_width: int,
    ref_height: int,
    output_format: str,
    self_test: bool,
) -> None:
    if self_test:
        run_self_test(output_format=output_format)
        return

    if sidecar_dir is None:
        raise ValueError("Provide --sidecar-dir or pass --self-test.")

    sidecar = load_sidecar(sidecar_dir)
    base_dir = sidecar_dir if sidecar_dir.is_dir() else sidecar_dir.parent

    resolved_ball_gt = ball_gt_path or (base_dir / "ground_truth" / "ball_gt.jsonl")
    resolved_rallies_gt = rallies_gt_path or (base_dir / "ground_truth" / "rallies_gt.jsonl")

    ball_gt = load_ball_gt(resolved_ball_gt) if resolved_ball_gt.exists() else None
    rallies_gt = load_rallies_gt(resolved_rallies_gt) if resolved_rallies_gt.exists() else None

    tracking_rows = [
        evaluate_ball_tracking_run(
            run,
            ball_gt,
            tau_px=tau_px,
            ref_width=ref_width,
            ref_height=ref_height,
        )
        for run in sidecar.tracking_runs
    ]
    slicing_rows = [
        evaluate_slicing_run(run, rallies_gt, sidecar.total_duration_seconds)
        for run in sidecar.slicing_runs
    ]
    _emit_output(sidecar, tracking_rows, slicing_rows, tau_px, output_format)


def _build_argparse() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Compute OpenRally ball-tracking and rally-slicing ablation tables."
    )
    parser.add_argument(
        "--sidecar-dir",
        type=Path,
        default=None,
        help="Path to OpenRally Match Sidecar directory or match.sidecar.json.",
    )
    parser.add_argument("--ball-gt", type=Path, default=None, help="Optional ball GT JSONL path.")
    parser.add_argument(
        "--rallies-gt", type=Path, default=None, help="Optional rally intervals GT JSON/JSONL."
    )
    parser.add_argument("--tau-px", type=float, default=DEFAULT_TAU_PX)
    parser.add_argument("--ref-width", type=int, default=DEFAULT_REF_WIDTH)
    parser.add_argument("--ref-height", type=int, default=DEFAULT_REF_HEIGHT)
    parser.add_argument("--format", choices=["markdown", "json"], default="markdown")
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run end-to-end synthetic Match Sidecar ablation self-test.",
    )
    return parser


if click is not None:

    @click.command()
    @click.option(
        "--sidecar-dir",
        type=click.Path(path_type=Path),
        default=None,
        help="Path to OpenRally Match Sidecar directory or match.sidecar.json.",
    )
    @click.option(
        "--ball-gt",
        type=click.Path(path_type=Path),
        default=None,
        help="Optional ground-truth ball JSONL file.",
    )
    @click.option(
        "--rallies-gt",
        type=click.Path(path_type=Path),
        default=None,
        help="Optional ground-truth rally intervals JSON/JSONL file.",
    )
    @click.option("--tau-px", type=float, default=DEFAULT_TAU_PX, show_default=True)
    @click.option("--ref-width", type=int, default=DEFAULT_REF_WIDTH, show_default=True)
    @click.option("--ref-height", type=int, default=DEFAULT_REF_HEIGHT, show_default=True)
    @click.option(
        "--format",
        "output_format",
        type=click.Choice(["markdown", "json"]),
        default="markdown",
        show_default=True,
    )
    @click.option(
        "--self-test",
        is_flag=True,
        help="Run built-in synthetic Match Sidecar ablation self-test.",
    )
    def main(
        sidecar_dir: Path | None,
        ball_gt: Path | None,
        rallies_gt: Path | None,
        tau_px: float,
        ref_width: int,
        ref_height: int,
        output_format: str,
        self_test: bool,
    ) -> None:
        """Evaluate OpenRally Match Sidecar bundles and render ablation tables."""
        run_evaluation(
            sidecar_dir=sidecar_dir,
            ball_gt_path=ball_gt,
            rallies_gt_path=rallies_gt,
            tau_px=tau_px,
            ref_width=ref_width,
            ref_height=ref_height,
            output_format=output_format,
            self_test=self_test,
        )

else:

    def main() -> None:
        args = _build_argparse().parse_args()
        run_evaluation(
            sidecar_dir=args.sidecar_dir,
            ball_gt_path=args.ball_gt,
            rallies_gt_path=args.rallies_gt,
            tau_px=args.tau_px,
            ref_width=args.ref_width,
            ref_height=args.ref_height,
            output_format=args.format,
            self_test=args.self_test,
        )


if __name__ == "__main__":
    main()
