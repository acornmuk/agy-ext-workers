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
1. **Batched Preflight + Turn-0 Snapshot (1 shell call, a few seconds)** — combine these into a single command:
   - Workspace exists, current branch, and `git status --short` (if pre-existing uncommitted changes exist, record them in the snapshot to leave alone; stop only on an unexpected conflict with target files).
   - Toolchain and test-runner availability (`command -v` / `--version` only — **never** run builds, test collection, or test suites during preflight).
   - Key directory layout (10–20 lines max for the Turn-0 snapshot).
   - **Baseline (only when uncommitted changes exist)** — capture it before Turn 1 without touching the worktree, and keep it for every turn of the task:
     - Tracked: `BASE_STASH=$(git stash create)`, which saves both the index and the worktree. Record the printed hash, since shell variables do not persist between calls; it is empty only when no tracked file is dirty.
     - Untracked: save the `git ls-files --others --exclude-standard` list. `git stash create` skips untracked files, so also copy any untracked target the worker will edit to a temp directory outside the repo.
     - Unborn repo (no commits yet): skip `git stash create` and every `HEAD` diff; copy the existing target files as snapshots and compare against those instead.

   Stop before calling a worker only if the workspace or required toolchain is actually missing/broken. Never discard existing changes.
2. **Shallow Inspection (in parallel with Step 1 when targets are known)** — locate only the target file paths, key symbol names, and verification command. Do **not** deep-read whole files or chase long call chains that the executor will read directly; dispatch Turn 1 as soon as scope and acceptance criteria are clear.
3. Draft a concise plan:
   - **Acceptance Criteria**: Observable outcomes that prove completion.
   - **Decisions**: Settle minor ambiguities upfront and record them in the packet.
   - **Step Partitioning**: Split only where Phase 3 review could accept one task and reject its neighbor. Each packet must end with an independently testable result and fit comfortably in a single executor turn.
   - **Verification**: Focused check for iteration + one `Final check` command that AGY can re-run locally in Phase 3.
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
- **Default — Claude Opus** (`run_opus_worker.sh` / `.ps1`): `--effort medium` (default), `high` (complex multi-file logic/debugging), `xhigh` (deep algorithmic/concurrency work).
- **Optional / Fallback — Codex** (`run_codex_worker.sh` / `.ps1`): Use when requested or when Opus stalls/hits limits. Pass `--persist` on Turn 1 so follow-up turns can resume; `--effort medium` (default), `high`, or `xhigh`.

### Invocation Pattern
Override paths with `OPUS_WORKER_SCRIPT` / `CODEX_WORKER_SCRIPT` if set; default sibling paths live under `${HOME}/.gemini/config/skills/` (full per-backend and `--resume` examples are in `references/executor-brief-template.md`).

- **Linux/macOS**:
  ```bash
  "${OPUS_WORKER_SCRIPT:-${HOME}/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh}" \
    --cwd "/absolute/path/to/workspace" --effort medium --compact <<'EOF'
  <bounded task packet>
  EOF
  ```
- **Windows (PowerShell 5.1/7+)**: Write UTF-8 (no BOM) to a temp file and pass `--prompt-file` to `run_opus_worker.ps1` (or `run_codex_worker.ps1`) with matching flags, including `--compact`.
- **Follow-up turns**: Add `--resume "<session_id>"` (for Codex, pass `--persist` on Turn 1 and replace it with `--resume "<session_id>"` on follow-up turns).
- **Pre-turn snapshot**: Phase 4 judges each turn against the worktree as it was just before that turn's dispatch. For Turn 1 this is the Turn-0 baseline. Before any later turn (resumed or fresh) on an already-modified worktree, record all three without touching the worktree, and keep the output:
  - `git status --short`
  - `git stash create` — the printed hash is `PRE_STASH`; empty means no tracked file is dirty, so use `HEAD`.
  - `git ls-files --others --exclude-standard`, then the same list piped to `git hash-object -w --stdin-paths` — content hashes in list order (restore a file with `git cat-file blob <hash>`).

  On an unborn repo, copy the current files instead, as in Phase 1. This snapshot never replaces the Turn-0 baseline.
- **`--compact` (default here)**: stdout carries only the worker's final answer (head 1/3 + tail 2/3 when over `--max-chars`, default `12000`). The full raw JSONL stays in the file shown as `log=<path>` on stderr; open it only when the summary is not enough.

### Mandatory Execution Rules
- `run_command` params: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- **No polling (background task ID only)**: When `run_command` returns a background task ID, end your turn with no more tool calls and wait for the completion notification (0-token wait).
- **Synchronous exit**: If `run_command` exits within 500ms instead of returning a task ID, no notification will arrive; inspect the exit code, stderr, and output immediately. Enter Phase 3 on exit 0 with `STATUS: DONE` or `STATUS: DONE_WITH_CONCERNS`; go to Phase 4 on a non-zero exit (e.g. invalid flags, missing binary, fast auth/API failure) or any other/missing status.
- **Check-in on timeout only**: If `NotificationTimeoutSeconds` fires, call `manage_task(status)` once, summarize progress briefly, and keep waiting. With `--compact`, stdout stays empty until exit, so read the last few lines of `log=<path>` for progress.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.
- Record `[opus-worker] session_id=<id>` or `[codex-worker] session_id=<id>` printed to stderr on exit.

---

## Phase 3 — Gated Review (AGY)

Never accept a completion claim without proof. Enter Stage 1 only when the worker exited with **code 0** AND reported `STATUS: DONE` or `STATUS: DONE_WITH_CONCERNS`; a non-zero exit, a missing/invalid `STATUS:` line, or any other status goes straight to Phase 4. Run the stages in order; any failure is a Review **FAIL**.

### Stage 1 — Deterministic Verification Gate
- Independently execute the task's `Final check` command locally and observe **exit code 0** before any PASS (sole exception: pre-existing failures, below). Worker-reported output never substitutes for this run.
- Any new or unverified failure is an automatic Review **FAIL**.
- **Pre-existing failures**: If the failures look pre-existing, run the same command on the unmodified baseline (a temporary `git worktree` at `${BASE_STASH:-HEAD}`, or a recorded baseline run). Pass only when every failure reproduces there and no new ones appear, and list them in the Final Report.
- Strictly docs-only tasks with no runnable test/lint command: mark the `Final check` **N/A** explicitly and run a deterministic syntax/consistency check instead (e.g. `git diff --check`, balanced code fences, valid links).

### Stage 2 — Spec & Diff Review
- **Spec**: Verify every Acceptance Criterion against the code and observed outputs.
- **Diff**: Inspect `git status --short` and `git diff HEAD` (staged and unstaged), and read every newly created untracked file in full (`git ls-files --others --exclude-standard` vs the Turn-0 list). Look for out-of-scope edits, unintended refactors, unhandled edge cases, or leftover debug code.
- **Dirty at Turn 0**: Isolate the worker's edits and verify that pre-existing uncommitted changes were untouched (set `BASE_STASH` to the recorded hash first):
  - Tracked files: `git diff "${BASE_STASH:-HEAD}"`.
  - Staged contents: `git diff --cached "${BASE_STASH}^2"` (parent 2 is the saved index) when `BASE_STASH` is non-empty, otherwise `git diff --cached HEAD`. Any output is an index change made after Turn 0.
  - Untracked targets: compare with their baseline copies.

### Stage 3 — Cross-Model Read-Only Adversarial Review (optional)
Use for high-risk tasks (security/auth, concurrency, complex algorithms, large multi-file refactors) or on user request. Send **Template 4** to the *other* model in a fresh session:

| Implemented by | Reviewer | Flags |
| --- | --- | --- |
| Opus | `run_codex_worker` | `--sandbox read-only --effort medium --compact` |
| Codex | `run_opus_worker` | `--read-only --effort medium --compact` |

- The reviewer has no write access and must actively try to **disprove** the change: spec/contract violations, edge cases, regressions, false assumptions.
- Check each finding against the code. Any material defect is a Review **FAIL**; note non-material findings in the final report.
- Route the reviewer only by its `VERDICT:` line, never by the Phase 4 `STATUS:` table. A reviewer failure is not a Review **FAIL** and never reverts implementation edits.
- On a non-zero exit, a missing/invalid `VERDICT:`, or `VERDICT: INCONCLUSIVE`, fix the invocation or supply the missing evidence and re-run once in a fresh session (max 1 retry). If it still fails, stop Stage 3 and note the uncompleted review in the Final Report (ask the user on auth/quota limits).

---

## Phase 4 — Routing, Session Strategy & Circuit Breaker

Check the exit code first, then match the first applicable row top to bottom.

| Outcome | AGY Action | Session Strategy |
| --- | --- | --- |
| Non-zero exit, no worktree changes this turn (sync/argument/binary/auth failure), even when `STATUS:` and `session_id` are absent | Read stderr and fix the invocation; ask the user on auth/quota or a Stop Boundary | **Fresh session** (Template 1; Template 3 if earlier turns left edits) |
| Non-zero exit with partial edits this turn, or exit 0 with a missing/invalid `STATUS:` line | Inspect stderr, raw `log=<path>`, `git status --short`, and `git diff HEAD`; keep or revert partial edits; treat as `BLOCKED` / `REPLAN_REQUIRED` | **Fresh session + Template 3** (never `--resume`) |
| A row below calls for `--resume` but no `session_id` was captured | Send the same fix or answer as an evidence-only handoff | **Fresh session + Template 3** |
| `STATUS: DONE` + Review **PASS** | Advance to next task or finish | **Fresh session** (Template 1) for next independent task |
| `STATUS: DONE_WITH_CONCERNS` | Inspect concerns in Phase 3; patch if material, note if benign | If a fix is needed, route as Review **FAIL** |
| Review **FAIL**, 1st round, minor | Send exact defects (`file:line`) and required proof | **`--resume <session_id>`** (Template 2) |
| Review **FAIL**, 2nd round or unsound approach | Record rejected hypotheses and restate the fix | **Fresh session + Template 3** |
| `STATUS: NEEDS_CONTEXT` | Supply missing facts or decisions (ask user only on Stop Boundary) | **`--resume <session_id>`** (Template 2) |
| `STATUS: BLOCKED` / `REPLAN_REQUIRED` | Diagnose logs and repair the plan | **Fresh session + Template 3** (optionally switch Opus ↔ Codex) |

- **`--resume <session_id>`**: ONLY for the 1st minor review fix (1–2 localized defects on a sound approach), `NEEDS_CONTEXT` answers, or minor clarifications — and only while the context is clean, the last run exited 0 with a valid `STATUS:` line, and its `session_id` was captured. Otherwise use a fresh session.
- **Partial edits**: In Rows 1–2, "worktree changes" means changes the current turn introduced since its pre-turn snapshot (Phase 2; on Turn 1 it is the Turn-0 baseline, so `PRE_STASH` is `BASE_STASH`). Detect them with `git diff "${PRE_STASH:-HEAD}"`, `git status --short`, and the untracked list and hashes; edits kept from earlier turns do not count. When reverting a turn, restore only that turn's edits from its pre-turn snapshot. Keep the Turn-0 baseline for the Phase 3 full-task diff and a full-task rollback, which undoes only the worker's edits. Never restore files that were dirty at Turn 0 from `HEAD`. State in Template 3 whether the partial edits were kept or reverted.
- **Fresh Session + Evidence-Only Handoff (Template 3)**: Mandatory on the 2nd review-fix round, `BLOCKED` / `REPLAN_REQUIRED` approach pivots, a non-zero exit with partial edits, an exit-0 run with a missing/invalid `STATUS:` line, a missing `session_id` when a row calls for `--resume`, polluted context, or a backend switch (`Opus <-> Codex`). Hand over evidence only; never dump full prior transcripts.
- **Circuit Breaker**: At most **2 review-fix rounds** and **2 re-plan rounds** per task. On hitting either limit, stop and report completed work, failing evidence, attempts made, and concrete next options.

---

## Final Report
Summarize concisely once Phase 3 passes: completed scope, `git diff --stat`, observed `Final check` result and exit code (or N/A + substitute check), Stage 3 verdict if run, backend/effort/turns/`session_id`(s) used, and any open notes (working tree stays uncommitted unless commit was requested).
