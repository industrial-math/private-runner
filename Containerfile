# GitHub Actions runner for the private repositories of industrial-mathematics-group (label: private-runner).
# Persistent: one container that takes job after job and keeps its tool cache, so setup-python and pip are fast
# after the first run. Ubuntu, because actions/setup-python only has Python builds for Ubuntu.
# No sudo, no Docker, no compilers: git, Python and aisignoff (pure Python, no dependencies).
FROM docker.io/library/ubuntu:24.04

# Empty: the latest runner release at build time (from the redirect of github.com/actions/runner/releases/latest,
# which, unlike api.github.com, has no rate limit for anonymous requests). The runner updates itself afterwards.
ARG RUNNER_VERSION=""
# The organisation's aisignoff version (ORG_VERSION in actions/setup-aisignoff of industrial-mathematics-group/.github);
# the Image workflow passes the current one. On a mismatch the workflows install their own copy.
ARG AISIGNOFF_VERSION=0.25.0

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl file git jq python3 python3-venv tar unzip zstd \
 && rm -rf /var/lib/apt/lists/*

RUN userdel -r ubuntu 2>/dev/null || true; useradd --create-home --uid 1001 --shell /bin/bash runner
WORKDIR /home/runner/actions-runner

# No SHELL instruction, and no pipe whose failure would go unnoticed: Podman builds OCI images by default, which ignore SHELL, so RUN uses
# /bin/sh without pipefail. --no-same-owner: rootless Podman can't give files the owners stored in the archive.
RUN set -eux; \
    V="${RUNNER_VERSION}"; \
    if [ -z "$V" ]; then \
      L="$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/actions/runner/releases/latest)"; \
      V="${L##*/v}"; \
    fi; \
    case "$V" in [0-9]*.[0-9]*) ;; *) echo "No runner version (got '$V'); set --build-arg RUNNER_VERSION=..." >&2; exit 1 ;; esac; \
    case "$(dpkg --print-architecture)" in amd64) A=x64 ;; arm64) A=arm64 ;; *) echo "unsupported architecture" >&2; exit 1 ;; esac; \
    curl -fsSL -o /tmp/runner.tar.gz "https://github.com/actions/runner/releases/download/v${V}/actions-runner-linux-${A}-${V}.tar.gz"; \
    tar --no-same-owner -xzf /tmp/runner.tar.gz; \
    rm /tmp/runner.tar.gz; \
    ./bin/installdependencies.sh; \
    rm -rf /var/lib/apt/lists/*; \
    mkdir -p /home/runner/state /home/runner/_work; \
    chown -R runner:runner /home/runner

# aisignoff outside the runner's home and owned by root, so that a job can't replace it for later jobs.
RUN python3 -m venv /opt/aisignoff \
 && /opt/aisignoff/bin/pip install --no-cache-dir "aisignoff==${AISIGNOFF_VERSION}" \
 && ln -s /opt/aisignoff/bin/aisignoff /usr/local/bin/aisignoff \
 && aisignoff --version

COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh
USER runner
# state: the registration (survives restarts and rebuilds); _work: checkouts and the tool cache
VOLUME ["/home/runner/state", "/home/runner/_work"]
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
