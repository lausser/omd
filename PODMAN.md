# Rootless podman for OMD site users

Status 2026-12-07, branch `podman`. This file is the knowledge base for the
platform work: what omd does for every site user so that rootless podman works
unrestricted ("Full Mode"), why, what was verified where, and what is open.
`CHECK_CEP.md` is only the first consumer (the `check_cep` plugin).

Read `tasks/lessons.md` too: the traps found on the way are written down there.

## 1. What omd guarantees (implemented, commits on `podman`)

`packages/omd/lib/python/omd/omd.py`. Every site user created by `omd create`,
`omd mv`, `omd cp` or `omd restore` gets, as root, best effort (failure only
warns, it never aborts the command):

| Part | What | Why |
|------|------|-----|
| subuid/subgid range | 65536 ids, first gap free in BOTH `/etc/subuid` and `/etc/subgid`, bounds `SUB_UID_MIN/MAX` of `/etc/login.defs`, under `flock` on `/run/omd-subid.lock`, set with `usermod --add-subuids/--add-subgids` | `useradd -r` creates none; without them the image cannot be pulled (`insufficient UIDs or GIDs`). `useradd -F` is missing on Rocky 8/9 and Ubuntu 22.04, so one code path with `usermod` |
| cgroup delegation | `/etc/systemd/system/user@<uid>.service.d/omd-podman.conf` with `Delegate=cpu memory pids io cpuset` (per user, not global) | on SLES 15 the user slice only has `pids`; `--cpus/--memory/--cgroup-parent` need the controllers. A global drop-in would change every user of the host |
| linger | `loginctl enable-linger <site>` | the user manager must run without a login session (Naemon has none) |
| home ACL | `setfacl -m u:<first id of the range>:x <home>` (after `setfacl -b`) | `--userns=keep-id` fails with `OCI permission denied` on the overlay `merged` dir because the home is 750 |
| stop | `omd stop` (and restart): `podman rm -f -t 5 -a`, then `podman unshare kill -KILL <pids in range>`, then kill `catatonit` | a check_cep browser container is detached by conmon and survives naemon; its processes run under mapped ids |
| rm / mv | root kills every process whose uid lies in the site's range (SIGTERM, SIGKILL), without `--kill`; linger and the drop-in are removed; user manager stopped | the site user name does not match mapped ids |
| storage | `~/.local/share/containers` is skipped by `chown_tree`, excluded from backup and `cp`, deleted on `mv` | its owners are subuid-mapped; chown would destroy it; it can be pulled again (4.3 GB for check_cep) |

Option: `omd create --no-podman` skips all of it. Without podman installed or
without systemd (`/run/systemd/system`) the parts that cannot work are skipped
with a message; `omd create` does not fail (Docker test containers).

Detection helpers now see mapped ids: `user_logged_in`, `find_processes_of_user`,
`site_user_processes` (omd.py). `ps -ef` prints the number, not a name
(`166535`, `167535`).

## 2. Decisions and reasons

1. **Automatic in `omd create`, opt-out `--no-podman`** (not opt-in): the goal is
   "works for every site without admin work"; every part is best effort and
   idempotent.
2. **Per-user drop-in, not a global one.** Tested on Debian 13: works, delegates
   `cpuset cpu io memory pids`. Less intrusive.
3. **ACL, not a storage location outside the site, not `o+x` on the home.**
   Narrowest fix: traverse only, one id. A second storage tree would need
   knowledge in rm/mv/cp/backup; `o+x` opens every site to every local user.
   `setfacl -b` first: a moved home carries the entry of the old range, which is
   given to another site later.
4. **Network backend: podman default, nothing pinned** (decision of the
   maintainer 2026-12-07). slirp4netns on podman < 5 (SLES 15, EL8, CentOS 7,
   Ubuntu 22.04), pasta on 5.x (Debian 13). A big installation using a
   predecessor of check_cep once had to switch to slirp4netns because of random
   errors, but the danger is vague and the principle is to be as non-intrusive
   as possible. Do not ship a `containers.conf`; revisit only on a concrete
   failure. `default_rootless_network_cmd = "slirp4netns"` in the site's
   `~/.config/containers/containers.conf` was verified to work on podman 5.4.2.
5. **Container storage is a cache**: dropped on `mv`, excluded from `cp` and
   backup, never chowned.
6. **Existing sites** (created before this feature) get nothing yet. Open: see 6.

## 3. Verified (Debian 13 x86_64, podman 5.4.2, cgroup v2, systemd, 2026-12-06/07)

Installed package: `omd-5.81.20261205-labs-edition` from labs.consol.de testing,
`omd.py` patched over it.

- `t/47-check_cep.t`: 67/67 without `CHECK_CEP_PREPARE`: real image
  `ghcr.io/lausser/check_cep:0.29.1`, real Thruk login page, negative check.
- From a clean environment (`env -i`, no login session): pull, `--cpus 0.5
  --memory 128m` (`cpu.max 50000 100000`, `memory.max 134217728`), uid map
  `0->site uid, 1->range start`, `--userns=keep-id[:uid=N,gid=N]`.
- cgroup `io.stat` of a container scope: `8:0 rbytes=0 wbytes=52428800 ...`
  after a 50 MiB `dd oflag=direct`; `io.max` exists; check_cep reports
  `podman_io_bytes_write` with `podman_metric_collection_failed=0`.
- Three parallel `omd create`: no overlapping ranges.
- `cp`, `mv`, `backup`, `restore`, `rm`: no storage in copy/archive, new range,
  linger and drop-in follow the user, nothing left behind after `rm`.
- 6 restore/rm cycles in a row (uid reuse): podman with limits works every time,
  `/etc/subuid` back to only the regular user.
- `omd stop` kills two detached containers (container uid 1000 and 2000, host
  166535/167535), one ignoring SIGTERM, in about 6 s. `omd mv/rm` kill planted
  processes with mapped ids that podman does not know.
- keep-id on the real image after create, mv, restore and cp (alpine does NOT
  reproduce the 750 problem; use the check_cep image).
- Earlier measurements (SLES 15.7, podman 4.9.5) are in section 8.

## 4. Distribution matrix

Templates (Argo `omd-build-test`): `t-centos-7-x86-64`, `t-rocky-8/9/10-x86-64`,
`t-debian-12-x86-64`, `t-debian-13-x86-64`, `t-ubuntu-22.04/24.04/26.04-x86-64`,
`t-sles-15.7-x86-64`, `t-opensuse-15.6-x86-64`, `t-opensuse-16.0-x86-64`,
`t-alpine-3.22-x86-64` (not an omd platform here).

| Distribution | podman | Verified | Failed | Not tested |
|--------------|--------|----------|--------|------------|
| Debian 13 | 5.4.2 | everything in section 3 | - | cgroup v1, reboot, `omd update` from a non-podman version |
| SLES 15.7 | 4.9.5 | manual preparation (section 8): pull, limits, metrics without io | - | the omd implementation; `omd create` setup; stop/rm kill; keep-id ACL; SCC de-registration at power-off must be clean |
| Debian 12 | ? | - | - | all |
| Ubuntu 22.04 | ? | - | - | all (no `useradd -F`) |
| Ubuntu 24.04 / 26.04 | ? | - | - | all; AppArmor restricts unprivileged user namespaces |
| Rocky 8 | ? | - | - | all; cgroup v1 (io controller), no `useradd -F` |
| Rocky 9 | ? | - | - | all; no `useradd -F` |
| Rocky 10 | ? | - | - | all |
| CentOS 7 | old | - | - | all; cgroup v1, very old podman, may be unsupported |
| openSUSE 15.6 / 16.0 | ? | - | - | all |

Fill this table in. For every row also note: SELinux enforcing (RHEL family),
cgroup version (`stat -fc %T /sys/fs/cgroup`), `podman info` network backend,
package names that must be in `OS_PACKAGES` (podman, uidmap or shadow-utils,
slirp4netns or passt, fuse-overlayfs, catatonit, acl).

## 5. Package dependencies and packaging (open)

`distros/Makefile.*` already list `podman` (commit `124f31a6`). Not done:
`acl` (setfacl), `uidmap`/`newuidmap` (Debian family: shadow-utils on RPM),
`fuse-overlayfs`, `slirp4netns` or `passt`, `catatonit` where podman only
recommends them (Debian 12/13, Ubuntu 24.04+). SLES 15 needs the Containers
Module. `omd.spec.in` and `debian/` have no podman logic; scripts must not
break installs without systemd. Package removal: nothing cleans up
drop-ins/linger of sites (sites are not removed with the package either).

## 6. Open work

1. Distro matrix (section 4) and the fixes it will force.
2. `omd update` / existing sites: run the setup for sites without a range.
   Test the real path: install an official non-podman omd from labs.consol.de,
   create a site, install the podman-enabled package built by the Argo pipeline
   (`repo_url`=github.com/lausser/omd, branch `podman`), `omd update`.
3. Packaging (section 5).
4. Image handling: 4.3 GB unpacked per site. Evaluate `additionalimagestores`
   (shared read-only store) or a pre-pull; the first check must not run into
   its 60 s timeout (check_cep requirement R7).
5. Automated tests in `t/`: subuid allocation without overlap (3 sites in a
   row), mv/cp/rm cleanup (linger, drop-in, ACL, subuid entries), stop/rm kill
   of mapped processes, keep-id. The scripts in
   `specs/006-podman-in-omd/reference-scripts/` are the manual versions.
6. Skeleton: `~/etc/check_cep` with a sample test; plugin path
   `lib/monitoring-plugins/check_cep`; Naemon sample config (not active).
7. Backup/restore of a site while containers run; reboot behaviour (linger,
   `/run/user/<uid>`); SELinux; `omd diff`/`omd update` with the ACL.
8. Not done by omd and left to check_cep (see `CHECK_CEP.md`): modes without
   subuid or without delegation, `XDG_RUNTIME_DIR` consistency.

## 7. How a consumer can rely on it

- The site user runs podman unrestricted, also from Naemon.
- Do not assume `ps` shows the site user for container processes.
- Containers may outlive their parent; `omd stop` ends them after 5 s.
- Anything in `~/.local/share/containers` is a cache and is not backed up.
- Containers cannot reach the host's own address under pasta (they connect to
  themselves). Use the gateway/`--map-host-loopback` or a different address;
  slirp4netns reaches the external IP.
- The site apache serves https by default (`APACHE_MODE ssl`); `own` is plain http.

## 8. Measurements from the first session (SLES 15.7, podman 4.9.5, check_cep 0.29.1)

SLES 15 SP7, site user created like OMD does (`useradd -r -M`), home mode 750,
clean Naemon-like environment (`env -i`, no login session), image
`ghcr.io/lausser/check_cep:latest`, DEMOPORTAL smoke check, plugin under the
system python 3.6.15.

| Host preparation (as root, per site)       | Plugin changes     | Result |
|--------------------------------------------|--------------------|--------|
| none                                       | none               | image cannot be pulled (`insufficient UIDs or GIDs`) |
| subuid                                     | none               | `--memory`/`--cpus`/`--cgroup-parent` rejected |
| subuid + linger                            | none               | fails: `memory.swap.max` / `cpu.max` missing |
| subuid + linger + cgroup delegation        | none               | **OK**, all metrics except I/O |
| linger + delegation, no subuid             | mode A             | **OK**, with metrics |
| none                                       | modes A + B        | **OK**, `podman_metric_collection_failed=1` |

Mode A (no subuid ranges): `ignore_chown_errors=true` for the overlay store,
`podman run --user 0:0 --env HOME=/home/pwuser`; container root is the site user.
Mode B (no delegated cgroup): omit `--cpus`, `--memory`, `--cgroup-parent`.
Modes A and B were simulated with a wrapper around `podman`; check_cep does not
implement them yet. Without `HOME` the run fails (it writes to `/root/results`).

Requirements table (R1-R7 package level, C1-C4 check_cep changes) and the
trade-offs of the no-root mode are in git history: commit `08d32a0a`
(`CHECK_CEP.md` before it was shortened).

### Appendix A: how the subuid/subgid behaviour was checked

OMD creates site users with `groupadd -r` and `useradd -r` (omd.py `useradd()`);
`useradd -r` does not allocate subordinate ids. The script runs the same calls
in a container of each distribution (argument `-M` for the RPM based ones, as in
`USERADD_OPTIONS`) and compares with a regular user:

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
usermod --add-subuids 500000-565535 --add-subgids 500000-565535 site1 && echo "after usermod: [$(grep ^site1: /etc/subuid)]"
userdel site1 >/dev/null 2>&1; echo "after userdel: [$(grep ^site1: /etc/subuid)]"
```

Result: in all ten images (Rocky 8-10, Debian 12/13, Ubuntu 22.04/24.04/26.04,
Leap 15.6/16.0) the site user has no entry; the regular user has;
`usermod --add-subuids/--add-subgids` works everywhere; `userdel` removes the
entries. `useradd -F` is not in the help of Rocky 8, Rocky 9 and Ubuntu 22.04.

Without ranges (SLES 15.7, podman 4.9.5): `podman info` works and maps one uid;
pulling fails with `potentially insufficient UIDs or GIDs available in user
namespace`; with `ignore_chown_errors=true` the pull works, the container
starts with `--user 0:0` but not with the image's `USER pwuser` (`cannot setgid
to unmapped gid 1001`) and not with `--userns=keep-id` (`no mapping found for
uid 0`).
