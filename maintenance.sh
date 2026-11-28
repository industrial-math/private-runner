#!/usr/bin/env bash
# Weekly maintenance (private-runner-maintenance.timer, or by hand):
#   1. rebuild the image without cache, so Ubuntu's security updates and a new runner release get in
#   2. restart each runner as soon as it has no job (waiting at most MAX_WAIT seconds per runner): the
#      entrypoint clears its work folder and keeps the tool cache and the registration. One runner at a time,
#      so the others keep taking jobs.
# Usage: maintenance.sh            (quadlets: every running private-runner-N, unit private-runner@N.service)
#        maintenance.sh compose    (Docker Compose: the runner of this folder's project)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="${1:-quadlet}"
MAX_WAIT="${MAX_WAIT:-7200}"
if [ "$MODE" = compose ]; then ENGINE="${ENGINE:-docker}"; else ENGINE=podman; fi

busy() {
  "$ENGINE" exec "$1" bash -c 'grep -qs Runner.Worker /proc/[0-9]*/cmdline' 2>/dev/null
}

wait_idle() {
  local waited=0
  while busy "$1"; do
    if [ "$waited" -ge "$MAX_WAIT" ]; then
      echo "$1 still has a job after ${MAX_WAIT}s; restarting it anyway."
      return
    fi
    sleep 60
    waited=$((waited + 60))
  done
}

# AISIGNOFF_VERSION overrides the Containerfile's default
"$ENGINE" build --pull=newer --no-cache ${AISIGNOFF_VERSION:+--build-arg "AISIGNOFF_VERSION=$AISIGNOFF_VERSION"} \
  -t localhost/private-runner:latest -f "$HERE/Containerfile" "$HERE"

if [ "$MODE" = compose ]; then
  for c in $(cd "$HERE" && "$ENGINE" compose ps -q runner); do wait_idle "$c"; done
  (cd "$HERE" && "$ENGINE" compose up -d --force-recreate)
else
  for c in $("$ENGINE" ps --format '{{.Names}}' | grep -E '^private-runner-[A-Za-z0-9_.-]+$' || true); do
    wait_idle "$c"
    systemctl --user restart "private-runner@${c#private-runner-}.service"
    echo "Restarted $c."
  done
fi
"$ENGINE" image prune -f >/dev/null
echo "private-runner rebuilt."
