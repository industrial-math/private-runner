#!/usr/bin/env bash
# Registers the runner on its first start, then runs it: one persistent runner that takes job after job.
#   state volume (/home/runner/state): the registration, so that a restart or a new image needs no new token
#   work volume  (/home/runner/_work): checkouts and the tool cache. On every start everything but the caches
#                (_tool: setup-python's Pythons, _actions: downloaded actions) is removed, so a restart is the
#                cleanup (the maintenance timer restarts the runner once a week).
set -euo pipefail

RUNNER_DIR=/home/runner/actions-runner
STATE=/home/runner/state
WORK=/home/runner/_work
FILES=(.runner .credentials .credentials_rsaparams)
cd "$RUNNER_DIR"

if [ -d "$WORK" ]; then
  find "$WORK" -mindepth 1 -maxdepth 1 ! -name _tool ! -name _actions -exec rm -rf {} +
fi

if [ -f "$STATE/.runner" ]; then
  for f in "${FILES[@]}"; do cp "$STATE/$f" "$RUNNER_DIR/$f"; done
  echo "Using the registration in $STATE"
else
  : "${RUNNER_URL:?RUNNER_URL: the organisation (https://github.com/industrial-mathematics-group) or a repository}"
  : "${RUNNER_TOKEN:?RUNNER_TOKEN: a registration token, needed for the first start only (see README.md)}"
  args=(--unattended --replace --url "$RUNNER_URL" --token "$RUNNER_TOKEN"
        --name "${RUNNER_NAME:-private-runner}" --labels "${RUNNER_LABELS:-private-runner}" --no-default-labels
        --work "$WORK")
  if [ -n "${RUNNER_GROUP:-}" ]; then args+=(--runnergroup "$RUNNER_GROUP"); fi
  ./config.sh "${args[@]}"
  for f in "${FILES[@]}"; do cp "$RUNNER_DIR/$f" "$STATE/$f"; done
  chmod 600 "$STATE"/.credentials*
  echo "Registered; the registration is kept in $STATE. Remove RUNNER_TOKEN from the environment file."
fi

# the jobs don't need these
unset RUNNER_TOKEN RUNNER_URL RUNNER_GROUP RUNNER_LABELS RUNNER_NAME
# run.sh restarts the runner after a self-update
exec ./run.sh
