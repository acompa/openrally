# OpenRally Agent Instructions

OpenRally is an MIT-licensed, open-source iOS 18+ and watchOS 11+ single-camera tennis recording, dead-time rally slicing, pluggable on-device ball-tracking, and Apple Watch scoring app paired with a Python CoreML conversion and ablation-evaluation loop.

## Repository Workflow (Trunk-Based Development on `main`)

- **Direct commits to `main` are allowed** in this repository. OpenRally uses trunk-based development protected by automated pre-commit gates rather than mandatory pull requests for routine changes.
- **If a pull request is opened** (for example, at the user's request), follow the [Pull Request Review Requirement](#pull-request-review-requirement) section at the bottom of this file.
- **Install git hooks** before making commits:
  ```bash
  pre-commit install --hook-type pre-commit --hook-type commit-msg
  ```
- **Commit message `Docs-Audit:` trailer is required** on every commit (enforced by `scripts/check_doc_audit_commit_msg.sh`). Before committing, audit `README.md`, `AGENTS.md`, `ml/README.md`, and `docs/` so nothing is contradicted by the change, update docs only when user- or integrator-visible behavior changes, and record the check in the commit message:
  ```text
  Docs-Audit: checked README.md and docs/; no user-visible doc changes needed
  ```
- Never pass `--no-verify` to bypass pre-commit hooks without explicit user approval.

## Repository Structure & Separation of Concerns

| Path | Responsibility |
| --- | --- |
| `Packages/OpenRallyCore/` | Pure Swift 6 domain package (`SWIFT_STRICT_CONCURRENCY: complete`) with zero UIKit/AppKit/SwiftUI dependencies: tennis rules/scoring, Watch offline sync & clock offset math, Match Sidecar JSON/JSONL schema, multi-signal rally slicing, pluggable/ablatable ball tracking, and theme tokens. Compiles on macOS (`swift test`), iOS 18+, and watchOS 11+. |
| `Apps/OpenRallyiOS/` | Thin SwiftUI + Apple framework layer (`AVFoundation`, `Photos`, `CoreML`, `WatchConnectivity`) for capture-first recording, post-match slicing/tracking, and lean match review. Keep domain logic in `OpenRallyCore`. |
| `Apps/OpenRallyWatch/` | Thin SwiftUI + `WatchConnectivity` glanceable Apple Watch scorer with offline-resilient event queuing. |
| `project.yml` & `OpenRally.xcodeproj` | `project.yml` is the source of truth for the Xcode project. After changing `project.yml` or adding/removing source folders under `Apps/`, run `xcodegen generate` and commit the updated `OpenRally.xcodeproj`. |
| `ml/` | `uv`-managed Python 3.11+ project for WASB-SBDT CoreML conversion (`convert_wasb.py`) and Match Sidecar ablation evaluation (`ablation_eval.py`). |
| `docs/` | Market research ([docs/market-survey.md](docs/market-survey.md)) and architecture/roadmap ([docs/architecture-and-plan.md](docs/architecture-and-plan.md)). |
| `scripts/` | Automated verification and pre-commit gate scripts. |

### Guardrails

- Keep `OpenRallyCore` strictly platform-agnostic (`Foundation`, `Accelerate`, `CoreGraphics` only) so core tests run fast on macOS without a simulator.
- Do not commit large model weights (`*.mlpackage`, `*.mlmodel`, `*.pth`, `*.pt`, `*.onnx`) or raw match footage (`*.mov`, `*.mp4`).
- Keep `README.md` focused on concepts, interfaces, and usage—do not repeat internal implementation details.

## Verification & Pre-Commit Gates

`.pre-commit-config.yaml` enforces these automated checks on `main`:

- **Swift core tests**: `./scripts/check_swift_tests.sh` (`swift test --package-path Packages/OpenRallyCore`)
- **XcodeGen spec & project sync**: `./scripts/check_xcodegen.sh`
- **iOS & watchOS Simulator compile (unsigned)**: `./scripts/check_ios_watch_build.sh`
- **Python lint, format, and syntax (`ml/`)**: `python3 -m py_compile`, `ruff check`, and `ruff format --check` (via `uv` / `ruff`)
- **Markdown local link integrity**: `./scripts/check_markdown_links.sh`
- **Commit message audit trailer**: `./scripts/check_doc_audit_commit_msg.sh` (`commit-msg` stage)

---

<!-- agent-harness:clauses (generated: edit repo-instructions/ in agent-harness) -->

## Pull Request Review Requirement

Every pull request opened by an agent in this repository must be reviewed by **two independent reviewing sub-agents** before the authoring agent completes its work or reports completion.

### 1. Spawning Reviewing Sub-Agents

- Once a pull request is opened, immediately spawn **two independent sub-agents** to review it. Automated or external bot reviews do not count toward these two sub-agents.
- Both reviewing sub-agents must run on the **same model class and reasoning/effort level** as the authoring agent (do not downgrade reviewers to a smaller, faster, or lower-effort model). If the runtime cannot match the model class or effort level (or a reviewer is unavailable), pause and surface that constraint to the user rather than silently downgrading or skipping a reviewer.
- Provide each reviewer with the PR number/URL, the PR head ref or worktree path (when working in a linked worktree), and the indicated requirements for the pull request (the user request, including any acceptance criteria and later clarifications, any linked issue/ticket, the PR description, and applicable repository constraints).
- Reviewers must keep repository files and git state unmodified (no file edits, branch switches, commits, or pushes), while still having the shell/GitHub access needed to inspect the PR and post their review directly on GitHub (do not place them in a network-disabled or no-shell read-only mode that blocks posting).
- Reviewers must form their findings independently: inspect the PR diff/metadata and repository files at the PR head without reading existing PR reviews or comments until after posting their own review.

### 2. Review Scope and Severity

Each reviewing sub-agent must independently review the pull request against the indicated requirements and classify every finding by priority:

- **P0**: Critical defects, broken behavior, security/data-loss risks, or direct violations of explicit requirements.
- **P1**: High-priority bugs, missing or partially satisfied requirements, edge-case failures, or significant correctness/maintainability gaps.
- **P2 / Lower**: Non-blocking suggestions, minor clarity or style improvements, or optional refinements.

### 3. Posting Reviews and Surfacing Findings

- Both reviewing sub-agents must **post their reviews directly on the opened pull request**, passing the explicit PR number/URL (using a comment review such as `gh pr review <PR> --comment --body-file <file>` or `gh api repos/{owner}/{repo}/pulls/{number}/reviews -f event=COMMENT -F body=@<file>` when operating under the same GitHub account as the PR author, where GitHub disallows self-approval or self-request-changes). Label each review distinctly (e.g., `Reviewer 1` / `Reviewer 2`) and include the reviewer's model/effort identifier when exposed.
- If a reviewer finds no issues, it must still post its review confirming the check against the indicated requirements and report that result to the authoring agent.
- If a reviewer fails to complete or cannot post its review to GitHub, do not silently skip it—report the failure and escalate to the user if it cannot be resolved.
- Both reviewing sub-agents must also **surface all findings and proposed changes directly to the authoring agent**, including the posted PR review URL/ID (returned directly by the REST API, or queried from the PR's reviews endpoint after `gh pr review`), severity (`P0`, `P1`, `P2`, or lower), affected files/lines, and the specific requirement or issue involved.

### 4. Authoring Agent Remediation

- Before finishing work or reporting completion, the authoring agent must **fix every P0 and P1 finding** surfaced by the reviewing sub-agents. Fixing is the default. The only exceptions are a finding that is **blocked** (it cannot be fixed, or the fix would conflict with an explicit user requirement) or **invalid** (factually wrong): escalate it to the user for review, with evidence. The authoring agent must not defer or reject a P0 or P1 finding on its own.
- Lower-priority (`P2` and lower) findings may be accepted or rejected based on whether they are worth making.
- If any fixes are made, commit and push file changes to the pull request branch (or update PR metadata as needed), re-running relevant verification checks after the edits. One review round is enough: fixes do not need a new review.

### 5. Merge into main

- Unless the user asks to leave the PR open, **merge your PR into `main` without asking for confirmation** once both independent reviews are posted, every P0/P1 is resolved (including any escalations decided by the user), and verification, required checks and approvals have passed. No findings also qualifies. Escalating a finding does not resolve it.
- Confirm the base is `main` and the head is the commit you verified. Use `gh pr merge` with `--match-head-commit <verified-sha>`. Never bypass branch protections. If the base or head changed unexpectedly, or a gate remains blocked, leave the PR open and report why.
- Verify GitHub shows the PR as merged. Report the PR URL and merge commit, or the outstanding blocker or queue status if not merged.

### 6. Required Reporting

When reporting completed work to the user, the authoring agent must include a review summary covering:

- **Surfaced findings**: What each reviewing sub-agent raised (with severities and references to the posted PR reviews).
- **Accepted changes**: Which findings were accepted, how they were resolved, and how the fixes were verified.
- **Escalated findings**: Which `P0`/`P1` findings were blocked or invalid, with the evidence (or explicitly state `None`).
- **Rejected changes**: Which `P2` and lower findings were rejected as not worth making and why (or explicitly state `None`).

<!-- /agent-harness:clauses -->
