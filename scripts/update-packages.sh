#!/usr/bin/env bash
# Administrator-only: upgrade Debian packages inside the running disposable container
# without stopping or rebuilding it. Upgrades exist only until down/recreate.
set -euo pipefail
cd "$(dirname "$0")/.."
export COMPOSE_PROJECT_NAME=agent-sandbox
CID=$(docker compose ps -q workspace)
[[ -n "$CID" ]] || { echo 'Workspace container is not running.' >&2; exit 1; }
docker compose exec -T --user root -e DEBIAN_FRONTEND=noninteractive workspace apt-get update
docker compose exec -T --user root -e DEBIAN_FRONTEND=noninteractive workspace apt-get upgrade -y --no-install-recommends
echo 'Debian packages upgraded in the current disposable container only.'
