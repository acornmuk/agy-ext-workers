---
name: external-orchestrator
description: >-
  Single-thread Planner-Executor orchestration: AGY plans, verifies, and
  re-plans while delegating bounded implementation steps to external CLI
  executors (Claude Opus default; Codex optional) with --resume or evidence-only
  handoffs and zero-token waiting.
disable-model-invocation: true
---

# External Orchestrator (AGY Planner + External CLI Executor)

Run a single-thread Planner–Executor loop: **AGY** explores read-only, plans, reviews diffs/tests, and repairs plans on friction, while an **external CLI worker** (`run_opus_worker` by default; `run_codex_worker` on request or fallback) implements bounded packets.

## Role Separation
- **AGY (Planner & Verifier)**: Read-only exploration, architectural decisions, acceptance criteria, packet drafting, diff/test verification, and re-planning. Delegate code edits to the external executor rather than editing implementation files directly.
- **External Executor**: Reads the worktree directly, implements only the assigned scope, runs verification commands, self-reviews its diff, and exits with a 4-state status report. Never spawns internal subagents/reviewers and never runs `git commit` or `git push` unless explicitly instructed.

---

## Phase 0 — Direct Answer Gate
If the request needs no file edits (Q&A, explanations, read-only review), answer directly without launching a worker.

---

## Phase 1 — Fast Preflight & Plan (1–2 turns max)
Before Turn 1, keep exploration strictly lightweight — the external executor reads the worktree directly:
1. **Batched Preflight (1 shell call, a few seconds)** — combine these into a single command:
   - Workspace exists, current branch, and `git status --short`. Leave pre-existing uncommitted changes outside the task scope untouched; pause and ask the user only if pre-existing edits on target files risk conflict or overwrite.
   - Toolchain and test-runner availability (`command -v` / `--version` only — **never** run builds, test collection, or test suites during preflight).
   - Key top-level directory layout (10–20 lines max for the packet snapshot).

   Stop before calling a worker only if the workspace or required toolchain is missing/broken, or on a target-file conflict. Never discard existing changes.
2. **Shallow Inspection (in parallel with Step 1 when targets are known)** — locate only the target file paths, key symbol names, and verification command. Do **not** deep-read whole files or chase long call chains that the executor will read directly; dispatch Turn 1 as soon as scope and acceptance criteria are clear.
3. Draft a concise plan:
   - **Acceptance Criteria**: Observable outcomes that prove completion.
   - **Decisions**: Settle minor ambiguities upfront and record them in the packet.
   - **Step Partitioning**: Split only where Phase 3 review could accept one task and reject its neighbor. Each packet must end with an independently testable result and fit comfortably in a single executor turn.
   - **Verification**: Focused check for iteration + one `Final check` command that AGY re-runs locally in Phase 3. If existing tests do not directly exercise the changed behavior or bug, include a minimal reproducer command or new unit/regression test in the packet scope as the `Final check` so weak suites cannot pass an unverified patch.
   - **Re-plan Triggers**: Conditions that require the executor to stop and escalate back to AGY.
4. **Stop Boundaries** — pause and ask the user only when a step involves:
   1. Irreversible or destructive operations (deletions, overwrites, schema migrations).
   2. Security, auth, permission, or secret boundaries.
   3. External side effects (`git push`, shared-branch merge, release/publish, external writes).
   4. Contradictory or underspecified requirements where moving forward requires guessing.

---

## Phase 2 — Executor Dispatch (`run_command`)

Read `references/executor-brief-template.md` (relative to this skill directory) before writing any packet. Write packets in English by default (if non-English UI strings, comments, or docs are required, state the target language explicitly). Pass file paths, symbol names, and settled decisions so the executor reads the worktree directly.

### Backend & Effort
Both wrappers share a symmetric CLI contract (`--cwd`, `--effort`, `--persist`, `--compact`, `--read-only`, `--timeout <sec>`, `--resume <session_id>`):
- **Default — Claude Opus** (`run_opus_worker.sh` / `.ps1`): Start Turn 1 at `--effort medium` (default); use `high` upfront only when complex multi-file architecture or concurrency is clear from the start (`xhigh`/`max` reserved for escalation or hard algorithmic work).
- **Optional / Fallback — Codex** (`run_codex_worker.sh` / `.ps1`): Use when requested, or on a Phase 4 escalation/pivot after Opus exits on quota/rate limits or repeated verification failure. If a running worker hangs without `--timeout`, **never** kill it or launch Codex on the same files concurrently — report the stall and ask the user for approval to terminate before switching backends. Pass `--persist` on Turn 1 so follow-up turns can resume (accepted as a safe no-op on Opus too).
- **Optional hard deadline**: Pass `--timeout <sec>` (or `WORKER_TIMEOUT`) when unattended runs or test suites risk hanging; on timeout the wrapper terminates the worker process tree and exits `124`.

### Invocation Pattern
Resolve script paths via `OPUS_WORKER_SCRIPT` / `CODEX_WORKER_SCRIPT` first, falling back to `GEMINI_SKILLS_DIR` (default `${HOME}/.gemini/config/skills`). Full per-backend and `--resume` snippets are in `references/executor-brief-template.md`.

- **Linux/macOS**:
  ```bash
  SKILLS_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
  "${OPUS_WORKER_SCRIPT:-${SKILLS_DIR}/opus-worker/scripts/run_opus_worker.sh}" \
    --cwd "/path/to/workspace" --effort medium --compact <<'EOF'
  <bounded task packet>
  EOF
  ```
- **Windows (PowerShell 5.1/7+)**: Write UTF-8 (no BOM) to a temp file and pass `--prompt-file` to `run_opus_worker.ps1` (or `run_codex_worker.ps1`) with matching flags, including `--compact`.
- **Follow-up turns**: Add `--resume "<session_id>"` only when eligible under Phase 4 (for Codex, pass `--persist` on Turn 1 and replace it with `--resume "<session_id>"` on follow-up turns).
- **`--compact` (default here)**: stdout carries only the worker's final answer (head 1/3 + tail 2/3 when over `--max-chars`, default `12000`). The full raw JSONL stays in the file shown as `log=<path>` on stderr; open it only when the summary is not enough.

### Mandatory Execution Rules
- `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- **No polling (background task ID only)**: When `run_command` returns a background task ID, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Synchronous exit**: If `run_command` exits within 500ms instead of returning a task ID, no notification will arrive; inspect the exit code, stderr, and output immediately. Enter Phase 3 on exit 0 with `STATUS: DONE` or `STATUS: DONE_WITH_CONCERNS`; go to Phase 4 on a non-zero exit (e.g. invalid flags, missing binary, fast auth/API failure) or any other/missing status.
- **Check-in on timeout only**: If `NotificationTimeoutSeconds` fires, call `manage_task(status)` once, read the last few lines of `log=<path>` for progress (with `--compact`, stdout stays empty until exit), summarize briefly, and keep waiting.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.
- Record `[*-worker] session_id=<id>` and `[*-worker] stats: ...` (exit code, turns, duration, tokens, cost) printed to stderr on exit.

---

## Phase 3 — Gated Review (AGY)

Never accept a completion claim without proof. Enter Stage 1 only when the worker exited with **code 0** AND reported `STATUS: DONE` or `STATUS: DONE_WITH_CONCERNS`; any non-zero exit, missing/invalid `STATUS:` line, or other status goes straight to Phase 4. Run the stages in order; any failure is a Review **FAIL**.

### Stage 1 — Deterministic Verification Gate
- Independently execute the task's `Final check` command locally and observe **exit code 0** before any PASS. Worker-reported output never substitutes for this run.
- Any new or ambiguous failure is an automatic Review **FAIL**. Pre-existing failures may be noted without failing **only** when test output and code clearly prove they lie outside the touched scope (or were confirmed out of scope upfront); list them in the Final Report.
- Strictly docs-only tasks with no runnable test/lint command: mark the `Final check` **N/A** explicitly and run a deterministic syntax/consistency check instead (e.g. `git diff --check`, balanced code fences, valid links).

### Stage 2 — Spec & Diff Review
- **Spec**: Verify every Acceptance Criterion against the code and observed outputs.
- **Diff**: Inspect `git status --short` and `git diff -- <in-scope paths>`, and read every newly created file in full. Confirm that out-of-scope files and pre-existing uncommitted changes were left untouched, and check for unintended refactors, unhandled edge cases, or leftover debug code.

### Stage 3 — Cross-Model Read-Only Adversarial Review (optional)
Use for high-risk tasks (security/auth, concurrency, complex algorithms, large multi-file refactors) or on user request. Send **Template 4** to the *other* model in a fresh session:

| Implemented by | Reviewer | Flags |
| --- | --- | --- |
| Opus | `run_codex_worker` | `--read-only --effort medium --compact` |
| Codex | `run_opus_worker` | `--read-only --effort medium --compact` |

- The reviewer has no write access and must actively try to **disprove** the change: spec/contract violations, edge cases, regressions, false assumptions.
- Check each finding against the code. Any material defect is a Review **FAIL**; note non-material findings in the final report.
- Route the reviewer only by its `VERDICT:` line, never by Phase 4 `STATUS:`. A reviewer failure never reverts implementation edits: on a non-zero exit, missing/invalid `VERDICT:`, or `INCONCLUSIVE`, fix the invocation or missing context and retry at most once in a fresh session; if still inconclusive, stop Stage 3 and note it in the Final Report (ask the user on auth/quota limits).

---

## Phase 4 — Routing, Session Strategy & Circuit Breaker

Evaluate outcomes in this order:

1. **Invocation failure (non-zero exit with no target edits this turn)**: Read stderr and fix flags/paths (ask the user on auth/quota limits or a Stop Boundary). Retry in a **fresh session** (Template 1; use Template 3 if earlier turns already modified target files).
2. **Review PASS (`STATUS: DONE`, or `DONE_WITH_CONCERNS` with only benign notes)**: Advance to the next task in a **fresh session** (Template 1) or finish.
3. **Eligible for `--resume <session_id>` (Template 2)**: Allowed **only** when the worker exited **0**, a valid `session_id` was captured, context is clean, AND the outcome is either:
   - `STATUS: NEEDS_CONTEXT` (supply missing facts/decisions; ask the user only on a Stop Boundary), or
   - **1st minor Review FAIL** (1–2 localized `file:line` defects on a sound approach, including material `DONE_WITH_CONCERNS` items).
4. **All other outcomes -> Fresh session + Evidence-Only Handoff (Template 3)**: Mandatory on a 2nd Review FAIL, unsound approach, `STATUS: BLOCKED` / `REPLAN_REQUIRED`, non-zero exit after partial edits, exit 0 with missing/invalid `STATUS:`, missing `session_id`, polluted context, or a backend switch (`Opus <-> Codex`). Inspect stderr/log and `git diff -- <in-scope paths>`, keep or revert the turn's target-file edits (never revert pre-existing out-of-scope changes), and pass evidence only — never full prior transcripts.

- **Failure-Signal Escalation**: Classify *why* a turn failed before changing effort or model. Keep `--effort medium` when fixing invocation/path errors (Rule 1), supplying missing facts (`NEEDS_CONTEXT`), or patching a single localized oversight (Rule 3). Escalate one tier (`medium` -> `high`, or `high` -> `xhigh`) or switch backend (`Opus <-> Codex`) **only** when reasoning or test verification fails despite valid context (Rule 4 -> Template 3), and reset back to `medium` on the next task packet.
- **Circuit Breaker**: At most **2 review-fix rounds** and **2 re-plan rounds** per task. On hitting either limit, stop and report completed work, failing evidence, attempts made, and concrete next options.

---

## Final Report
Summarize concisely once Phase 3 passes: completed scope, `git diff --stat`, observed `Final check` result and exit code (or N/A + substitute check), Stage 3 verdict if run, backend/effort/`session_id`(s) plus cumulative `stats:` telemetry (turns, duration, tokens/cost across attempts), and any open notes (working tree stays uncommitted unless commit was requested).
