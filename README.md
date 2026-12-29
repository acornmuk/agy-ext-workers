# Custom Antigravity Skills

개인 커스텀 Antigravity 스킬을 Git으로 통합 관리하는 저장소예요.

## 포함된 스킬

- `opus-worker`: 로컬 Claude Code Opus worker CLI(`claude-worker` / `claude -p`)에 작업을 위임하는 스킬
- `external-orchestrator`: AGY가 계획·검증을 맡고 외부 CLI 실행자(Claude Opus 5.6 기본 / Codex Astra 6.3 선택)에 구현을 위임하는 단일 스레드 오케스트레이션 스킬
- `external-swarm`: AGY 조율 및 보드/UI를 유지하면서 외부 Claude Code Opus worker에 코딩 작업을 위임하는 하이브리드 swarm 스킬
- `codex-worker`: 로컬 Codex CLI(`codex exec`)에 작업을 위임하는 스킬

## 설치 및 심볼릭 링크 연결

```bash
chmod +x ./install.sh
./install.sh
```

기본 대상 경로는 `~/.gemini/config/skills`이며, 필요하면 `GEMINI_SKILLS_DIR` 환경 변수로 바꿀 수 있어요.

```bash
GEMINI_SKILLS_DIR=/path/to/skills ./install.sh
```

이미 심볼릭 링크가 아닌 일반 파일/디렉터리가 존재하면 덮어쓰지 않고 경고만 출력한 뒤 건너뛰어요.

## 저장소 외부 연관 파일

아래 로컬 파일들은 이 저장소에는 포함되어 있지 않고 각 홈 디렉터리에 별도로 위치해 있어요.

- `~/.claude/worker-rules.md`
- `~/.codex/worker-rules.md`
- `~/.local/bin/claude-worker`
