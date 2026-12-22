#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export COMPOSE_PROJECT_NAME=agent-sandbox
fail() { echo "[FAIL] $*" >&2; exit 1; }
pass() { echo "[OK]   $*"; }
CID=$(docker compose ps -q workspace)
[[ -n "$CID" ]] || fail 'Container not found.'
[[ "$(docker inspect -f '{{.State.Running}}' "$CID")" == true ]] || fail 'Container not running.'
pass 'Container running'
[[ "$(docker inspect -f '{{.HostConfig.Privileged}}' "$CID")" == false ]] || fail 'Privileged container is forbidden.'
[[ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$CID")" != host ]] || fail 'Host network is forbidden.'
[[ "$(docker inspect -f '{{len .Mounts}}' "$CID")" == 8 ]] || fail 'Expected only 8 allowlisted persistent mounts.'
MOUNTS=$(docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' "$CID" | grep -v '^$' | sort)
EXPECTED=$(printf '%s\n' /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub /home/agent/.claude/.credentials.json /home/agent/.codex-auth /home/agent/.config/git /home/agent/.ssh/authorized_keys /home/agent/.ssh/known_hosts /opt/agent-secrets/gh_token | sort)
[[ "$MOUNTS" == "$EXPECTED" ]] || fail 'Unexpected mounts detected.'
pass 'Exactly eight allowlisted persistent mounts; the full CODEX_HOME is not mounted'
docker inspect -f '{{range .HostConfig.CapAdd}}{{println .}}{{end}}' "$CID" | grep -q 'AUDIT_WRITE' || fail 'AUDIT_WRITE required for SSHD'
pass 'SSHD audit capability present'
[[ $(stat -c '%u:%a' persistent/codex) == 10001:700 ]] || fail 'Codex credential directory ownership/permissions invalid'
if [[ $EUID -eq 0 ]]; then
  CODEX_AUTH_STATE=$(stat -c '%F:%u:%a:%h' persistent/codex/auth.json 2>/dev/null || true)
  CODEX_LOCK_STATE=$(stat -c '%F:%u:%a' persistent/codex/auth.lock 2>/dev/null || true)
  CODEX_OPERATION_STATE=$(stat -c '%F:%u:%a' persistent/codex/auth-operation 2>/dev/null || true)
  CODEX_ENTRIES=$(find persistent/codex -mindepth 1 -maxdepth 1 -printf '%f\n')
else
  sudo -v || fail 'sudo is required to inspect the protected Codex credential directory.'
  CODEX_AUTH_STATE=$(sudo stat -c '%F:%u:%a:%h' persistent/codex/auth.json 2>/dev/null || true)
  CODEX_LOCK_STATE=$(sudo stat -c '%F:%u:%a' persistent/codex/auth.lock 2>/dev/null || true)
  CODEX_OPERATION_STATE=$(sudo stat -c '%F:%u:%a' persistent/codex/auth-operation 2>/dev/null || true)
  CODEX_ENTRIES=$(sudo find persistent/codex -mindepth 1 -maxdepth 1 -printf '%f\n')
fi
[[ "$CODEX_AUTH_STATE" == 'regular file:10001:600:1' ]] || fail 'Codex auth file must be regular, UID 10001, mode 0600, without hard links'
[[ "$CODEX_LOCK_STATE" == 'regular file:10001:600' || "$CODEX_LOCK_STATE" == 'regular empty file:10001:600' ]] || fail 'Codex auth lock must be regular, UID 10001, mode 0600'
[[ -z "$CODEX_OPERATION_STATE" || "$CODEX_OPERATION_STATE" == 'regular file:10001:600' || "$CODEX_OPERATION_STATE" == 'regular empty file:10001:600' ]] || fail 'Codex auth operation marker has unsafe type, ownership, or permissions'
while IFS= read -r entry; do
  case "$entry" in
    auth.json|auth.lock|auth-operation|.auth-*) ;;
    *) fail "Unexpected file in the Codex credential directory: $entry" ;;
  esac
done <<< "$CODEX_ENTRIES"
pass 'Codex auth directory is UID 10001, mode 0700; auth.json and auth.lock are mode 0600'
[[ $(stat -c '%u:%a' persistent/claude/.credentials.json) == 10001:600 ]] || fail 'Claude credentials file ownership/permissions invalid'
pass 'Persisted Claude credentials is UID 10001, mode 0600'
[[ $(stat -c '%u:%a' persistent/gh/token) == 10001:400 ]] || fail 'GitHub token permissions invalid'
pass 'Persisted GitHub PAT is UID 10001, mode 0400 (read-only mount)'
[[ $(stat -c '%u:%a' persistent/ssh/authorized_keys) == 10001:600 ]] || fail 'SSH authorized_keys permissions invalid'
pass 'Persisted SSH authorized_keys is UID 10001, mode 0600'
[[ $(stat -c '%u:%a' persistent/ssh/known_hosts) == 10001:600 ]] || fail 'SSH known_hosts permissions invalid'
pass 'Persisted SSH known_hosts is UID 10001, mode 0600'
[[ $(stat -c '%u:%a' persistent/git/config) == 10001:600 ]] || fail 'Git config permissions invalid'
pass 'Persisted Git config is UID 10001, mode 0600'
docker compose exec -T --user agent workspace bash -c \
  'test "$CODEX_HOME" = /home/agent/.codex && if grep -qx '{}' /home/agent/.codex-auth/auth.json; then test ! -e /home/agent/.codex/auth.json; else test -L /home/agent/.codex/auth.json && test "$(readlink /home/agent/.codex/auth.json)" = /home/agent/.codex-auth/auth.json && test -w /home/agent/.codex/auth.json; fi && test -L /home/agent/.codex/auth.lock && test "$(readlink /home/agent/.codex/auth.lock)" = /home/agent/.codex-auth/auth.lock && test "$(stat -c "%u:%a" /home/agent/.codex-auth)" = 10001:700 && test "$(stat -c "%u:%a" /home/agent/.codex-auth/auth.json)" = 10001:600 && test ! -r /etc/ssh/ssh_host_ed25519_key && test -r /opt/agent-secrets/gh_token && test ! -w /opt/agent-secrets/gh_token && test -w /home/agent/.claude/.credentials.json && test -w /home/agent/.ssh/authorized_keys && test -w /home/agent/.ssh/known_hosts && test -w /home/agent/.config/git/config' \
  || fail 'Agent cannot access secrets with expected permissions.'
pass 'Agent cannot read SSH server private key or write GitHub PAT'
docker compose exec -T --user agent workspace bash -c \
  'test -n "$(git config --global user.name)" && test -n "$(git config --global user.email)"' \
  || fail 'Git identity not configured inside container.'
pass 'Git user identity configured and accessible to agent'

for bin in zsh nvim tmux starship fastfetch eza codex agy claude opencode agent-update gh docker; do
  docker compose exec -T --user agent workspace bash -c "PATH=/home/agent/.local/bin:/home/agent/.npm-global/bin:/usr/local/bin:/usr/bin:/bin command -v '$bin' >/dev/null" || fail "$bin is missing"
done
pass 'Zsh, Neovim, tmux, Starship, Fastfetch, Eza, Codex, AGY, Claude Code, OpenCode, agent-update, GitHub CLI and Docker installed'
docker compose exec -T --user agent workspace bash -c \
  'test "$(npm config get prefix)" = /home/agent/.npm-global && test -w /home/agent/.npm-global && test "$(readlink -f "$(PATH=/home/agent/.local/bin:/home/agent/.npm-global/bin:/usr/local/bin:/usr/bin:/bin command -v codex)")" = /usr/local/bin/codex' \
  || fail 'Writable user npm prefix or Codex wrapper precedence check failed.'
pass 'Writable user npm prefix (~/.npm-global) and Codex auth wrapper precedence verified'
docker compose exec -T --user agent workspace bash -c 'test -f ~/.tmux.conf && grep -q "mouse on" ~/.tmux.conf && grep -q "focus-events on" ~/.tmux.conf' || fail 'tmux.conf missing or invalid'
pass 'Tmux configuration present and valid'
docker compose exec -T --user agent workspace bash -c 'test -f ~/.config/nvim/init.lua' || fail 'nvim configuration missing'
pass 'Neovim configuration present'

DIND_CID=$(docker compose ps -q dind)
[[ -n "$DIND_CID" ]] || fail 'DinD container not found.'
[[ "$(docker inspect -f '{{.State.Running}}' "$DIND_CID")" == true ]] || fail 'DinD container not running.'
BINDS=$(docker inspect -f '{{range .Mounts}}{{if eq .Type "bind"}}{{println .Source}}{{end}}{{end}}' "$DIND_CID" | grep -v '^$' || true)
[[ -z "$BINDS" ]] || fail "DinD must not mount host paths: $BINDS"
docker compose exec -T --user agent workspace docker info >/dev/null 2>&1 || fail 'Agent cannot connect to isolated Docker daemon.'
docker compose exec -T --user agent workspace env -u DOCKER_HOST docker info >/dev/null 2>&1 || fail 'Agent cannot connect via /var/run/docker.sock proxy.'
pass 'Isolated Docker daemon reachable via DOCKER_HOST and /var/run/docker.sock'
docker compose exec -T --user agent workspace bash -lc 'test "$(id -u)" -eq 10001 && test -w "$HOME/workspace"' || fail 'Agent user cannot write own workspace.'
[[ $(docker compose exec -T --user agent workspace getent passwd agent | tr -d '\r' | cut -d: -f7) == /usr/bin/zsh ]] || fail 'Zsh is not default shell'
pass 'Agent UID 10001 and Zsh default shell'
docker compose exec -T workspace /usr/sbin/sshd -t -f /etc/ssh/sshd_config || fail 'Invalid sshd_config.'
HOST_FP=$(ssh-keygen -lf persistent/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
CONTAINER_FP=$(docker compose exec -T workspace ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
[[ "$HOST_FP" == "$CONTAINER_FP" ]] || fail 'Host key mismatch'
pass 'Persisted SSH identity matches the running container'
if [[ $EUID -eq 0 ]]; then ./scripts/firewall.sh check; else sudo ./scripts/firewall.sh check; fi
pass 'Firewall policies installed'
if docker compose exec -T --user agent workspace curl -fsSIL --max-time 8 https://example.com/ >/dev/null 2>&1; then
  pass 'Public HTTPS reachable'
else
  echo '[WARN] Could not reach example.com; check DNS and egress.'
fi
printf '\nValidation complete. This is NOT a proof of VM-grade isolation.\n'
