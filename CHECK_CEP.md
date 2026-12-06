# check_cep in OMD: requirements and how to enable them

Status 2026-12-06. Goal: `check_cep` (plugin and container image) works on an
OMD server without the user installing anything by hand. Decided: `omd.py` does
not create `/etc/subuid` / `/etc/subgid` entries for sites.

## What was measured

SLES 15 SP7, podman 4.9.5, site user created like OMD does (`useradd -r -M`),
home mode 750, clean Naemon-like environment (`env -i`, no login session),
image `ghcr.io/lausser/check_cep:latest`, DEMOPORTAL smoke check. The plugin
ran under python3.11 (see R3).

| Host preparation (as root, per site)       | Plugin changes     | Result |
|--------------------------------------------|--------------------|--------|
| none                                       | none               | image cannot be pulled (`insufficient UIDs or GIDs`) |
| subuid                                     | none               | `--memory`/`--cpus`/`--cgroup-parent` rejected |
| subuid + linger                            | none               | fails: `memory.swap.max` / `cpu.max` missing |
| subuid + linger + cgroup delegation        | none               | **OK**, all metrics except I/O |
| linger + delegation, no subuid             | mode A below       | **OK**, with metrics |
| **none**                                   | modes A + B below  | **OK**, `podman_metric_collection_failed=1` |

Mode A (no subuid ranges): `ignore_chown_errors=true` for the overlay store,
`podman run --user 0:0 --env HOME=/home/pwuser`. Container root is the site
user, so result files are owned by the site. The `sudo chown` in
`dest_local.py` fails with a warning that can be skipped in this mode.
Without `HOME` the run fails (it writes to `/root/results`).

Mode B (no delegated cgroup): omit `--cpus`, `--memory`, `--cgroup-parent`.

Modes A and B were simulated with a wrapper script around `podman`; they are
not implemented in `check_cep` yet.

## Requirements

### Package level (OMD does it, nothing for the user)

| Id | Requirement | How to enable |
|----|-------------|---------------|
| R1 | podman | `OS_PACKAGES` (done in this branch). SLES 15 needs the Containers Module on the server: document it. |
| R2 | rootless helpers: fuse-overlayfs, slirp4netns or passt, catatonit, uidmap | SUSE: pulled in as Requires (fuse-overlayfs, slirp4netns, catatonit). Debian 12 and Ubuntu 24.04 only *Recommend* them: add to `OS_PACKAGES`. |
| R3 | plugin runs on the system python3 | SLES 15 has 3.6. check_cep 0.29.1 no longer imports `dataclasses`; `t/47-check_cep.t` ran it with the 3.6.15 system python on SLES 15.7 (with host preparation, see below). |
| R4 | python yaml (optional), boto3 (only S3 mode) | verify they are in OMD's python-modules |
| R5 | plugin and Thruk report viewer shipped in the OMD version | what `setup-omd-site.sh` copies into `local/` goes into the package |
| R6 | a usable image without building | default `--image ghcr.io/lausser/check_cep:<plugin version>`, not `localhost/check_cep:latest` |
| R7 | image present before the first check | 4.3 GB unpacked per site; a pull inside a 60 s check timeout is not reliable. Pre-pull in the background (site init hook or cron job), report UNKNOWN "image not yet pulled" meanwhile. Needs access to ghcr.io or a configurable registry. |

### check_cep changes (make "no root preparation" the default)

| Id | Change |
|----|--------|
| C1 | detect missing subuid ranges and use mode A (pass `--storage-opt ignore_chown_errors=true` itself, or ship `etc/containers/storage.conf` in the site skel; pull and run must use the same setting) |
| C2 | detect missing cgroup delegation and use mode B, without an error line (as commit 49b1b74 does for the io controller) |
| C3 | refuse `--headed`, `--vnc`, `--authoring` with a clear message in mode A: keep-id needs subuid ranges |
| C4 | use `XDG_RUNTIME_DIR=/run/user/UID` consistently when it exists. Without it podman used `/tmp/containers-user-UID` even with linger; mixing both between shell and Naemon is a risk (not tested) |

### Optional, per site, needs root (full mode)

Gives resource limits, cgroup metrics, separation of the browser from the site
user, and headed/authoring mode.

    usermod --add-subuids A-B --add-subgids A-B <site>     # range must not overlap others
    loginctl enable-linger <site>
    # /etc/systemd/system/user@.service.d/delegate.conf
    [Service]
    Delegate=cpu memory pids          # add io (and cpuset) only for I/O metrics / pinning
    systemctl daemon-reload; systemctl restart user@<uid>.service

- On SLES 15 the delegation drop-in is **mandatory** for limits: with linger
  alone the user slice only has `pids`. The check_cep README calls the drop-in
  optional.
- A package could ship the drop-in in `/usr/lib/systemd/system/user@.service.d/`,
  but it changes every user on the host. Suggestion: do not.
- `XDG_RUNTIME_DIR` did not have to be set for limits to work.
- `/etc/subuid` ranges are not created for system users (checked on Rocky 8-10,
  Debian 12/13, Ubuntu 22.04-26.04, Leap 15.6/16.0).
- Suggestion: ship one script (for example `omd-check_cep-setup <site>`, run as
  root) doing all of the above, outside `omd.py`.
- keep-id modes additionally need a traversable podman store (README appendix A4).

## Trade-offs of the default (no root) mode

- A browser or test that escapes the container acts as the site user.
- No CPU or memory limit: a runaway test is only stopped by the timeout.
- No cgroup metrics.

## Non-intrusiveness

- No demo host or service in new sites; ship it as an example.
- `setup-omd-site.sh` sets `escape_html_tags=0` in `etc/thruk/cgi.cfg` for the
  report links. That changes an OMD default and needs a decision.

## Open points (not tested)

- Other distributions at run time. EL8 and CentOS 7 use cgroup v1; CentOS 7
  podman is old. Ubuntu 24.04+ AppArmor user namespace restrictions. SELinux.
- `omd backup`/`cp`/`mv`: the image store sits in
  `~/.local/share/containers` (4.3 GB). Exclude it, or move the store.
- `omd stop`/`rm`: a `catatonit` pause process of the site user stays after a
  check. `omd` kills site processes, but this was not tried.
- Reboot, `--browser lightpanda`, S3 mode, the `ai` image.

## Test

`t/47-check_cep.t` creates a site with cookie authentication, runs check_cep as the
site user and expects the Thruk login page to show `OMD <installed version>`;
then it runs again with a wrong version and expects CRITICAL. Variables:
`CHECK_CEP_PLUGIN` (path of the plugin; the test is skipped without one),
`CHECK_CEP_IMAGE` (default `ghcr.io/lausser/check_cep:<plugin version>`),
`CHECK_CEP_PREPARE=1` (as root: subuid range, linger and cgroup delegation for the
site user, removed again at the end; for throw-away machines only). Passed on
SLES 15.7 with 0.29.1 and `CHECK_CEP_PREPARE=1`; without it, 0.29.1 needs a host
that is already prepared (the plugin changes C1/C2 are not released yet).

## Appendix: how the subuid/subgid behaviour was checked

OMD creates site users with `groupadd -r` and `useradd -r` (omd.py, `useradd()`),
and `useradd -r` does not allocate subordinate ids. This script runs the same
calls in a container of each distribution (argument: `-M` for the RPM based ones,
as in `USERADD_OPTIONS`) and compares with a regular user:

```sh
for spec in "docker.io/library/rockylinux:9|-M" "docker.io/library/debian:12|" ...; do
  podman run --rm -v $PWD/subuid-test.sh:/t.sh:ro,Z "${spec%|*}" sh /t.sh "${spec#*|}"
done
```

`subuid-test.sh`:

```sh
[ -e /etc/subuid ] || : > /etc/subuid
[ -e /etc/subgid ] || : > /etc/subgid
groupadd -r omd 2>/dev/null
mkdir -p /omd/sites
M="$1"
groupadd -r site1; useradd $M -r -d /omd/sites/site1 -c 'OMD site site1' -g site1 -G omd site1 -s /bin/bash >/dev/null 2>&1
echo "omd-style: id=$(id -u site1) subuid=[$(grep ^site1: /etc/subuid)] subgid=[$(grep ^site1: /etc/subgid)]"
useradd -m plain >/dev/null 2>&1; echo "regular:   subuid=[$(grep ^plain: /etc/subuid)]"
echo "login.defs: $(cat /etc/login.defs /usr/etc/login.defs 2>/dev/null | grep -E '^SUB_UID|^SYS_UID_MAX' | tr -s ' \t' ' ' | tr '\n' ' ')"
useradd --help 2>&1 | grep -iE 'subids|add-subids' | sed 's/^ */help: /'
# rename and delete behaviour
usermod --add-subuids 500000-565535 --add-subgids 500000-565535 site1 && echo "after usermod: [$(grep ^site1: /etc/subuid)]"
userdel site1 >/dev/null 2>&1; echo "after userdel: [$(grep ^site1: /etc/subuid)]"
```

Result: in all ten images (Rocky 8-10, Debian 12/13, Ubuntu 22.04/24.04/26.04,
Leap 15.6/16.0) the site user has no entry in `/etc/subuid` or `/etc/subgid`, the
regular user has; `usermod --add-subuids/--add-subgids` works everywhere and
`userdel` removes the entries again. `useradd -F` (`--add-subids-for-system`) is not
listed in the help of Rocky 8, Rocky 9 and Ubuntu 22.04.

Runtime behaviour of a site user without ranges (SLES 15.7, podman 4.9.5):
`podman info` works and maps a single uid; pulling `alpine`, `nginx` or the
check_cep image fails with `potentially insufficient UIDs or GIDs available in user
namespace`; with `ignore_chown_errors=true` the pull works, and the container
starts with `--user 0:0` but not with the image's `USER pwuser` (`cannot setgid to
unmapped gid 1001`) and not with `--userns=keep-id` (`no mapping found for uid 0`).

