# External Executor Brief Templates

Use these templates when dispatching external CLI executors from `/external-orchestrator`.
Keep packets **decision-complete, not source-complete**: reference file paths and symbols rather than pasting full files.

---

## Template 1 — Initial Bounded Task Packet (Turn 1 / Fresh Session)

```markdown
# Task Packet: <concise task title>

## Goal & Acceptance Criteria (Goal-Backward)
- <observable outcome 1>
- <observable outcome 2>

## Context & Codebase Pointers (Read worktree directly)
- Target files & symbols:
  - `path/to/fileA` (`symbolA`, `symbolB`)
  - `path/to/fileB` (`symbolC`)
- Settled architectural rulings (do not revisit unless contradicted by code):
  - <decision 1>
  - <decision 2>

## Scope & Constraints
- In scope: <exact files/behaviors to change>
- Out of scope: <files/behaviors you must NOT modify>
- Language note: <e.g., Keep code/comments in English; write user-facing strings in Korean if needed>
- Strict rules:
  - Do NOT spawn internal subagents or reviewers. Review is handled by the orchestrator.
  - Do NOT run `git commit`, `git push`, or destructive git commands unless explicitly instructed here.
  - Do NOT refactor unrelated code or split files outside the plan.

## Verification Commands
- Focused check (while iterating): `<focused test/lint command>`
- Final check (run once before finishing): `<full verification command>`

## Re-plan Triggers (STOP immediately — do NOT guess or work around)
Stop and report `STATUS: BLOCKED` or `STATUS: NEEDS_CONTEXT` if ANY of the following occurs:
1. Verification fails **twice consecutively** without a clear local fix.
2. An existing interface, schema, contract, or dependency behaves differently than stated in this packet.
3. An unsettled architectural decision or out-of-scope file modification is required.

## Required Final Report
Before exiting, self-review `git diff` and end your final response with ONE status line:
- `STATUS: DONE`
- `STATUS: DONE_WITH_CONCERNS` (list specific concerns)
- `STATUS: NEEDS_CONTEXT` (list exact questions or missing decisions)
- `STATUS: BLOCKED` (start explanation with `REPLAN_REQUIRED:` and state root cause + what was attempted)

Also include:
1. Modified/created file paths
2. Exact verification commands run and pass/fail outputs
3. Concise summary of changes
```

---

## Template 2 — Resume Follow-Up Packet (`--resume <session_id>`)

Use this for Phase 3 review fixes, `NEEDS_CONTEXT` answers, or minor plan repairs on the same task.

```markdown
# Follow-Up Packet (Turn <N>): <Review Fix | Context Answer | Plan Repair>

## Orchestrator Findings / Rulings
- <specific defect with file:line, OR answer to NEEDS_CONTEXT, OR updated plan ruling>

## Required Actions
1. <exact change 1>
2. <exact change 2>

## Scope Reminder
- Stay strictly within the original task scope unless explicitly expanded above.
- Do NOT spawn subagents/reviewers and do NOT commit/push.

## Verification
- Re-run: `<exact verification command>`

## Required Final Report
End with `STATUS: DONE | DONE_WITH_CONCERNS | NEEDS_CONTEXT | BLOCKED`, changed files, and exact verification output.
```

---

## Live Monitoring & Session ID Reference

- **Session ID**: Both `run_opus_worker.sh` and `run_codex_worker.sh` print `[opus-worker] session_id=<id>` or `[codex-worker] session_id=<id>` to stderr on exit.
- **Live watch (Opus)**:
  ```bash
  tail -f /tmp/opus-worker-*.jsonl | jq -r --unbuffered 'select(.type == "assistant" or .type == "tool_use" or .type == "result")'
  ```
- **Live watch (Codex)**:
  ```bash
  tail -f /tmp/codex-worker-*.jsonl | jq -r --unbuffered 'select(.type == "item.completed" or .type == "turn.completed" or .type == "error")'
  ```
