#!/usr/bin/env bash
# Weekly maintenance (private-runner-maintenance.timer, or by hand):
#   1. wait until the runner has no job (at most MAX_WAIT seconds, then go ahead anyway)
#   2. rebuild the image without cache, so Ubuntu's security updates and a new runner release get in
#   3. restart the runner: the entrypoint clears the work folder, keeps the tool cache and the registration
# Usage: maintenance.sh            (quadlets: restarts private-runner.service)
#        maintenance.sh compose    (Docker Compose: "docker compose up -d" in this folder)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="${1:-quadlet}"
MAX_WAIT="${MAX_WAIT:-7200}"
if [ "$MODE" = compose ]; then ENGINE="${ENGINE:-docker}"; else ENGINE=podman; fi

busy() {
  "$ENGINE" exec private-runner bash -c 'grep -qs Runner.Worker /proc/[0-9]*/cmdline' 2>/dev/null
}

waited=0
while busy; do
  if [ "$waited" -ge "$MAX_WAIT" ]; then
    echo "A job is still running after ${MAX_WAIT}s; restarting anyway."
    break
  fi
  sleep 60
  waited=$((waited + 60))
done

# AISIGNOFF_VERSION overrides the Containerfile's default
"$ENGINE" build --pull=newer --no-cache ${AISIGNOFF_VERSION:+--build-arg "AISIGNOFF_VERSION=$AISIGNOFF_VERSION"} \
  -t localhost/private-runner:latest -f "$HERE/Containerfile" "$HERE"

if [ "$MODE" = compose ]; then
  (cd "$HERE" && "$ENGINE" compose up -d --force-recreate)
else
  systemctl --user restart private-runner.service
fi
"$ENGINE" image prune -f >/dev/null
echo "private-runner rebuilt and restarted."
