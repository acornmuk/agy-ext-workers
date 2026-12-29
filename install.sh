#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="${GEMINI_SKILLS_DIR:-${HOME}/.gemini/config/skills}"
SKILLS=(opus-worker external-orchestrator external-swarm codex-worker)

mkdir -p "$TARGET_DIR"

for skill in "${SKILLS[@]}"; do
  src="${SCRIPT_DIR}/${skill}"
  dst="${TARGET_DIR}/${skill}"

  if [[ ! -d "$src" ]]; then
    echo "warning: source directory not found, skipping: ${src}" >&2
    continue
  fi

  if [[ -e "$dst" && ! -L "$dst" ]]; then
    echo "warning: existing non-symlink target found, skipping to avoid overwriting: ${dst}" >&2
    continue
  fi

  ln -sfn "$src" "$dst"
  echo "linked: ${dst} -> ${src}"
done
