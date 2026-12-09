# F4 / F5 -- test results

Both failure modes were resolved by running both branches on the target, not by
assuming one.

- **x86_64**: host **omen15** (CachyOS kernel), 2026-09-07, Trivalent
  `152.0.7977.82-447128`, nixpkgs-unstable (`glibc 2.42`). Sections below.
- **aarch64**: `ci-aarch64` on a native `ubuntu-24.04-arm` runner + a manual
  hardware run, 2026-09-08, Trivalent `152.0.7977.82-447136`. See "[aarch64](#aarch64)".

Re-run `verify/30-sandbox-selfcheck.sh` and the F4 build below whenever the
Trivalent version bumps **and** its changelog touches the launcher / sandbox /
build toolchain. A plain version bump does not require re-deciding.

---

## F4 -- glibc symbol compatibility

### 2026-12-09: default moved to Branch A

nixpkgs reached `glibc 2.44`, newer than the pinned Fedora tree (2.43). Branch B
then built cleanly but crashed at runtime: nixpkgs' `libsqlite3.so` (dlopen()'d
through NSS `libsoftokn3.so`) and `libLLVM` (mesa) need `GLIBC_2.44`, giving
`FATAL:crypto/nss_util.cc:146 nss_error=-5925` on the first HTTPS load. On
omen15 (x86_64, Trivalent `158.0.8127.88`) Branch A loaded the same page with no
NSS or glibc error.

`glibcStrategy` now defaults to `"nixpkgs"` when nixpkgs glibc >= 2.43 and to
`"fedora-rpm"` otherwise. installCheck layer 3b covers the NSS modules.
Branch A's loader reads `/etc/ld-nix.so.preload`, not `/etc/ld.so.preload`, so
the outer bwrap now masks both. One side effect: `passthru.unwrapped` run
directly on a host with `environment.memoryAllocator` set aborts with
`fatal allocator error`; use the wrapped package.

The sections below are the 2026-09 measurements, kept as history.

### 2026-09: original measurement

**Question:** can the vendor binary run against nixpkgs glibc (Branch A), or does
it need a Fedora glibc (Branch B)?

**Measurement.** `readelf -V` on `usr/lib64/trivalent/trivalent`:
```
required GLIBC symbol versions (max): ... GLIBC_2.38 GLIBC_2.42 GLIBC_2.43
```
The binary references **`GLIBC_2.43`**; nixpkgs-unstable ships **`glibc 2.42`**.

**Branch A** (`glibcStrategy = "nixpkgs"`, `autoPatchelfHook`, no bundled glibc):
builds cleanly, `auto-patchelf: 0 dependencies could not be satisfied`, then at
launch:
```
.../trivalent: /lib/libm.so.6: version `GLIBC_2.43' not found (required by .../trivalent)
```
=> **Branch A fails at load time.** Retained in `lib/mk-trivalent.nix` as a
runnable option so the failure is reproducible, not deleted.

**Branch B** (`glibcStrategy = "fedora-rpm"`, default): interpreter +
`RPATH` prefix set to a Fedora 44 `glibc-2.43-2.fc44` tree
(`lib/mk-glibc-rpm.nix`). Result:
```
$ result/bin/trivalent --version
Trivalent 152.0.7977.82 Built from source for Fedora release 44 (Forty Four)   # exit 0
```
(`libexpat.so.1: no version information available` warnings are cosmetic --
nixpkgs expat is built without symbol versioning; Chromium tolerates it.)

**Decision: Branch B (`fedora-rpm`) is the default.** Revisit only if
nixpkgs-stable glibc reaches >= the Trivalent build's glibc, at which point
Branch A becomes viable and removes the extra RPM download.

---

## F5 -- sandbox call-path parity under buildFHSEnv

**Question:** does wrapping in `buildFHSEnv` change the renderer isolation path
vs running the binary unwrapped? (Spec definition: the isolation *syscalls* must
match on both sides.)

**Structural fact:** the Trivalent RPM ships **no `chrome-sandbox` setuid
helper** (`find . -name chrome-sandbox` -> nothing). There is therefore no
setuid path for `buildFHSEnv` to break; the only sandbox available is Chromium's
unprivileged user-namespace + seccomp-bpf. The vendor launcher
`usr/lib64/trivalent/trivalent.sh` additionally runs the browser inside its own
`bwrap --cap-drop ALL --dev-bind / /` jail. We run **that launcher unmodified**
as the FHS `runScript` (shebang kept as `#!/usr/bin/bash`, no strip, no lib64
move) so the jail is preserved -- quixaq's flake execs the raw binary and drops
it.

**Measurement** (`verify/30-sandbox-selfcheck.sh https://example.org`, strace
`-f -e trace=unshare,clone,clone3,setuid,setresuid,seccomp,prctl,execve`):

| | wrapped (buildFHSEnv -> trivalent.sh -> bwrap -> chromium) | unwrapped (raw `trivalent`) |
|---|---|---|
| `CLONE_NEWUSER` (unpriv userns) | yes | yes |
| `CLONE_NEWPID` / `CLONE_NEWNET` | yes / yes | yes / yes |
| seccomp-bpf filter installed | yes | yes |
| `execve(.../chrome-sandbox)` / `setuid(0)` | none | none |
| `--no-sandbox` / `--disable-setuid-sandbox` | none | none |
| real page rendered | yes (`example.org`, 266 text chars, exit 0) | yes |

`RESULT: wrapped and unwrapped agree on sandbox call path [netns,pidns,seccomp-bpf,userns]`

**Decision: `buildFHSEnv` running the unmodified vendor launcher is acceptable.**
The wrapper does not weaken the sandbox. `verify/30-sandbox-selfcheck.sh` is the
standing runtime gate for this and must pass after every version bump.

---

## aarch64

Same `pins.nix` / `lib/verify.nix` flow, `glibcStrategy = "fedora-rpm"` default
(`lib/mk-glibc-rpm.nix` carries the Fedora 44 `glibc-2.43-2.fc44.aarch64.rpm`).

**F4 -- confirmed on real aarch64** (2026-09-08, Trivalent
`152.0.7977.82-447136`). The `ci-aarch64` job on a native `ubuntu-24.04-arm`
runner: `installCheckPhase` resolves the full 73-object transitive closure and
the aarch64 binary `loaded + relocated + ran: Trivalent 152.0.7977.82` -- the
Fedora aarch64 glibc satisfies its `GLIBC_2.43` needs, same as x86_64.
`glibcStrategy = "fedora-rpm"` is correct for both arches. (A qemu-user
pre-check on omen15 agreed.)

**F5 -- confirmed on aarch64** (2026-09-08). `verify/30-sandbox-selfcheck.sh
https://example.org` in the `ci-aarch64` job on a native `ubuntu-24.04-arm`
runner (after `sysctl kernel.apparmor_restrict_unprivileged_userns=0` -- Ubuntu
24.04 blocks unprivileged userns for unconfined binaries):

| | wrapped | unwrapped |
|---|---|---|
| `CLONE_NEWUSER` / `NEWPID` / `NEWNET` | yes / yes / yes | yes / yes / yes |
| seccomp-bpf filter | yes | yes |
| `execve(.../chrome-sandbox)` / `setuid(0)` | none | none |
| `--no-sandbox` / `--disable-setuid-sandbox` | none | none |
| real page rendered | yes (`example.org`, 266 text chars, exit 0) | yes |
| `LD_PRELOAD` sentinel reaches the browser | no (pre-exec helpers only) | -- |

`RESULT: wrapped and unwrapped agree on sandbox call path
[netns,pidns,seccomp-bpf,userns]` -- same as x86_64. A manual
`nix run …#trivalent -- --headless=new --dump-dom https://example.org` on real
aarch64 hardware also produced the full `Example Domain` DOM.
