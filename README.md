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
| `.github/workflows/image.yml` | Builds the image on GitHub and pushes it to `ghcr.io/industrial-mathematics-group/private-runner`: every Saturday, on changes, and by hand |
| `entrypoint.sh` | Registers the runner on the first start, keeps the registration, clears the work folder on every start |
| `quadlet/` | Podman quadlets (uCore, Fedora CoreOS, any systemd host with Podman 5): a template for any number of runners |
| `systemd/` | The weekly maintenance timer for the quadlets |
| `compose.yaml` | The same for Docker Compose or podman-compose |
| `maintenance.sh` | Pulls the latest image, then restarts each runner as soon as it has no job |
| `runner.env.example` | The settings: organisation URL, first-start token, runner group and label |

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
| Something a job installed stays (pip into the cached Python, `~/.cache`) | Accepted for trusted users. The weekly maintenance restarts the container from the image: the home folder and everything outside the volumes are new |
| The work folder grows | Cleared on every start, so at least weekly |
| Old packages | GitHub rebuilds the image every Saturday without cache (Ubuntu's security updates, the latest runner, the organisation's aisignoff version), and the maintenance on Sunday pulls it. The runner also updates itself in between |
| One job at a time | One runner takes one job. For several at once, run several runners: [Several runners](#several-runners) |

The cleaning uses no runner hooks: a restart is the cleanup, and `maintenance.sh` waits until the runner is idle
before it restarts it.

## The image

`.github/workflows/image.yml` builds the `Containerfile` on GitHub's runners and pushes
`ghcr.io/industrial-mathematics-group/private-runner` with the tags `latest`, the date (`20261128`) and the
runner version (`runner-2.330.0`). It runs every Saturday, on every change to the `Containerfile`,
`entrypoint.sh` or the workflow on `main`, and by hand (*Actions → Image → Run workflow*). It takes the latest
Actions runner and the organisation's aisignoff version (`ORG_VERSION` of `actions/setup-aisignoff` in the
`.github` repository), so the workflows find aisignoff preinstalled; nothing to keep in step by hand.

**Once, after the first run:** the package is private at first. Make it public, so the runners can pull it
without logging in: *Organisation → Packages → private-runner → Package settings → Change visibility → Public*.
(If the organisation doesn't allow public packages: *Organisation settings → Packages → Package creation*.)

To build it locally instead (to try a change): `podman build -t localhost/private-runner:latest -f Containerfile .`
and `Image=localhost/private-runner:latest` in the template, or `IMAGE=localhost/private-runner:latest` for
`maintenance.sh`, which then pulls nothing new; `RUNNER_VERSION` and `AISIGNOFF_VERSION` are build arguments.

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

# the runners: one symlink per runner, here three
cd ~/.config/containers/systemd
for i in 1 2 3; do ln -s private-runner@.container "private-runner@$i.container"; done

systemctl --user daemon-reload
systemctl --user start private-runner@1 private-runner@2 private-runner@3   # pulls the image, then registers
journalctl --user -u private-runner@1 -f                                    # "Listening for Jobs"
systemctl --user enable --now private-runner-maintenance.timer
```

Then delete the `RUNNER_TOKEN=` value from `runner.env`: each runner keeps its registration in its volume
`private-runner-state-N`. The runners start at boot (the `[Install]` section of each instance), from the image
that is already there, so a start needs neither GitHub nor the network.

### Several runners

`quadlet/private-runner@.container` is a template: every symlink `private-runner@N.container` next to it is one
runner, `private-runner@N.service`, that takes one job at a time. Runner N is the container `private-runner-N`,
appears in GitHub as `private-runner-N`, and has its own volumes `private-runner-state-N` (registration) and
`private-runner-work-N` (checkouts and tool cache). All of them have the label `private-runner` and share the
image, so GitHub gives a job to whichever is free.

- **How many:** as a guide, one runner per CPU core and 2 GB of memory each, and leave some for the host. Each
  runner is limited to 2 CPUs and 2 GB (`PodmanArgs=` in `private-runner@.container`). Most signoff jobs are
  `git blame` on one core; a docs build or a big checkout wants more memory.
- **Add one:** put a fresh token into `runner.env`, then
  `ln -s private-runner@.container ~/.config/containers/systemd/private-runner@4.container`,
  `systemctl --user daemon-reload && systemctl --user start private-runner@4`, and delete the token again. One
  token registers any number of runners within its hour.
- **Remove one:** `systemctl --user stop private-runner@4`, delete its symlink, `systemctl --user daemon-reload`,
  `podman volume rm private-runner-state-4 private-runner-work-4`, and remove it under *Organisation settings →
  Actions → Runners* (or leave it: GitHub removes a runner that stays offline for 14 days).
- **The tool cache is per runner.** Sharing one would save some disk (a few hundred MB per runner), but two jobs
  installing the same Python or pip package into it at once can break each other.

### Moving from an earlier setup

From the locally built image (`private-runner.build`), with the runners `private-runner@N` already set up. The
registrations stay, no token needed:

```bash
cd ~/private-runner && git pull
rm -f ~/.config/containers/systemd/private-runner.build     # the image comes from ghcr.io now
systemctl --user daemon-reload
podman pull ghcr.io/industrial-mathematics-group/private-runner:latest
systemctl --user restart private-runner@1 private-runner@2 private-runner@3
podman rmi localhost/private-runner:latest
```

From the single runner (`private-runner.container`):

```bash
systemctl --user stop private-runner
cd ~/private-runner && git pull
cd ~/.config/containers/systemd
rm -f private-runner.container private-runner-state.volume private-runner-work.volume private-runner.build
ln -sf ~/private-runner/quadlet/* .
for i in 1 2 3; do ln -s private-runner@.container "private-runner@$i.container"; done
# runner.env: delete the RUNNER_NAME line (each runner is named private-runner-N now) and fill in a new
# RUNNER_TOKEN
systemctl --user daemon-reload
systemctl --user start private-runner@1 private-runner@2 private-runner@3
podman volume rm private-runner-state private-runner-work
```

Then delete the token from `runner.env` again, and remove the old runner `private-runner` under *Organisation
settings → Actions → Runners* (or let GitHub remove it after 14 days offline).

`ls ~/.config/containers/systemd` should show `private-runner@.container` and one `private-runner@N.container` per
runner, nothing else of this repository. If `systemctl` says a unit is "not found", Podman couldn't convert it;
this shows why: `/usr/lib/systemd/system-generators/podman-system-generator --user --dryrun 2>&1 | grep -iE "error|warn|converting"`.

### Maintenance

`private-runner-maintenance.timer` (Sundays around 04:00) runs `maintenance.sh`: it pulls the image GitHub built
on Saturday, then restarts the runners one after another, each as soon as it has no job (waiting at
most 2 hours per runner), so the others keep taking jobs. By hand: `systemctl --user start
private-runner-maintenance`, for example right after a manual run of the Image workflow. After editing the template:
`systemctl --user daemon-reload`, then restart the runners.

Notes for uCore / Fedora CoreOS:

- SELinux stays enforcing: named volumes are labelled by Podman, no `:Z` needed.
- The maintenance timer, not `podman auto-update`: auto-update would restart a runner in the middle of a job.
  Leave `podman-auto-update.timer` off for these units (they have no `AutoUpdate=` anyway).
- The image is Ubuntu even though the host is Fedora: `actions/setup-python` only has Python builds for Ubuntu.

## Docker Compose

```bash
cp runner.env.example runner.env && chmod 600 runner.env     # fill in RUNNER_TOKEN
docker compose up -d
docker compose logs -f                                       # "Listening for Jobs"
# a second runner: its own project, so its own container and volumes
RUNNER_NAME=private-runner-2 docker compose -p private-runner-2 up -d
```

Then delete the token from `runner.env`. Weekly maintenance from cron, for example
`0 4 * * 0 cd ~/private-runner && ./maintenance.sh compose` (`ENGINE=podman` for podman-compose; for a
second project, `COMPOSE_PROJECT_NAME=private-runner-2`).

## Settings (`runner.env`)

| Variable | |
|---|---|
| `RUNNER_URL` | `https://github.com/industrial-mathematics-group`, or one private repository |
| `RUNNER_TOKEN` | Registration token, first start only (valid for an hour) |
| `RUNNER_GROUP` | The runner group (organisation runners); empty: *Default* |
| `RUNNER_NAME` | Not in `runner.env`: the quadlets name runner N `private-runner-N`; with Compose, set it in the environment (default `private-runner-1`) |
| `RUNNER_LABELS` | Labels (default `private-runner`) |

The image's aisignoff is the organisation's version, taken from the `.github` repository at each build. When the
organisation raises it, the jobs install the new one themselves until the next Saturday build (or run the Image
workflow by hand, then the maintenance).

**Re-registering** runner N: stop it, delete its volume `private-runner-state-N`, and start it again with a new
token. GitHub removes a runner that stays offline for 14 days.

## Network

The runner needs outbound HTTPS to GitHub (github.com, api.github.com, `*.actions.githubusercontent.com`,
`*.blob.core.windows.net`, ghcr.io and `pkg-containers.githubusercontent.com` for the image) and PyPI, nothing inbound. If the host is in a network with things worth protecting,
keep the container away from them with the host firewall.
