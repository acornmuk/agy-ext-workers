---
name: external-orchestrator
description: >-
  Single-thread Planner-Executor orchestration: AGY plans, verifies, and
  re-plans while delegating bounded implementation steps to external CLI
  executors (Claude Opus 5.6 default; Codex Astra 6.3 optional) with --resume
  multi-turn handoffs and zero-token waiting.
disable-model-invocation: true
---

# External Orchestrator (AGY Planner + External CLI Executor)

Coordinate a **single-thread Planner–Executor loop** modeled on Google Antigravity's Orchestrator pattern: **AGY** owns read-only exploration, planning, verification, and re-planning, while an **external CLI worker** (`Opus 5.6` by default, `Codex Astra 6.3` on request or fallback) executes bounded implementation packets.

## Core Role Separation
- **AGY (Planner & Verifier)**:
  - Explores the codebase read-only, settles design decisions, defines Goal-Backward acceptance criteria, writes compact **Decision-complete** task packets, inspects `git diff` and test outputs, and repairs plans on friction.
  - **Do not implement code edits directly** when executing a delegated task; keep your own context clean for planning, verification, and rulings.
- **External Executor (`Opus 5.6` / `Codex Astra 6.3`)**:
  - Reads target files directly from the worktree, implements only the bounded scope, runs focused and full verification checks, self-reviews its diff, and exits with a structured 4-state report.
  - **Never spawns internal subagents or reviewers** (verification belongs to AGY).
  - **Never runs `git commit` or `git push`** unless the user explicitly requested it.

---

## Phase 0 — Direct Answer Gate
If the user's request requires **no file edits** (pure Q&A, code explanation, read-only architecture/code review), answer directly as AGY Planner without launching any external worker.

---

## Phase 1 — Read-Only Exploration & Blueprint
Before dispatching Turn 1:
1. Explore target files, symbols, dependencies, and existing test commands in **read-only** mode.
2. Produce a concise blueprint:
   - **Goal-Backward Acceptance Criteria**: observable outcomes that prove completion.
   - **Architectural Rulings**: resolve minor ambiguities upfront (*rulings, not stalls*).
   - **Step Partitioning**: keep tightly coupled edits in one packet; split cleanly separable phases into sequential tasks.
   - **Verification Commands**: focused check + full check.
   - **Explicit `Re-plan if` Triggers**: conditions that force immediate escalation back to AGY.
3. **4 Stop Boundaries** — pause and ask the user **only** if a step involves:
   1. Irreversible or destructive operations (data deletion, destructive overwrites, schema drops/migrations).
   2. Security, authentication, permission, or secret-handling boundary changes.
   3. External side effects (`git push`, shared branch merge, release/publish, external write APIs).
   4. Contradictory or underspecified requirements where every path forward is guesswork.

---

## Phase 2 — Executor Dispatch (`run_command`)

Read `references/executor-brief-template.md` (relative to this skill directory) and construct a **Bounded Task Packet** in **English by default** (explicitly instruct Korean UI strings, comments, or docs when required). Keep it **decision-complete, not source-complete**: pass file paths, symbol names, and settled rulings rather than pasting entire files.

### Backend & Effort Selection
- **Default**: **Claude Opus 5.6** via `run_opus_worker.sh`
  - `--effort medium` (default for well-specified work), `--effort high` (complex multi-file logic/debugging), `--effort xhigh` (deep algorithmic/concurrency issues).
- **Optional / Fallback**: **Codex Astra 6.3** via `run_codex_worker.sh` (when requested by the user, or offered as cross-check/fallback if Opus hits limits or stalls)
  - Always pass `--persist` on Turn 1 so the thread can be resumed; pass `--effort medium` (default) / `high` / `xhigh`.

### Invocation Commands
Use `OPUS_WORKER_SCRIPT` / `CODEX_WORKER_SCRIPT` overrides if set; otherwise resolve sibling skill scripts under `${HOME}/.gemini/config/skills/`:

**Opus 5.6 — Turn 1 (Fresh Session)**
```bash
"${OPUS_WORKER_SCRIPT:-${HOME}/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh}" \
  --cwd "/absolute/path/to/workspace" \
  --effort medium <<'EOF'
<bounded task packet>
EOF
```

**Opus 5.6 — Follow-up Turn (`--resume`)**
```bash
"${OPUS_WORKER_SCRIPT:-${HOME}/.gemini/config/skills/opus-worker/scripts/run_opus_worker.sh}" \
  --cwd "/absolute/path/to/workspace" \
  --effort medium \
  --resume "<session_id>" <<'EOF'
<resume follow-up packet>
EOF
```

**Codex Astra 6.3 — Turn 1 (`--persist` Fresh Session)**
```bash
"${CODEX_WORKER_SCRIPT:-${HOME}/.gemini/config/skills/codex-worker/scripts/run_codex_worker.sh}" \
  --cwd "/absolute/path/to/workspace" \
  --effort medium \
  --persist <<'EOF'
<bounded task packet>
EOF
```

**Codex Astra 6.3 — Follow-up Turn (`--resume`)**
```bash
"${CODEX_WORKER_SCRIPT:-${HOME}/.gemini/config/skills/codex-worker/scripts/run_codex_worker.sh}" \
  --cwd "/absolute/path/to/workspace" \
  --effort medium \
  --resume "<session_id>" <<'EOF'
<resume follow-up packet>
EOF
```

### Mandatory Execution Rules
- `run_command` parameters: `WaitMsBeforeAsync: 500`, `IsDaemon: false`, `NotificationTimeoutSeconds: 300`.
- **No polling**: After launching, end your turn with no more tool calls and wait for the completion notification (**0-token wait**).
- **Check-in on timeout only**: Only if `NotificationTimeoutSeconds` fires, call `manage_task(status)` once, summarize progress briefly, and keep waiting.
- **Never kill or duplicate**: Never kill a running worker or spawn a duplicate on the same files without explicit user approval.
- Record the `[opus-worker] session_id=<id>` or `[codex-worker] session_id=<id>` printed to stderr upon completion.

---

## Phase 3 — Two-Stage Review (AGY Planner)

Never accept a worker's completion claim on faith. When the executor exits with `STATUS: DONE` or `STATUS: DONE_WITH_CONCERNS`, verify directly in two stages:

1. **Stage 1 — Spec & Proof Verification (Goal-Backward)**
   - Check every Acceptance Criterion from Phase 1.
   - Verify concrete build/test command outputs from the worker log; if evidence is missing, partial, or suspicious, run the verification command yourself.
2. **Stage 2 — Diff & Quality Audit**
   - Run `git status --short` and inspect `git diff` across changed files.
   - Check for out-of-scope edits, accidental refactors, unhandled edge cases, hardcoded workarounds, or leftover debug code.

---

## Phase 4 — Status Routing, Session Strategy & Circuit Breaker

Route based on the executor's exit status and your Phase 3 review:

| Executor Status / Review Outcome | AGY Action | Session Strategy |
| --- | --- | --- |
| `STATUS: DONE` + Review **PASS** | Advance to next task or deliver final report | **Fresh Session** for next independent task |
| `STATUS: DONE_WITH_CONCERNS` | Inspect concerns carefully in Phase 3; patch if material, note if benign | `--resume <session_id>` if fix needed |
| Review **FAIL** (spec gap or diff defect) | Send exact defects, file/line pointers, and required proof | **`--resume <session_id>`** (keeps warm context & cache) |
| `STATUS: NEEDS_CONTEXT` | Supply missing facts or make an architectural ruling (ask user only on Stop Boundary) | **`--resume <session_id>`** |
| `STATUS: BLOCKED` / `REPLAN_REQUIRED` | Inspect state & error logs, repair the plan | `--resume` for minor pivot; **Fresh Session** (or switch Opus ↔ Codex) if context is polluted or approach changes fundamentally |

### Circuit Breaker (Prevent Infinite Loops)
- **Max review-fix rounds per task**: `2`
- **Max re-plan rounds per task**: `2`
- If either cap is reached, **stop immediately** and report to the user: what succeeded, exact failing evidence/root cause, what was tried, and concrete next options (e.g., switch executor backend, adjust spec, or intervene manually).

---

## Final Report
When all tasks pass Phase 3 review, summarize concisely for the user:
- Completed scope and key file changes (`git diff --stat`)
- Verified test/build outputs (actual observed results only)
- Executor backend(s), effort level(s), turn count, and `session_id`(s) used
- Any open concerns or follow-up items (reminder: working tree is uncommitted unless commit was requested)
