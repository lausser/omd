# check_cep in OMD

`check_cep` (plugin plus container image `ghcr.io/lausser/check_cep`) is the
first consumer of rootless podman in OMD. The platform part (subuid ranges,
cgroup delegation, linger, ACL, killing containers, storage handling, decisions,
distribution matrix) is in **`PODMAN.md`**. This file only holds what is
specific to check_cep. Status 2026-12-07.

## What omd does for it

Since the podman work every new site user can run check_cep with all features
(limits, cgroup metrics, `--userns=keep-id` for `--headed`/`--vnc`/`--authoring`),
also from Naemon. Nothing has to be prepared by hand: see `PODMAN.md` section 1.
Earlier versions of this file said that omd.py would not create subuid entries;
that decision was reversed on 2026-12-06 ("omd.py may be changed").

## Requirements specific to check_cep

| Id | Requirement | State |
|----|-------------|-------|
| R3 | plugin runs on the system python3 (SLES 15: 3.6) | check_cep 0.29.1 no longer imports `dataclasses`; ran on 3.6.15 |
| R4 | python yaml (optional), boto3 (only S3 mode) | verify they are in OMD's python-modules |
| R5 | plugin and Thruk report viewer shipped in the OMD version (`lib/monitoring-plugins/check_cep`), what `setup-omd-site.sh` copies into `local/` goes into the package | open |
| R6 | default `--image ghcr.io/lausser/check_cep:<plugin version>`, not `localhost/check_cep:latest` | in `t/47` only |
| R7 | image present before the first check: 4.3 GB unpacked per site, a pull inside a 60 s timeout is not reliable. Pre-pull in the background, UNKNOWN "image not yet pulled" meanwhile; or a shared read-only store (`additionalimagestores`) | open, see `PODMAN.md` 6.4 |

Changes wanted in check_cep itself (a fallback where omd did not prepare the
host, e.g. an existing site or `--no-podman`):

| Id | Change |
|----|--------|
| C1 | detect missing subuid ranges and use mode A (`--storage-opt ignore_chown_errors=true`, `--user 0:0`, `HOME=/home/pwuser`; pull and run must use the same setting) |
| C2 | detect missing cgroup delegation and use mode B (no `--cpus/--memory/--cgroup-parent`), without an error line (as commit 49b1b74 does for the io controller) |
| C3 | refuse `--headed`, `--vnc`, `--authoring` with a clear message in mode A |
| C4 | use `XDG_RUNTIME_DIR=/run/user/UID` consistently when it exists (without it podman used `/tmp/containers-user-UID` even with linger; not tested) |

## Non-intrusiveness

- No demo host or service in new sites; ship it as an example.
- `setup-omd-site.sh` sets `escape_html_tags=0` in `etc/thruk/cgi.cfg` for the
  report links. That changes an OMD default and needs a decision.

## Not tested

Reboot, `--browser lightpanda`, S3 mode, the `ai` image, a check_cep browser run
being stopped in the middle by `omd stop` (only `sleep` containers were).

## Test

`t/47-check_cep.t` creates a site with cookie authentication, runs check_cep as
the site user and expects the Thruk login page to show `OMD <installed version>`
(Thruk writes `5.81.20261204-x` as `5.81~2026-12-04-x`); then again with a wrong
version and expects CRITICAL. The test does NOT prepare the host: omd create has
to. Variables: `CHECK_CEP_PLUGIN` (path of the plugin; skipped without one),
`CHECK_CEP_IMAGE` (default `ghcr.io/lausser/check_cep:<plugin version>`).

Networking in the test: with pasta (podman >= 5) a container cannot reach the
host's own address, so the test writes a `containers.conf` into the test site
(`pasta_options = ["--map-host-loopback", "10.255.255.1"]`) and uses that
address; with slirp4netns (older podman) the site apache listens on the external
address. This is test-only; omd ships no network configuration.

Passed 67/67 on Debian 13 (podman 5.4.2, check_cep 0.29.1, omd 5.81.20261205 with
the patched omd.py). Not run on other distributions.
