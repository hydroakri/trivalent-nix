# Trivalent, repackaged from the secureblue RPM.
#
# Technique borrowed from quixaq/trivalent-nix (rpm2cpio unpack + FHS wrap);
# trust baseline is NOT borrowed -- `src` is lib/verify.nix's output, which
# only contains the RPM after layers 1+2+3 pass offline in the build graph.
# Its log + the shell-flow log ship in $out/share/trivalent/supply-chain-logs/.
#
# ---------------------------------------------------------------------------
# F4 (glibc symbol compatibility) -- see ../F4-F5-RESULTS.md. The Trivalent
#   binary references GLIBC_2.43 (readelf -V). The nixpkgs libs it loads are
#   built against nixpkgs' glibc, so the process must run on a glibc at least
#   that new:
#     nixpkgs glibc >= 2.43 -> "nixpkgs" (Branch A, autoPatchelfHook), default.
#     nixpkgs glibc <  2.43 -> "fedora-rpm" (Branch B): patch the interpreter +
#                              rpath onto a pinned Fedora 44 glibc tree.
#   Branch B on a nixpkgs glibc NEWER than the pinned tree crashes at runtime:
#   dlopen'd libs (NSS -> sqlite, mesa -> LLVM) need the newer symbols.
#
# F5 (sandbox call-path parity under the FHS wrapper) -- STATUS: measured on
#   omen15, see ../F4-F5-RESULTS.md. The RPM ships NO setuid chrome-sandbox
#   helper (find: none), so there is no setuid path for buildFHSEnv to break.
#   Chromium's real security boundary -- the unprivileged user-namespace +
#   seccomp-bpf sandbox for renderers -- is unaffected by how we launch it.
#   The vendor launcher trivalent.sh additionally wraps the browser in its own
#   `bwrap --cap-drop ALL` jail; secureblue's own maintainers describe this
#   outer layer as low-value ("mostly to remove hardened_malloc, not
#   significant security" -- NixOS/nixpkgs#531708), and the nixpkgs PR drops
#   it. We keep it only because running trivalent.sh UNMODIFIED as the FHS
#   runScript costs nothing and means zero edits to a security-sensitive
#   script (quixaq execs the raw binary and loses the layer). verify/30-
#   sandbox-selfcheck.sh is the runtime gate that nothing silently downgraded.
#
#   Preload scrub -- trivalent.sh keeps a system LD_PRELOAD (a NixOS
#   graphene-hardened-light / hardened_malloc) OUT of Chromium (PartitionAlloc
#   conflicts with it). We no longer *trust* it to: `fhsLaunch` (below) does
#   `env -u LD_PRELOAD -u LD_AUDIT -u LD_PROFILE -u LD_LIBRARY_PATH` as the
#   runScript, and `extraBwrapArgs` masks /etc/ld.so.preload at the outer
#   bwrap. The guarantee is now OWNED here. checks.launcher-scrub (behavioural,
#   in `nix flake check`) + verify/30 (exit 55, real hardware) detect a
#   regression in either our wiring or the vendor script.
# ---------------------------------------------------------------------------
{
  lib,
  stdenv,
  buildFHSEnv,
  callPackage,
  rpm,
  cpio,
  patchelf,
  autoPatchelfHook,
  # runtime libs the ELF needs (patchelf --print-needed):
  glib,
  glibc,
  nss,
  nspr,
  atk,
  at-spi2-core,
  dbus,
  cups,
  expat,
  libxcb,
  libx11,
  libxext,
  libxcomposite,
  libxdamage,
  libxfixes,
  libxrandr,
  libxkbcommon,
  alsa-lib,
  mesa,
  libgbm ? mesa,
  libffi,
  cairo,
  pango,
  systemd,
  pipewire,
  gcc-unwrapped,
  # wrapper env:
  bubblewrap,
  coreutils,
  bashInteractive,
  writeShellScript,

  arch ? (lib.head (lib.splitString "-" stdenv.hostPlatform.system)),
  # { versionRelease; version; rpmUrl; rpmHash; verified; verifyLogDir ? null; }
  # `verified` is lib/verify.nix's output dir -- its trivalent.rpm is the src, so
  # nothing unverified can enter the build.
  versionInfo,
  # "nixpkgs" (F4 branch A) | "fedora-rpm" (branch B). 2.43 is what the vendor
  # binary needs; installCheck layer 3 goes red if upstream raises that.
  glibcStrategy ? if lib.versionAtLeast glibc.version "2.43" then "nixpkgs" else "fedora-rpm",
}:
let
  inherit (versionInfo) versionRelease version;
  url = versionInfo.rpmUrl;
  hash = versionInfo.rpmHash;
  inherit (versionInfo) verified;
  verifyLogDir = versionInfo.verifyLogDir or null;

  runtimeLibs = [
    glib
    nss
    nspr
    atk
    at-spi2-core
    dbus
    cups
    expat
    libxcb
    libx11
    libxext
    libxcomposite
    libxdamage
    libxfixes
    libxrandr
    libxkbcommon
    alsa-lib
    mesa
    libgbm
    libffi
    cairo
    pango
    systemd
    pipewire
    gcc-unwrapped.lib
  ];

  fedoraGlibc =
    if glibcStrategy == "fedora-rpm" then callPackage ./mk-glibc-rpm.nix { inherit arch; } else null;

  # the RPM comes from lib/verify.nix -- it exists there only after layers 1+2+3
  src = "${verified}/trivalent.rpm";

  trivalentUnwrapped = stdenv.mkDerivation {
    pname = "trivalent-unwrapped";
    inherit version src;

    nativeBuildInputs = [
      rpm
      cpio
      patchelf
    ]
    ++ lib.optional (glibcStrategy == "nixpkgs") autoPatchelfHook;

    # autoPatchelfHook (branch A only) consumes these; harmless for branch B.
    buildInputs = runtimeLibs ++ lib.optional (glibcStrategy == "nixpkgs") glibc;

    unpackPhase = ''
      runHook preUnpack
      # Don't pipe rpm2cpio directly into cpio: cpio exits as soon as it hits
      # the archive's TRAILER!!! record, which can close the pipe while
      # rpm2cpio is still flushing trailing padding -- rpm2cpio then dies with
      # SIGPIPE (exit 141) even though extraction already succeeded. Land the
      # cpio stream on disk first so rpm2cpio always runs to completion.
      rpm2cpio "$src" > payload.cpio
      cpio -idm --quiet < payload.cpio
      rm payload.cpio
      runHook postUnpack
    '';

    dontConfigure = true;
    dontBuild = true;

    # Keep the vendor artifacts as close to the (verified) RPM as possible:
    # no shebang rewrite of trivalent.sh, no strip of the browser binary, no
    # lib64->lib shuffle. buildFHSEnv provides /usr/bin/bash so #!/usr/bin/bash
    # stays valid. (F5: fewer edits to the security-sensitive launcher.)
    dontPatchShebangs = true;
    dontStrip = true;
    dontMoveLib64 = true;
    # Branch B does its own interpreter/rpath patching; keep the generic ELF
    # hook off so it doesn't fight it. Branch A lets autoPatchelfHook run.
    dontAutoPatchelf = glibcStrategy != "nixpkgs";
    dontPatchELF = glibcStrategy != "nixpkgs";

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -a usr/. "$out/"
      [ -d etc ] && cp -a etc "$out/etc" || true
      chmod -R u+w "$out"   # RPM ships read-only dirs; we still need to write into them

      binroot="$(dirname "$(find "$out" -name trivalent.sh -type f | head -n1)")"
      [ -n "$binroot" ] && [ -f "$binroot/trivalent" ] || { echo "layout changed: no trivalent.sh / trivalent"; exit 1; }
      echo "binroot=$binroot"

      # $out/bin/trivalent is a relative symlink into ../../usr/lib64/... from the
      # RPM; repoint it at the real launcher inside $out.
      mkdir -p "$out/bin"
      ln -sf "$binroot/trivalent.sh" "$out/bin/trivalent"

      ${lib.optionalString (glibcStrategy == "fedora-rpm") ''
        interp="${fedoraGlibc}/usr/lib64/ld-linux-x86-64.so.2"
        [ "${arch}" = "aarch64" ] && interp="${fedoraGlibc}/usr/lib/ld-linux-aarch64.so.1"
        newrpath="${fedoraGlibc}/usr/lib64:${lib.makeLibraryPath runtimeLibs}"
        for elf in "$binroot/trivalent" "$binroot/chrome_crashpad_handler"; do
          [ -f "$elf" ] || continue
          patchelf --set-interpreter "$interp" "$elf"
          old="$(patchelf --print-rpath "$elf" 2>/dev/null || true)"
          patchelf --set-rpath "$newrpath''${old:+:$old}" "$elf"

          # One glibc per process. patchelf writes DT_RUNPATH, which only covers
          # this ELF's *direct* deps; every nixpkgs lib in runtimeLibs carries its
          # own RUNPATH -> nixpkgs' glibc. libc.so.6 is safe (already mapped by
          # the exe, so later NEEDED entries dedupe by soname), but the stub
          # sonames (librt, libpthread, libdl, ...) are not NEEDED by the exe, so
          # the first nixpkgs lib that wants one pulls nixpkgs' copy, which is
          # version-paired with nixpkgs' ld.so/libc, not Fedora's. nixpkgs glibc
          # 2.44's librt.so.1 then dies on GLIBC_PRIVATE `__pointer_chk_guard`.
          # Making the exe NEEDED each Fedora-provided soname maps it from the
          # Fedora tree first (main's direct deps load before any grandchild),
          # so every later request dedupes onto it -- independent of whichever
          # glibc nixpkgs ships.
          for so in libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libutil.so.1 \
                    libresolv.so.2 libanl.so.1 libmvec.so.1; do
            if [ -e "${fedoraGlibc}/usr/lib64/$so" ]; then
              patchelf --add-needed "$so" "$elf"
            fi
          done
        done
      ''}

      # supply-chain verification logs travel with the package (acceptance req 1)
      logdir="$out/share/trivalent/supply-chain-logs"
      mkdir -p "$logdir"
      cp --no-preserve=mode,ownership ${verified}/supply-chain.log "$logdir/pure-build.log"
      ${lib.optionalString (verifyLogDir != null) ''
        cp -r --no-preserve=mode,ownership ${verifyLogDir}/. "$logdir/"
      ''}
      printf '%s\n' \
        "version-release : ${versionRelease}" \
        "rpm url         : ${url}" \
        "rpm sri         : ${hash}" \
        "verified by     : lib/verify.nix (offline, in the build graph)" \
        "glibc strategy  : ${glibcStrategy}" > "$logdir/PIN.txt"
      chmod -R u+w "$out/share/trivalent"

      runHook postInstall
    '';

    # Fail the BUILD loudly on nixpkgs drift instead of shipping a broken
    # browser. Runs on `nix build` and via `nix flake check` (checks.trivalent).
    # Layers, cheapest first:
    #   1. interpreter exists; every direct DT_NEEDED resolves by name in RPATH
    #      (catches an attr rename that still eval'd, or a soname bump)
    #   2. `ld.so --list` on the patched binary: FULL TRANSITIVE closure -- any
    #      "not found" at any depth fails (a runtime lib whose own deps drifted)
    #   3. actually load+relocate it (`$bin --version`): catches symbol-version
    #      breaks like `GLIBC_2.43 not found` / `undefined symbol` that trace
    #      mode cannot see. A clean env-only failure (no display, minimal /proc
    #      in the sandbox) is tolerated; a linker error is not.
    #   3b. `ld.so --list` on the NSS modules, which are dlopen()'d and so are
    #      invisible to 1-3; a failure there kills the browser on first HTTPS
    #   4. the vendor launcher still has the structure F5 depends on
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      fail() { echo "DRIFT: $*"; exit 1; }
      root="$(dirname "$(find "$out" -name trivalent.sh -type f | head -n1)")"
      [ -n "$root" ] && [ -f "$root/trivalent" ] || fail "no trivalent binary in \$out"

      for bin in "$root/trivalent" "$root/chrome_crashpad_handler"; do
        [ -f "$bin" ] || continue
        echo "== $(basename "$bin") =="
        interp="$(patchelf --print-interpreter "$bin")"
        [ -e "$interp" ] || fail "interpreter '$interp' does not exist"
        rpath="$(patchelf --print-rpath "$bin")"
        IFS=: read -ra dirs <<< "$rpath"
        # Branch A: autoPatchelf leaves glibc out of RPATH, ld.so searches it itself
        ${lib.optionalString (glibcStrategy == "nixpkgs") ''dirs+=("${glibc}/lib")''}

        # (1) direct DT_NEEDED resolve by filename
        while read -r so; do
          case "$so" in ld-linux*|"") continue ;; esac
          found=; for d in "''${dirs[@]}"; do [ -e "$d/$so" ] && { found=1; break; }; done
          [ -n "$found" ] || fail "DT_NEEDED '$so' not resolvable in rpath (attr rename / soname bump?)"
        done < <(patchelf --print-needed "$bin")

        # (2) full transitive closure via the binary's own ld.so
        list="$("$interp" --list "$bin" 2>&1 || true)"
        if printf '%s\n' "$list" | grep -q 'not found'; then
          printf '%s\n' "$list" | grep 'not found' >&2
          fail "transitive shared-lib closure has unresolved entries"
        fi
        echo "  transitive closure resolves ($(printf '%s\n' "$list" | grep -c '=>') objects)"

        ${lib.optionalString (glibcStrategy == "fedora-rpm") ''
          # (2b) exactly one glibc: any soname the Fedora tree provides must
          #      resolve INTO it. A second copy (nixpkgs') is ABI-paired with a
          #      different ld.so/libc and breaks at relocation time -- but only
          #      when nixpkgs' glibc drifts far enough, so the (3) load test
          #      alone passes by luck until it doesn't. Fail on the structure.
          while read -r so _ path _; do
            case "$so" in ld-linux*|linux-vdso*|"") continue ;; esac
            [ -n "$path" ] || continue
            if [ -e "${fedoraGlibc}/usr/lib64/$so" ]; then
              case "$path" in
                "${fedoraGlibc}"/*) ;;
                *) fail "'$so' resolves to $path, not the Fedora glibc (second glibc in the process)" ;;
              esac
            fi
          done <<< "$list"
        ''}

        # (3) real load + relocation -- only on the browser binary; the crashpad
        #     handler is an IPC daemon, not a CLI, and --version misbehaves.
        #     The binary is BIND_NOW + full RELRO, so this eagerly resolves EVERY
        #     symbol in the binary AND its entire transitive link closure (not
        #     just the RPATH libs) -- a removed export / soname / glibc-symbol
        #     break anywhere in that graph fails here. LD_BIND_NOW is belt-and-
        #     suspenders in case a future Trivalent build drops the flag.
        #     NOT covered: libraries dlopen()'d at runtime. NSS modules are (3b)
        #     below; GL/VA-API drivers, pipewire/cups modules and libsecret are
        #     verify/30's job.
        if [ "$(basename "$bin")" = trivalent ]; then
          # (3b) the dlopen()'d NSS modules, under the same loader + search path
          for so in libsoftokn3.so libfreeblpriv3.so libnssckbi.so; do
            mod="${lib.getLib nss}/lib/$so"
            [ -e "$mod" ] || fail "NSS module '$so' missing (nss layout changed)"
            if ! mlist="$("$interp" --library-path "$rpath" --list "$mod" 2>&1)" \
              || printf '%s\n' "$mlist" | grep -q 'not found'; then
              printf '%s\n' "$mlist" | grep -v '=>' >&2
              fail "NSS module '$so' cannot load under $interp"
            fi
          done
          echo "  dlopen'd NSS modules load"

          vout="$(timeout 40 env -i HOME="$TMPDIR" PATH=/noexist LD_BIND_NOW=1 \
                    "$bin" --version 2>&1 || true)"
          if printf '%s\n' "$vout" | grep -Eq "version \`GLIBC_[0-9.]+' not found|undefined symbol|error while loading shared|cannot open shared object|relocation error"; then
            printf '%s\n' "$vout" | grep -Ev 'no version information available' >&2
            fail "dynamic loader/relocation error -- glibc or a runtime lib is ABI-incompatible"
          fi
          if printf '%s\n' "$vout" | grep -q "^Trivalent "; then
            echo "  loaded + relocated + ran: $(printf '%s\n' "$vout" | grep '^Trivalent ')"
          else
            echo "  note: no --version banner in the build sandbox, but no linker/reloc error"
          fi
        fi
      done

      sh="$(find "$out" -name trivalent.sh -type f | head -n1)"
      grep -q 'exec bwrap' "$sh" || fail "vendor trivalent.sh no longer 'exec bwrap' -- re-check F5"
      grep -q 'readlink -f "\?''${0}' "$sh" || echo "note: trivalent.sh \$0-resolution idiom changed (non-fatal)"

      # Non-fatal breadcrumbs for the LD_* preload scrub. The load-bearing gate
      # is now checks.launcher-scrub (behavioural) + the fhsLaunch `env -u`
      # wrapper (owns the guarantee); these just flag an upstream reword early.
      for v in LD_PRELOAD LD_AUDIT LD_PROFILE LD_LIBRARY_PATH; do
        grep -qF "declare -rx $v=\"\"" "$sh" \
          || echo "WARN: trivalent.sh no longer has 'declare -rx $v=\"\"' -- checks.launcher-scrub + the env -u wrapper are now load-bearing"
      done
      grep -q 'ld\.so\.preload' "$sh" \
        || echo "WARN: trivalent.sh dropped its /etc/ld.so.preload bwrap arg -- the outer extraBwrapArgs mask is now sole coverage"

      echo "installCheck OK: interpreter + transitive closure + load/reloc + launcher structure"
      runHook postInstallCheck
    '';

    passthru = { inherit fedoraGlibc; };
  };

  # Own the LD_PRELOAD/LD_AUDIT/LD_PROFILE/LD_LIBRARY_PATH scrub instead of
  # trusting trivalent.sh to keep doing it. This runs as the buildFHSEnv
  # runScript -- BEFORE trivalent.sh's bash starts -- so an upstream rewrite that
  # drops `declare -rx LD_PRELOAD=""` (renames it, moves it to a sourced conf,
  # switches to `--unsetenv` ...) still cannot leak a system-wide preload
  # (NixOS environment.memoryAllocator.provider = "graphene-hardened-light" /
  # hardened_malloc) into Chromium. trivalent.sh's own clear, if kept, is now
  # redundant belt-and-suspenders. LD_LIBRARY_PATH is stripped too: trivalent.sh
  # already clears it, the patched binary resolves via RPATH + the FHS ldconfig
  # cache, and installCheck layer 3 proves a clean-env (`env -i`) load works.
  fhsLaunch = writeShellScript "trivalent-fhs-launch" ''
    exec ${lib.getExe' coreutils "env"} \
      -u LD_PRELOAD -u LD_AUDIT -u LD_PROFILE -u LD_LIBRARY_PATH \
      ${trivalentUnwrapped}/bin/trivalent "$@"
  '';
in
buildFHSEnv {
  pname = "trivalent";
  inherit version;

  # Run the vendor launcher via a thin `env -u` shim (see fhsLaunch above); the
  # launcher itself is still executed UNMODIFIED (see F5 note).
  runScript = "${fhsLaunch}";

  # Mask the /etc/ld.so.preload vector at the OUTER bwrap, unconditionally --
  # independent of trivalent.sh's own conditional `--ro-bind-try /dev/null
  # /etc/ld.so.preload` and of whether a future nixpkgs buildFHSEnv starts
  # binding /etc/ld.so.preload from the host. Applied after buildFHSEnv's
  # `--tmpfs /etc`, so it wins; the vendor's inner `--dev-bind / /` inherits it.
  extraBwrapArgs = [
    "--ro-bind-try"
    "/dev/null"
    "/etc/ld.so.preload"
    # nixpkgs' ld.so (Branch A) reads this one instead; NixOS
    # environment.memoryAllocator writes it.
    "--ro-bind-try"
    "/dev/null"
    "/etc/ld-nix.so.preload"
  ];

  targetPkgs =
    pkgs:
    (with pkgs; [
      bubblewrap # vendor trivalent.sh: `exec bwrap ...`
      coreutils # id, uname, readlink, mkdir, touch, cat
      bashInteractive # #!/usr/bin/bash + `source` of conf.d
    ])
    ++ runtimeLibs;

  extraInstallCommands = ''
    mkdir -p "$out/share/applications" "$out/share/icons"
    cp -a ${trivalentUnwrapped}/share/applications/. "$out/share/applications/" || true
    cp -a ${trivalentUnwrapped}/share/icons/. "$out/share/icons/" || true
    cp -a ${trivalentUnwrapped}/share/trivalent "$out/share/trivalent" || true
    substituteInPlace "$out/share/applications/trivalent.desktop" \
      --replace-quiet "/usr/bin/trivalent" "$out/bin/trivalent" || true
  '';

  passthru = {
    unwrapped = trivalentUnwrapped;
    inherit (trivalentUnwrapped.passthru) fedoraGlibc;
    inherit versionRelease glibcStrategy;
    # nixpkgs convention: `nix-shell maintainers/scripts/update.nix` / nix-update
    # discovers this. Same program as `nix run .#update`. Emits the commit JSON.
    updateScript = {
      command = [ "${callPackage ./update.nix { }}/bin/trivalent-update" ];
      supportedFeatures = [ "commit" ];
      attrPath = "trivalent";
    };
  };

  meta = {
    description = "secureblue Trivalent (hardened Chromium), repackaged from the signed RPM with 3-layer supply-chain verification";
    homepage = "https://github.com/secureblue/Trivalent";
    # Chromium's tree is BSD-3 plus GPLv2-only and Apache-2.0 components
    # (matches nixpkgs' own chromium / the pending nixpkgs trivalent PR).
    license = with lib.licenses; [
      bsd3
      gpl2Only
      asl20
    ];
    mainProgram = "trivalent";
    platforms = [ "${arch}-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
