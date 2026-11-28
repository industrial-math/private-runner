# private-runner

The self-hosted GitHub Actions runner for the **private** repositories of industrial-mathematics-group. Private
repositories have a limited number of Actions minutes; jobs on this runner don't count.

The organisation's reusable workflows (PR-signoff, File-signoff, Signoff-Badges, Zensical docs, REUSE, Citation,
Links) take it with one line in the caller:

```yaml
jobs:
  file-signoff:
    uses: industrial-mathematics-group/.github/.github/workflows/file-signoff.yml@main
    with:
      runs-on: private-runner
```

See *Self-hosted runner* in the `.github` repository's SETUP.md for the input.

| File | What it is |
|---|---|
| `Containerfile` | Ubuntu 24.04 with the Actions runner, git, Python and aisignoff preinstalled. No sudo, no Docker, no compilers |
| `entrypoint.sh` | Registers the runner on the first start, keeps the registration, clears the work folder on every start |
| `quadlet/` | Podman quadlets (uCore, Fedora CoreOS, any systemd host with Podman 5.2 or later) |
| `systemd/` | The weekly maintenance timer for the quadlets |
| `compose.yaml` | The same for Docker Compose or podman-compose |
| `maintenance.sh` | Waits until no job runs, rebuilds the image without cache, restarts the runner |
| `runner.env.example` | The settings: organisation URL, first-start token, runner group, name and label |

## Only for private repositories

A runner runs whatever steps a job sends it, and the label in `runs-on` is no access control. In a public
repository, anyone can open a pull request from a fork whose workflow says `runs-on: private-runner` and runs
their own commands here; *PR-signoff* even starts for fork pull requests without the approval for outside
contributors (`pull_request_target`). In a private repository only people with access can do that, and they are
all trusted. So:

- **Runner group:** *Organisation settings → Actions → Runner groups → New runner group* `private-runner`,
  *Repository access: Selected repositories* (the private ones that use it), and leave *Allow public
  repositories* **off**. (Runner groups other than *Default* need GitHub Team, free for academic organisations.
  Without it, register the runner on one private repository instead: `RUNNER_URL` of that repository.)
- **Label `private-runner` only:** the runner registers with `--no-default-labels`, so a job asking for
  `self-hosted` never lands on it by accident.

## Persistent, not one container per job

With trusted users, one container that takes job after job is fine, and faster:

- the tool cache stays: `actions/setup-python` downloads Python once, and `pip install` of a version that is
  already installed takes a second;
- no new container and runner registration for every job;
- the registration is kept in a volume, so a restart or a new image needs no new token.

What a persistent runner gives up, and how this setup handles it:

| Risk | Here |
|---|---|
| A job leaves files behind for the next one | `actions/checkout` cleans the work tree before each job (`git clean -ffdx`, `git reset --hard`). On every start, the entrypoint deletes the work folder except the caches (`_tool`, `_actions`) |
| Something a job installed stays (pip into the cached Python, `~/.cache`) | Accepted for trusted users. The weekly maintenance restarts the container from a fresh image: the home folder and everything outside the volumes are new |
| The work folder grows | Cleared on every start, so at least weekly |
| Old packages | The weekly maintenance rebuilds the image without cache (Ubuntu's security updates, the latest runner). The runner also updates itself between rebuilds |
| One job at a time | One runner takes one job. For more at once, run a second copy with another name and volumes |

The cleaning uses no runner hooks: a restart is the cleanup, and `maintenance.sh` waits until the runner is idle
before it restarts it.

## Podman quadlets (uCore)

As an unprivileged user (here `runner`; on uCore, `core` works too), with the repository cloned to
`~/private-runner`:

```bash
# once, as root: let the user's services run without a login session
sudo loginctl enable-linger runner

# as the user
git clone https://github.com/industrial-mathematics-group/private-runner ~/private-runner
mkdir -p ~/.config/containers/systemd ~/.config/systemd/user ~/.config/private-runner
ln -s ~/private-runner/quadlet/* ~/.config/containers/systemd/
ln -s ~/private-runner/systemd/* ~/.config/systemd/user/
cp ~/private-runner/runner.env.example ~/.config/private-runner/runner.env
chmod 600 ~/.config/private-runner/runner.env
# fill in RUNNER_TOKEN (Organisation settings → Actions → Runners → New self-hosted runner, the --token
# value; valid for one hour), and RUNNER_GROUP if the group has another name

systemctl --user daemon-reload
systemctl --user start private-runner.service          # builds the image first (a few minutes), then registers
journalctl --user -u private-runner -f                  # "Listening for Jobs"
systemctl --user enable --now private-runner-maintenance.timer
```

Then delete the `RUNNER_TOKEN=` value from `runner.env`: the registration is in the volume
`private-runner-state`. The container unit is enabled by its `[Install]` section (starts at boot), and
`private-runner.build` builds `localhost/private-runner:latest` from `~/private-runner` when it doesn't exist yet.

Change CPU and memory limits in `PodmanArgs=` of `quadlet/private-runner.container` (default 4 CPUs, 8 GB,
1024 processes). After editing a quadlet: `systemctl --user daemon-reload && systemctl --user restart private-runner`.

**Maintenance** (`private-runner-maintenance.timer`, Sundays around 04:00): `maintenance.sh` waits until no job
runs (at most 2 hours), rebuilds the image with `--pull=newer --no-cache` and restarts the runner. By hand:
`systemctl --user start private-runner-maintenance`. After pulling changes to this repository, run it too.

Notes for uCore / Fedora CoreOS:

- SELinux stays enforcing: named volumes are labelled by Podman, no `:Z` needed.
- `.build` units need Podman 5.2 or later (uCore has it). With an older Podman, build by hand
  (`podman build -t localhost/private-runner:latest -f Containerfile .`) and set
  `Image=localhost/private-runner:latest` in `private-runner.container`.
- The image is Ubuntu even though the host is Fedora: `actions/setup-python` only has Python builds for Ubuntu.

## Docker Compose

```bash
cp runner.env.example runner.env && chmod 600 runner.env     # fill in RUNNER_TOKEN
docker compose up -d --build
docker compose logs -f                                       # "Listening for Jobs"
```

Then delete the token from `runner.env`. Weekly maintenance from cron, for example
`0 4 * * 0 cd ~/private-runner && ./maintenance.sh compose` (`ENGINE=podman` for podman-compose).

## Settings (`runner.env`)

| Variable | |
|---|---|
| `RUNNER_URL` | `https://github.com/industrial-mathematics-group`, or one private repository |
| `RUNNER_TOKEN` | Registration token, first start only (valid for an hour) |
| `RUNNER_GROUP` | The runner group (organisation runners); empty: *Default* |
| `RUNNER_NAME` | Name in GitHub (default `private-runner`; a second runner needs another) |
| `RUNNER_LABELS` | Labels (default `private-runner`) |

The image's aisignoff is the organisation's version (`AISIGNOFF_VERSION` in the `Containerfile`; keep it at
`ORG_VERSION` of `actions/setup-aisignoff` in the `.github` repository). The workflows use it when the versions
match, and install their own otherwise. `AISIGNOFF_VERSION=… ./maintenance.sh` builds another one.

**Re-registering:** delete the volume `private-runner-state` (`podman volume rm private-runner-state` with the
runner stopped) and start again with a new token. GitHub removes a runner that stays offline for 14 days.

## Network

The runner needs outbound HTTPS to GitHub (github.com, api.github.com, `*.actions.githubusercontent.com`,
`*.blob.core.windows.net`) and PyPI, nothing inbound. If the host is in a network with things worth protecting,
keep the container away from them with the host firewall.
