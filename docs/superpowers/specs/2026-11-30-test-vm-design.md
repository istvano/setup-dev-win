# W6 + L6: unattended Hyper-V test machine for setup-dev-linux-wsl — design

Date: 2026-11-30. Spans two repositories: `setup-dev-win` (the host side,
`script/test-vm.ps1`) and `setup-dev-linux-wsl` (the guest side, `script/test-install`).
The same file is committed in both. Amends spec `2026-11-24-setup-dev-win-linux-design.md`
sections 6.11 (destructive test harness), 6.12 (lab VM) and 7.10 (`script/test-install`),
and the W6 and L6 rows of its phase table.

## Intent

The operator wants a throwaway Linux machine, created on the Windows host with Hyper-V,
that proves a first install of `setup-dev-linux-wsl --target linux` works from nothing,
**with no human action between starting the command and reading the result**: no
installer screens, no prompts, no clicks. It is the Windows host's equivalent of the
Mac's `script/vm` + `script/test-install` (setup-dev-mac ADR-036), narrowed to one guest.

It closes two roadmap items at once:
- **W6** (setup-dev-win): "full bootstrap passes in the VM" — redefined below.
- **L6 test-install** (setup-dev-linux-wsl): "a throwaway install passes".

## Spec changes (operator decisions, 2026-11-30)

- **Unattended end to end.** The spec's "golden checkpoint after a manual OOBE" is
  replaced by an image built and provisioned by script, every run.
- **One guest: Ubuntu 26.04, testing `--target linux`.** The Windows 11 guest (testing
  setup-dev-win itself, with WSL nested) is **out of scope for now**; the harness is
  shaped so it can be added later. W6's "done" becomes: *the setup-dev-linux-wsl
  bootstrap passes in a Hyper-V VM started by `script/test-vm.ps1`.*
- **No lab VM.** Spec 6.12 (isolated VM for hostile work) is dropped from this phase and
  stays a later item; nothing here is an isolation boundary or is offered as one.
- **L6's test-install runs in this VM**, not in a throwaway WSL distro (spec 7.10's WSL
  variant remains possible later; the guest script is written so it can run there too).

## Goals

1. `pwsh -File script\test-vm.ps1` (non-elevated) creates a fresh Ubuntu 26.04 VM, runs
   `setup-dev-linux-wsl`'s bootstrap with `--target linux` and its verify inside it, and
   prints PASS or FAIL with the log path. Exit 0 only on PASS.
2. No interaction after the command starts. The only manual steps are one-time:
   selecting the `lab` profile (Hyper-V) and signing out/in once for group membership.
3. Every run starts from the vendor image, never from a previous run's state.
4. The VM is deleted after a PASS; after a FAIL it is kept (stopped) for inspection, and
   `-Remove` deletes kept test VMs.
5. Docker, the container substrate and k3d really run in the guest (Hyper-V gives the
   guest hardware virtualization; nothing here needs nested virtualization): a k3d
   cluster reaches `Ready` and a loopback-published container answers (the smoke step).

## Non-goals

- A Windows guest; a lab or hostile-work VM; GPU passthrough (gpu-check reports
  `absent` in the guest, which is correct).
- Testing an unpushed working tree: the guest clones from GitHub (both repositories are
  public), so a branch under test must be pushed.
- Running in CI: GitHub's Windows runners offer no Hyper-V. CI covers the scripts'
  logic with mocks; the real run is on the operator's machine.

## Anti-goals

- **`test-install` changing a real machine.** It refuses to run unless the machine is
  marked as a throwaway test machine (below).
- A PASS that proves less than it says: a step that could not run is FAIL or an explicit
  `not checked:` line in the log, never silence.
- Credentials of the operator in the guest. The guest gets a per-run SSH key and a
  placeholder git identity, nothing from the host's profile.
- An admin prompt on every run.

## Approaches considered

- **A (chosen): each repository owns its half.** setup-dev-win drives Hyper-V; setup-dev-
  linux-wsl owns what "a good install" means, runnable in any throwaway Linux.
- **B: everything in setup-dev-win** (guest steps in the cloud-init file). Puts the
  Linux repository's acceptance logic in the Windows repository; L6 still has no script.
- **C: everything in setup-dev-linux-wsl**, driving Hyper-V through `powershell.exe`
  interop. Rejected: Hyper-V needs Windows admin rights, and a Linux repository managing
  Windows features breaks the repositories' split.

## Design

### Prerequisites (setup-dev-win)

- **Hyper-V**: the existing `lab` profile (ADR-008, Pro only) enables
  `Microsoft-Hyper-V-All`. `test-vm.ps1` refuses with a pointer to
  `pwsh -File script\setup.ps1 -Stage features -Profiles <recorded>,lab` when the Hyper-V
  module or service is missing.
- **No elevation per run**: with `lab`, the features stage's elevated script also adds
  the current user to the local **Hyper-V Administrators** group (well-known SID
  `S-1-5-32-578`, matched by SID, not name) if absent, and says a sign-out is needed.
  `test-vm.ps1` refuses (clear message, never self-elevates) when the user is neither in
  that group nor elevated. verify gains a check under `lab`: the user is in the group.
- **Network**: Hyper-V's built-in `Default Switch` (NAT, internet access, not on the
  LAN). Refuse if absent.
- **Storage**: VM files under `D:\Hyper-V\setup-dev-test\` by default (spec 6.11's
  `D:\Hyper-V`), overridable with `-VmRoot`; the image cache under
  `D:\Hyper-V\setup-dev-test\cache\`. Refuse, naming `-VmRoot`, if the drive is absent.

### The image

- Ubuntu's official 26.04 **release** cloud image from
  `https://cloud-images.ubuntu.com/releases/resolute/release/`, newest stable, not pinned
  (latest-stable rule for this host; ADR-011 on the Linux side). Its SHA-256 is checked
  against `SHA256SUMS` from the same directory before use; a mismatch deletes the
  download and fails. Trust: HTTPS to Canonical plus the checksum file; the GPG signature
  on `SHA256SUMS` is not checked (no gpg on a stock Windows host) — recorded in the ADR.
- Cached as a base `.vhdx` (re-downloaded when `SHA256SUMS` changes). Each run uses a
  **differencing disk** on that base, grown to 64 GB; the guest grows its root
  partition on first boot (cloud-init `growpart`).
- **Artifact: the generic `resolute-server-cloudimg-amd64.img`** (QCOW2, UEFI/GPT, boots
  in a Generation 2 VM), converted to `.vhdx` with `qemu-img convert -O vhdx`. Settled by
  vendor documentation, so no probe is run (amendment, 2026-11-30): Ubuntu's Azure VHDs
  ship `/etc/cloud/cloud.cfg.d/90_dpkg.cfg` with `datasource_list: [ Azure ]`; Canonical
  says they boot on Hyper-V but are not fully functional there, and a single-entry
  datasource list makes cloud-init ignore a NoCloud seed. Fixing that needs the image's
  ext4 filesystem edited offline, which Windows cannot do without elevation.
  (Microsoft, "Prepare Ubuntu Azure Marketplace Image for Azure Local VM Deployment";
  benmaddison/hyperv-cloud-image.)
- **`qemu-img`** comes from the QEMU for Windows winget package, added to the `lab`
  profile (a host tool used only by `test-vm.ps1`; the builder confirms the winget id and
  that `qemu-img.exe` is reachable after install). `test-vm.ps1` refuses, naming the
  profile, when `qemu-img` is missing.
- **The guest's IP** is printed by `runcmd` to the serial console
  (`setup-dev-test-install: ip=<address>`) rather than read from Hyper-V's KVP integration,
  which the generic image does not run by default.

### First boot: the NoCloud seed

- A small ISO with volume label `cidata` holding `user-data` and `meta-data`, built
  without extra tools through Windows' inbox IMAPI2 file-system COM API (no admin
  needed). Attached as the VM's DVD.
- `user-data` (cloud-config), per run:
  - user `tester`, passwordless sudo (a throwaway machine), the per-run SSH public key,
    no password login;
  - writes the marker file `/etc/setup-dev-test-machine` (content: the run id);
  - `runcmd`: clone `https://github.com/istvano/setup-dev-linux-wsl` at `-Ref`
    (branch, tag or commit; default `main`) into `~/workspace/setup-dev-linux-wsl` as
    `tester`, then run `script/test-install` as `tester` with its output also written to
    the serial console.
- VM: Generation 2, Secure Boot on with the `MicrosoftUEFICertificateAuthority` template
  (required for Ubuntu), 4 vCPUs, 8 GB static memory, checkpoints disabled, name
  `setup-dev-test-<yyyyMMdd-HHmmss>`, COM1 mapped to a named pipe.

### Results

- **Serial console** is the result channel (works before networking, needs no IP
  discovery): the host reads COM1's named pipe into
  `<VmRoot>\logs\<vm-name>.log` and stops at the line
  `setup-dev-test-install: PASS` or `setup-dev-test-install: FAIL`, or at `-Timeout`
  (default 60 minutes → FAIL "timed out", VM kept).
- **SSH** for a kept VM: the per-run private key stays in `<VmRoot>\logs\` (ACL: current
  user only) and the log ends with the `ssh -i … tester@<ip>` line when the guest's IP
  is known, else `ssh -i … tester@<vm-name>.mshome.net`, after a line with the VM's MAC
  and `Get-NetNeighbor -LinkLayerAddress <mac>` (amendment, 2026-11-30, from the final
  review: the generic image runs no KVP daemon, so Hyper-V Manager shows no IP, and the
  Default Switch's subnet can change at each host boot). Inbox Windows OpenSSH client;
  `test-vm.ps1` refuses, naming the optional feature, when `ssh-keygen` is missing.

### `script/test-install` (setup-dev-linux-wsl)

- Refuses to run unless `/etc/setup-dev-test-machine` exists (or
  `SETUP_DEV_TEST_MACHINE=1` for running in another throwaway such as a WSL test distro),
  and refuses as root (repository rule).
- Runs from the clone it lives in. Steps, each logged with a header:
  1. `./bootstrap apply --target linux --non-interactive --git-name "setup-dev test"
     --git-email "test-install@example.invalid"` with the default profiles, or
     `--profiles` passed through;
  2. a second `./bootstrap apply` with the same arguments (idempotency: it must exit 0);
  3. `./script/verify` in a **new login shell** (so the docker group and shell config are
     the ones a real next session sees);
  4. **smoke** (operator decision, 2026-11-30), in a new login shell: `k3d cluster create`
     a throwaway cluster on the substrate network, wait until its node is `Ready`
     (bounded wait), delete it; then `docker run -d -p 127.0.0.1:8080:80` a throwaway web
     container, fetch `http://127.0.0.1:8080/` successfully, remove it. Images come
     anonymously from Docker Hub (about 100 pulls per 6 hours per public IP; a few runs a
     day stay well inside it). The smoke step cleans up what it created even when it fails.
- **Substrate subnet clash** (operator decision, 2026-11-30): Hyper-V's `Default Switch`
  picks a new subnet in 172.16.0.0/12 at each host boot, sometimes inside the substrate's
  default `172.30.0.0/16`, which `script/docker-substrate` then rightly refuses. Before
  step 1, test-install checks the guest's routes: if `172.30.0.0/16` is free, the default
  is tested unchanged; otherwise it chooses a free /16 in 172.16.0.0/12, passes it as
  `SUBSTRATE_NETWORK_SUBNET` to every step, and logs
  `note: substrate subnet overridden to <cidr> (Default Switch uses <its subnet> this boot)`.
- Prints `setup-dev-test-install: PASS` only if all four exit 0, else
  `setup-dev-test-install: FAIL (<step>)`; exit status matches.
- The identity check's GitHub step stays a warning (no key enrolled), as designed.

### Interface

```
pwsh -File script\test-vm.ps1 [-Ref main] [-Profiles CSV] [-VmRoot D:\Hyper-V\setup-dev-test]
                              [-Timeout 60] [-Keep]
pwsh -File script\test-vm.ps1 -Remove        # delete every kept setup-dev-test-* VM and its files
```

`-Keep` keeps the VM after a PASS too. Only VMs named `setup-dev-test-*` are ever
touched; nothing else in Hyper-V is read or changed.

### Records

- setup-dev-win: ADR-031 "Hyper-V test machine for setup-dev-linux-wsl" (decisions above,
  the image decision, trust statement, spec changes); OPERATIONS section (one-time
  prerequisites, running, reading the log, SSH into a kept VM, `-Remove`); TASKS: W6
  redefined and closed when the acceptance passes; the Windows guest and the lab VM as
  open items.
- setup-dev-linux-wsl: ADR-021 "test-install runs in a throwaway machine"; OPERATIONS;
  TASKS: close L6's test-install half (update-report stays open).

## Acceptance (on the machine)

1. `lab` selected; after one sign-out, `pwsh -File script\test-vm.ps1` runs
   non-elevated, with no window or prompt appearing, and ends `PASS`; the VM is gone.
2. `-Ref` on a pushed branch that breaks bootstrap ends `FAIL (bootstrap)`; the VM is kept
   and reachable with the printed SSH command; `-Remove` deletes it.
3. A second run re-uses the cached image (no download) and still starts clean.
4. `script/test-install` run on a normal machine (no marker) refuses without changing
   anything.
5. The log of a PASS shows the smoke step's cluster `Ready` and the HTTP fetch, and, on a
   boot where the Default Switch landed in 172.30.x.x, the subnet override note.

## Builder's calls (from the design review, marked)

- Group membership: the features stage launches the elevated script also when the user is
  not in Hyper-V Administrators (today it launches only for a missing feature or WSL); the
  caller passes the user's SID; verify mirrors the existing "Hyper-V enabled without
  `lab`" rule for "membership without `lab`".
- If inbox IMAPI2 will not instantiate inside packaged pwsh (ADR-017 saw this with DISM's
  COM class), the ISO step runs under Windows PowerShell 5.1.
- `-Profiles` on `test-vm.ps1` means the Linux repository's profiles.
- The Ubuntu release follows `wsl/ubuntu.lock.psd1` rather than being hard-coded.
- **test-install starts outside cloud-init's final stage** (amendment, 2026-11-30, from the
  Linux final review): `runcmd` launches it with `systemd-run --no-block` as a transient
  unit running as `tester` (HOME set), stdout and stderr to `/dev/ttyS0` (opened by
  systemd as root; `tester` cannot open the console itself). Run directly from `runcmd`,
  its `cloud-init status --wait` would wait for the very stage that is running it. test-install
  also detects being inside `cloud-final.service` and then skips that wait with a note.
- In the throwaway machine test-install stops `apt-daily.timer`, `apt-daily-upgrade.timer`
  and `unattended-upgrades.service`, then waits for the apt locks, so periodic apt jobs
  cannot take the lock during bootstrap.
- The guest's sudoers rule is `tester ALL=(ALL:ALL) NOPASSWD:ALL` (bootstrap's first
  session uses `sudo -u <self> -g docker`, which a users-only rule may refuse); tester's
  shell is `/bin/bash`.
- The seed ISO is detached and deleted after first boot (setup-dev-win AGENTS.md:
  user-data deleted after first boot).
- The guest clones to the production path `~/workspace/setup-dev-linux-wsl`.
- Whether a non-elevated member of Hyper-V Administrators can read the COM1 named pipe
  is confirmed in the on-machine acceptance; if not, the log falls back to what the guest
  wrote over SSH, and the ADR says so. (Amendment, 2026-11-30, from the final review: that
  run ends `FAIL (serial access denied)`, exit 1, and leaves the VM running with its seed
  attached, so first boot can still create `tester`.)

## Left to the builder

- Exact cloud-config keys, the IMAPI2 ISO code, and the named-pipe reader.
- Test structure: Pester with Hyper-V cmdlets mocked (setup-dev-win, CI only); shell tests
  with a fake marker and fake bootstrap (setup-dev-linux-wsl).
