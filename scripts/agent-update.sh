#!/usr/bin/env bash
# Update user-space AI CLIs (codex, claude, opencode, agy) and global npm packages
# inside the running workspace container without root privileges or container rebuilds.
set -euo pipefail

export PATH="$HOME/.local/bin:$HOME/.local/bin/scripts:$HOME/.npm-global/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

usage() {
  cat <<'EOF'
Usage: agent-update [--check] [target ...]

Update AI CLIs and user-space npm global packages inside the running sandbox.

Targets:
  all        Update codex, claude, opencode, and agy (default)
  codex      Update @openai/codex via npm
  claude     Update @anthropic-ai/claude-code via npm (or native claude update)
  opencode   Update @opencode/cli via npm
  agy        Update Antigravity CLI via agy update
  npm        Run npm update --global for user-installed npm globals

Options:
  -c, --check  Show installed vs latest available versions without updating
  -h, --help   Show this help message
EOF
}

CHECK_ONLY=0
TARGETS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -c|--check) CHECK_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    all|codex|claude|opencode|agy|npm) TARGETS+=("$1") ;;
    *)
      echo "ERROR: Unknown target or option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if [[ $CHECK_ONLY -eq 0 && $EUID -eq 0 ]]; then
  echo "ERROR: Run agent-update as the unprivileged 'agent' user, not root." >&2
  exit 1
fi

if [[ ${#TARGETS[@]} -eq 0 ]]; then
  TARGETS=(codex claude opencode agy)
else
  EXPANDED=()
  for t in "${TARGETS[@]}"; do
    if [[ "$t" == all ]]; then
      EXPANDED+=(codex claude opencode agy)
    else
      EXPANDED+=("$t")
    fi
  done
  TARGETS=("${EXPANDED[@]}")
fi

DEDUPED=()
for t in "${TARGETS[@]}"; do
  seen=0
  for existing in "${DEDUPED[@]}"; do
    if [[ "$existing" == "$t" ]]; then
      seen=1
      break
    fi
  done
  if [[ $seen -eq 0 ]]; then
    DEDUPED+=("$t")
  fi
done
TARGETS=("${DEDUPED[@]}")

get_version() {
  local bin=$1
  if command -v "$bin" >/dev/null 2>&1; then
    "$bin" --version 2>/dev/null | head -n 1 || printf 'unknown'
  else
    printf 'not installed'
  fi
}

ensure_writable_npm_prefix() {
  local prefix
  prefix=$(npm config get prefix 2>/dev/null || true)
  if [[ -z "$prefix" || ! -d "$prefix" ]]; then
    mkdir -p "$HOME/.npm-global/bin" "$HOME/.npm-global/lib"
    if [[ ! -f "$HOME/.npmrc" ]] || ! grep -q '^prefix=' "$HOME/.npmrc"; then
      printf 'prefix=%s\n' "$HOME/.npm-global" >> "$HOME/.npmrc"
    fi
    prefix=$(npm config get prefix 2>/dev/null || true)
  fi
  if [[ ! -w "$prefix" ]]; then
    echo "ERROR: npm global prefix '$prefix' is not writable by $(id -un)." >&2
    echo "Set 'prefix=$HOME/.npm-global' in $HOME/.npmrc." >&2
    return 1
  fi
}

is_native_claude() {
  local claude_path real_path
  claude_path=$(command -v claude 2>/dev/null || true)
  [[ -n "$claude_path" ]] || return 1
  real_path=$(readlink -f -- "$claude_path" 2>/dev/null || printf '%s' "$claude_path")
  [[ "$real_path" != *"/node_modules/"* && "$real_path" == "$HOME/"* ]]
}

check_target() {
  local target=$1 current latest
  case "$target" in
    codex)
      current=$(get_version codex)
      latest=$(npm view @openai/codex version 2>/dev/null || printf 'unavailable')
      printf '%-10s installed: %-30s latest: %s\n' codex "$current" "$latest"
      ;;
    claude)
      current=$(get_version claude)
      latest=$(npm view @anthropic-ai/claude-code version 2>/dev/null || printf 'unavailable')
      printf '%-10s installed: %-30s latest: %s\n' claude "$current" "$latest"
      ;;
    opencode)
      current=$(get_version opencode)
      latest=$(npm view @opencode/cli version 2>/dev/null || printf 'unavailable')
      printf '%-10s installed: %-30s latest: %s\n' opencode "$current" "$latest"
      ;;
    agy)
      current=$(get_version agy)
      printf '%-10s installed: %-30s latest: (run agy update)\n' agy "$current"
      ;;
    npm)
      echo 'Checking outdated global npm packages...'
      npm outdated --global || true
      ;;
  esac
}

update_target() {
  local target=$1 before after
  case "$target" in
    codex)
      ensure_writable_npm_prefix
      before=$(get_version codex)
      echo "==> Updating codex ($before)..."
      npm install --global --no-audit --no-fund @openai/codex@latest
      after=$(get_version codex)
      echo "    codex: $before -> $after"
      ;;
    claude)
      before=$(get_version claude)
      echo "==> Updating claude ($before)..."
      if is_native_claude; then
        claude update
      else
        ensure_writable_npm_prefix
        npm install --global --no-audit --no-fund --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code@latest
      fi
      after=$(get_version claude)
      echo "    claude: $before -> $after"
      ;;
    opencode)
      ensure_writable_npm_prefix
      before=$(get_version opencode)
      echo "==> Updating opencode ($before)..."
      npm install --global --no-audit --no-fund --allow-scripts=@opencode/cli @opencode/cli@latest
      after=$(get_version opencode)
      echo "    opencode: $before -> $after"
      ;;
    agy)
      before=$(get_version agy)
      echo "==> Updating agy ($before)..."
      if ! command -v agy >/dev/null 2>&1; then
        echo "ERROR: agy is not installed." >&2
        return 1
      fi
      agy update
      after=$(get_version agy)
      if [[ "$after" != 'not installed' && "$after" != 'unknown' ]]; then
        rm -f "$HOME"/.local/bin/agy.*.old
      fi
      echo "    agy: $before -> $after"
      ;;
    npm)
      ensure_writable_npm_prefix
      echo "==> Updating global npm packages..."
      npm update --global --no-audit --no-fund
      ;;
  esac
}

if [[ $CHECK_ONLY -eq 1 ]]; then
  for target in "${TARGETS[@]}"; do
    check_target "$target"
  done
  exit 0
fi

FAILED=()
for target in "${TARGETS[@]}"; do
  if ! update_target "$target"; then
    FAILED+=("$target")
  fi
done

if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "ERROR: Failed to update: ${FAILED[*]}" >&2
  exit 1
fi
