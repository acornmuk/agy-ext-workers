# External Executor Brief Templates & Invocation Reference

Use these templates when dispatching external CLI executors from `/external-orchestrator`.
Pass file paths, symbol names, and settled decisions so the executor reads the worktree directly instead of receiving pasted source files.

---

## Template 1 — Initial Task Packet (Turn 1 / Fresh Session)

```markdown
# Task Packet: <concise task title>

## Goal & Acceptance Criteria
- <observable outcome 1>
- <observable outcome 2>

## Context & Pointers (Read worktree directly)
- Target files & symbols:
  - `path/to/fileA` (`symbolA`, `symbolB`)
  - `path/to/fileB` (`symbolC`)
- Settled decisions (follow unless contradicted by code):
  - <decision 1>
  - <decision 2>

### Environment Snapshot
<10–20 lines max>
- `git status --short`: <clean, or pre-existing out-of-scope changes to leave untouched>
- Layout: <key directories only>
- Toolchain & test runner: <binary/version from preflight, plus expected test command>

## Scope & Constraints
- In scope: <exact files/behaviors to change>
- Out of scope: <files/behaviors you must NOT modify>
- Language note: <if non-English UI strings, comments, or docs are required, state the target language here>
- Rules:
  - Do NOT spawn internal subagents or reviewers. Review is handled by the orchestrator.
  - Do NOT run `git commit`, `git push`, or destructive git commands unless explicitly instructed here.
  - Do NOT refactor unrelated code or split files outside the plan.

## Verification Commands
- Focused check (while iterating): `<focused test/lint command>`
- Final check (run once before finishing; must exit 0 and directly exercise the changed behavior — add a regression test or minimal reproducer if existing tests do not cover it): `<full verification command>`

## Re-plan Triggers (STOP immediately — do NOT guess or work around)
Stop and report `STATUS: BLOCKED` or `STATUS: NEEDS_CONTEXT` if ANY of the following occurs:
1. Verification fails **twice consecutively** without a clear local fix.
2. An existing interface, schema, contract, or dependency behaves differently than stated in this packet.
3. An unsettled architectural decision or out-of-scope file modification is required.

## Required Final Report
Before exiting, self-review `git status --short`, `git diff -- <in-scope paths>`, and any newly created files (confirm out-of-scope files were left untouched), and end your final response with ONE status line:
- `STATUS: DONE`
- `STATUS: DONE_WITH_CONCERNS` (list specific concerns)
- `STATUS: NEEDS_CONTEXT` (list exact questions or missing decisions)
- `STATUS: BLOCKED` (start explanation with `REPLAN_REQUIRED:` and state root cause, what was attempted, and rejected hypotheses with evidence)

Also include:
1. Modified/created file paths
2. Exact verification commands run and pass/fail outputs
3. Concise summary of changes
```

---

## Template 2 — Resume Follow-Up Packet (`--resume <session_id>`)

Use ONLY when eligible for `--resume` under `SKILL.md` Phase 4 (Rule 3). For any other follow-up or retry on the same task, use Template 3.

```markdown
# Follow-Up Packet (Turn <N>): <Review Fix | Context Answer | Clarification>

## Orchestrator Findings / Decisions
- <specific defect with file:line, OR answer to NEEDS_CONTEXT, OR clarified decision>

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

## Template 3 — Evidence-Only Handoff Packet (Fresh Session)

Use for every retry, recovery, approach pivot, or backend switch routed to a fresh session under `SKILL.md` Phase 4 (Rule 4). Launch without `--resume`. Include only the evidence below; never paste full prior transcripts.

```markdown
# Handoff Packet: <concise task title> (Attempt <N>)

## Goal & Acceptance Criteria
- <original outcomes, updated only if the plan changed>

## Context & Pointers (Read worktree directly)
- Target files & symbols: `path/to/fileA` (`symbolA`), `path/to/fileB` (`symbolB`)
- Settled decisions: <decisions still in force, including the new approach>

### Environment Snapshot
- `git status --short`: <current status, noting any pre-existing out-of-scope changes to leave untouched>
- Layout / Toolchain: <10–20 lines max>

## Current State
- Worktree: <attempted patch on target files is still applied | was reverted>
- Attempted patch: <summary per file; inspect `git diff -- <in-scope paths>` and any newly created files>

## Failing Verification Evidence
- Command: `<exact command>` (exit code <N>)
- Output (sliced: head 1/3 + tail 2/3; full log: `<path>`):
  <only the relevant lines>

## Rejected Hypotheses / Failure Reasons (do NOT retry)
- <hypothesis or approach> — rejected because <observed evidence>

## Required Actions
1. <next approach or exact fix>

## Scope & Constraints
- In scope: <exact files/behaviors to change>
- Out of scope: <files/behaviors you must NOT modify>
- Do NOT spawn subagents/reviewers and do NOT commit/push or run destructive git commands.

## Verification Commands
- Focused check: `<focused test/lint command>`
- Final check (must exit 0; the orchestrator re-runs it): `<full verification command>`

## Re-plan Triggers & Required Final Report
- STOP and report if verification fails **twice consecutively** without a clear local fix, a stated contract is wrong, or an out-of-scope change is required.
- Self-review `git status --short`, `git diff -- <in-scope paths>`, and any newly created files (confirm out-of-scope files were left untouched), then report changed files, exact verification output, any newly rejected hypotheses, and end with `STATUS: DONE | DONE_WITH_CONCERNS | NEEDS_CONTEXT | BLOCKED` (start a `BLOCKED` explanation with `REPLAN_REQUIRED:`).
```

---

## Template 4 — Read-Only Adversarial Review Packet

Use for Phase 3 Stage 3, always in a fresh session on the model that did **not** implement the change. The Opus reviewer has no Bash and cannot run `git diff` or tests, so supply the diff (inline or as a patch file path), newly created files, and Stage 1 results. Leave out the implementer's reasoning.

```markdown
# Adversarial Review Packet: <concise task title>

## Role
You are a read-only reviewer. Do NOT edit files, spawn subagents, or run state-changing commands.
Assume the change is wrong and actively try to disprove it.

## Goal & Acceptance Criteria (the contract)
- <observable outcome 1>
- <observable outcome 2>

## Change Under Review
- Diff: <inline diff, or path to the saved patch file>
- New files to read in full: `path/to/newFile`
- Related callers/contracts: `path/to/fileA` (`symbolA`)
- Out-of-scope dirty files to ignore: <paths, or none>
- Final check result: `<command>` -> exit code 0

## Attack Checklist
1. Spec/contract violations: any Acceptance Criterion or interface not met.
2. Edge cases: empty, boundary, malformed, concurrent, or failing inputs.
3. Regressions: existing callers, defaults, or platforms that now behave differently.
4. False assumptions: claims in the code, tests, or this packet that the code contradicts.
5. Risk focus: <e.g. auth bypass, race condition, numeric overflow>

## Required Final Report
- Findings, most severe first: `file:line` — MATERIAL | MINOR — concrete failure scenario — evidence.
- Report only defects you can support from the code. If none survive, say what you tried to break.
- End with ONE line: `VERDICT: PASS` (no material defects), `VERDICT: FAIL` (at least one), or `VERDICT: INCONCLUSIVE` (state what is missing).
```

---

## Invocation Snippets (Linux/macOS & Windows)

All snippets pass `--compact`: stdout carries only the final answer (head 1/3 + tail 2/3 when over `--max-chars`, default `12000`), while the full raw JSONL remains in `log=<path>` on stderr.

### Linux / macOS (Bash)
```bash
SKILLS_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"

# Opus — Turn 1 / Follow-up (add --resume "<session_id>")
"${OPUS_WORKER_SCRIPT:-${SKILLS_DIR}/opus-worker/scripts/run_opus_worker.sh}" \
  --cwd "/path/to/workspace" \
  --effort medium \
  --compact <<'EOF'
<packet>
EOF

# Codex — Turn 1 (--persist); Follow-up (replace --persist with --resume "<session_id>")
"${CODEX_WORKER_SCRIPT:-${SKILLS_DIR}/codex-worker/scripts/run_codex_worker.sh}" \
  --cwd "/path/to/workspace" \
  --effort medium \
  --persist \
  --compact <<'EOF'
<packet>
EOF
```

Read-only adversarial review (Template 4) — save the scoped patch first and list any newly created untracked files in the packet to be read in full:
```bash
SKILLS_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
git -C "/path/to/workspace" diff HEAD --output="${TMPDIR:-/tmp}/<task>-review.patch" -- <in-scope paths>

# Opus implemented -> Codex reviews
"${CODEX_WORKER_SCRIPT:-${SKILLS_DIR}/codex-worker/scripts/run_codex_worker.sh}" \
  --cwd "/path/to/workspace" \
  --read-only --effort medium --compact <<'EOF'
<review packet>
EOF

# Codex implemented -> Opus reviews
"${OPUS_WORKER_SCRIPT:-${SKILLS_DIR}/opus-worker/scripts/run_opus_worker.sh}" \
  --cwd "/path/to/workspace" \
  --read-only --effort medium --compact <<'EOF'
<review packet>
EOF
```

### Windows (PowerShell 5.1 or 7+)
Write the packet to a UTF-8 (no BOM) temp file and pass `--prompt-file`. Flags match bash (`--persist`, `--resume "<session_id>"`).
```powershell
$packet = @'
<packet>
'@
$promptFile = Join-Path $env:TEMP "task-packet-$([guid]::NewGuid()).md"
[System.IO.File]::WriteAllText($promptFile, $packet, (New-Object System.Text.UTF8Encoding($false)))

$skillsDir = if ($env:GEMINI_SKILLS_DIR) { $env:GEMINI_SKILLS_DIR } else { "$HOME\.gemini\config\skills" }
$opus = if ($env:OPUS_WORKER_SCRIPT) { $env:OPUS_WORKER_SCRIPT } else { Join-Path $skillsDir "opus-worker\scripts\run_opus_worker.ps1" }
powershell -NoProfile -ExecutionPolicy Bypass -File $opus --cwd "C:\path\to\workspace" --effort medium --compact --prompt-file $promptFile

$codex = if ($env:CODEX_WORKER_SCRIPT) { $env:CODEX_WORKER_SCRIPT } else { Join-Path $skillsDir "codex-worker\scripts\run_codex_worker.ps1" }
powershell -NoProfile -ExecutionPolicy Bypass -File $codex --cwd "C:\path\to\workspace" --effort medium --persist --compact --prompt-file $promptFile
```

Read-only adversarial review (Template 4):
```powershell
$patchFile = Join-Path $env:TEMP "<task>-review.patch"
git -C "C:\path\to\workspace" diff HEAD --output="$patchFile" -- <in-scope paths>

# Opus implemented -> Codex reviews
powershell -NoProfile -ExecutionPolicy Bypass -File $codex --cwd "C:\path\to\workspace" --read-only --effort medium --compact --prompt-file $promptFile

# Codex implemented -> Opus reviews
powershell -NoProfile -ExecutionPolicy Bypass -File $opus --cwd "C:\path\to\workspace" --read-only --effort medium --compact --prompt-file $promptFile
```

---

## Live Monitoring & Session ID Reference

- **Session ID & Telemetry**: Both workers (`run_opus_worker` and `run_codex_worker`, `.sh` or `.ps1`) print `[*-worker] session_id=<id>` and `[*-worker] stats: exit=<code> [turns=<N>] duration=<sec>s [in=<tok> cached=<tok> out=<tok>] [cost=$<usd>]` to stderr on exit. Pass `--timeout <sec>` when a hard process deadline (`exit 124` on timeout) is needed.
- **Raw log**: Both workers print `log=<path>` to stderr at launch. With `--compact`, stdout stays empty until exit, so on a timeout check-in read the last few lines of that file for progress.
- **Live watch (Opus)**:
  ```bash
  tail -n +1 -f "$(ls -t "${TMPDIR:-/tmp}"/opus-worker-*.jsonl | head -n 1)" | jq -R --unbuffered 'fromjson? | select(.type == "assistant" or .type == "result")'
  ```
  ```powershell
  Get-Content (Get-ChildItem "$env:TEMP\opus-worker-*.jsonl" | Sort-Object LastWriteTime | Select-Object -Last 1).FullName -Wait -Encoding UTF8
  ```
- **Live watch (Codex)**:
  ```bash
  tail -n +1 -f "$(ls -t "${TMPDIR:-/tmp}"/codex-worker-*.jsonl | head -n 1)" | jq -R --unbuffered 'fromjson? | select(.type == "item.completed" or .type == "turn.completed" or .type == "turn.failed" or .type == "error")'
  ```
  ```powershell
  Get-Content (Get-ChildItem "$env:TEMP\codex-worker-*.jsonl" | Sort-Object LastWriteTime | Select-Object -Last 1).FullName -Wait -Encoding UTF8
  ```
