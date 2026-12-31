#!/usr/bin/env bash
# Runtime smoke: render the generated launcher heredoc and execute real
# dispatch paths with stubbed PATH. Catches set -u unbound $1 (3.2.3) and
# sibling dispatch regressions that `bash -n` cannot see.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

ver="$(grep -m1 '^INSTALLER_VERSION=' "$ROOT/VERSION" | cut -d= -f2- | tr -d '" \r')"
cli="$(grep -m1 '^OPENCODE_CLI_VERSION=' "$ROOT/VERSION" | cut -d= -f2- | tr -d '" \r')"
[ -n "$ver" ] || { echo "FAIL: VERSION missing INSTALLER_VERSION"; exit 1; }
[ -n "$cli" ] || { echo "FAIL: VERSION missing OPENCODE_CLI_VERSION"; exit 1; }

# 1. Extract launcher heredoc from install.sh and render placeholders.
awk '$0 ~ /cat << .EOF. >/ && $0 ~ /LOCAL_BIN\/opencode"/ {f=1; next} f && /^EOF$/ {exit} f' \
    "$ROOT/install.sh" > "$TMP/opencode.raw"
[ -s "$TMP/opencode.raw" ] || { echo "FAIL: launcher heredoc not found"; exit 1; }
sed -e "s/__INSTALLER_VERSION__/$ver/g" -e "s/__OPENCODE_CLI_VERSION__/$cli/g" \
    "$TMP/opencode.raw" > "$TMP/opencode"
chmod +x "$TMP/opencode"
grep -q 'set -euo pipefail' "$TMP/opencode" || bad "rendered launcher missing set -euo pipefail"

# 2. Stubs: proot/curl/sleep/jq + proxy & bridge CLIs.
mkdir -p "$TMP/bin" "$TMP/home/.local/bin" "$TMP/prefix/bin"
cat > "$TMP/bin/proot-distro" <<'S'
#!/usr/bin/env bash
case "$*" in *--version*) echo "1.19.5" ;; esac
exit 0
S
cat > "$TMP/bin/curl" <<S
#!/usr/bin/env bash
case "\$*" in
  *healthz*) exit 0 ;;
  *releases*) exit 22 ;;
  *VERSION*) echo "INSTALLER_VERSION=$ver"; exit 0 ;;
  *) exit 0 ;;
esac
S
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/bin/sleep"
# jq stub always fails -> launcher takes the no-jq path, no external dep.
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/jq"
chmod +x "$TMP/bin/"*
for c in openrouter-bridge opencode-proxy; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/home/.local/bin/$c"
    chmod +x "$TMP/home/.local/bin/$c"
done

run_case() {
    local name="$1" want_rc="$2" input="$3"
    shift 3
    local out rc
    out="$(printf '%s' "$input" | HOME="$TMP/home" PREFIX="$TMP/prefix" PATH="$TMP/bin:$PATH" \
        timeout 20 bash "$TMP/opencode" "$@" 2>&1)"
    rc=$?
    if printf '%s' "$out" | grep -qi 'unbound variable'; then
        bad "$name: unbound variable"
        printf '%s\n' "$out" | sed 's/^/    /'
    elif [ "$want_rc" != "any" ] && [ "$rc" -ne "$want_rc" ]; then
        bad "$name: exit $rc (want $want_rc)"
        printf '%s\n' "$out" | tail -n 8 | sed 's/^/    /'
    else
        ok "$name: rc=$rc, no unbound"
    fi
}

run_case "no-arg launch (menu pick 1)" 0 $'1\n'
run_case "--update (current)" 0 "" --update
run_case "kill" 0 "" kill
run_case "doctor" any "" doctor

# 2b. Native-first execution: when $PREFIX/glibc/lib/ld-linux-aarch64.so.1 is
# present, oc_run must use it (no proot-distro login) for --version/run.
LD="$TMP/prefix/glibc/lib/ld-linux-aarch64.so.1"
mkdir -p "$TMP/prefix/glibc/lib"
printf '#!/usr/bin/env bash\nprintf "NATIVE:%%s\\n" "$*"\nexit 0\n' > "$LD"
chmod +x "$LD"
printf '#!/usr/bin/env bash\nprintf "PROOT:%%s\\n" "$*"\nexit 0\n' > "$TMP/bin/proot-distro"
chmod +x "$TMP/bin/proot-distro"
out="$(printf '1\n' | HOME="$TMP/home" PREFIX="$TMP/prefix" PATH="$TMP/bin:$PATH" timeout 20 bash "$TMP/opencode" run "hi" 2>&1 || true)"
if printf '%s' "$out" | grep -q 'NATIVE:'; then
    ok "native glibc loader is preferred for CLI execution"
else
    bad "native glibc loader was not used (output: $(printf '%s' "$out" | tail -n 3))"
fi
if printf '%s' "$out" | grep -q 'PROOT:'; then
    bad "proot-distro was invoked even though the native loader works"
else
    ok "proot-distro not invoked when native loader works"
fi
# Fallback: remove the loader -> proot-distro is used.
rm -f "$LD"
out="$(printf '1\n' | HOME="$TMP/home" PREFIX="$TMP/prefix" PATH="$TMP/bin:$PATH" timeout 20 bash "$TMP/opencode" run "hi" 2>&1 || true)"
if printf '%s' "$out" | grep -q 'PROOT:'; then
    ok "proot-distro fallback used when native loader is absent"
else
    bad "proot-distro fallback not used when native loader is absent"
fi

# 3. Launcher command wiring preserves native $PREFIX/bin/opencode and
#    installs the opencode-unlimited wrapper.
WIRE="$TMP/wire"
mkdir -p "$WIRE/home/.local/bin" "$WIRE/prefix/bin"
cat > "$WIRE/home/.local/bin/opencode" <<'S'
#!/usr/bin/env bash
printf 'UNLIMITED:%s\n' "$*"
S
chmod +x "$WIRE/home/.local/bin/opencode"
printf 'NATIVE_OPENCODE_264\n' > "$WIRE/prefix/bin/opencode"
awk '/^# >>> launcher command wiring/{f=1} f{print} /^# <<< launcher command wiring/{exit}' \
    "$ROOT/install.sh" > "$WIRE/wiring.sh"
if [ -s "$WIRE/wiring.sh" ]; then
    if HOME="$WIRE/home" PREFIX="$WIRE/prefix" bash "$WIRE/wiring.sh"; then
        if [ "$(cat "$WIRE/prefix/bin/opencode")" = "NATIVE_OPENCODE_264" ]; then
            ok "install preserves native opencode"
        else
            bad "install overwrote native opencode"
        fi
        if [ -x "$WIRE/prefix/bin/opencode-unlimited" ] && \
           [ "$(HOME="$WIRE/home" bash "$WIRE/prefix/bin/opencode-unlimited" doctor)" = "UNLIMITED:doctor" ]; then
            ok "opencode-unlimited wrapper execs local launcher"
        else
            bad "opencode-unlimited wrapper missing or not executable"
        fi
    else
        bad "launcher wiring block failed to run"
    fi
else
    bad "launcher wiring block not found"
fi

# No existing opencode: compatibility symlink is created.
WIRE2="$TMP/wire2"
mkdir -p "$WIRE2/home/.local/bin" "$WIRE2/prefix/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WIRE2/home/.local/bin/opencode"
if HOME="$WIRE2/home" PREFIX="$WIRE2/prefix" bash "$WIRE/wiring.sh"; then
    if [ -L "$WIRE2/prefix/bin/opencode" ] && \
       [ "$(readlink "$WIRE2/prefix/bin/opencode")" = "$WIRE2/home/.local/bin/opencode" ]; then
        ok "install adds legacy opencode symlink only when absent"
    else
        bad "legacy opencode symlink not created when absent"
    fi
else
    bad "launcher wiring block failed without existing opencode"
fi

# 4. Uninstaller cleanup preserves native opencode and removes only our files.
awk '/^# >>> launcher command cleanup/{f=1} f{print} /^# <<< launcher command cleanup/{exit}' \
    "$ROOT/uninstall.sh" > "$WIRE/cleanup.sh"
if [ -s "$WIRE/cleanup.sh" ]; then
    CLEAN="$TMP/clean"
    mkdir -p "$CLEAN/home/.local/bin" "$CLEAN/prefix/bin"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$CLEAN/home/.local/bin/opencode"
    printf 'NATIVE_OPENCODE_264\n' > "$CLEAN/prefix/bin/opencode"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$CLEAN/prefix/bin/opencode-unlimited"
    if HOME="$CLEAN/home" PREFIX="$CLEAN/prefix" bash "$WIRE/cleanup.sh"; then
        if [ "$(cat "$CLEAN/prefix/bin/opencode")" = "NATIVE_OPENCODE_264" ] && \
           [ ! -e "$CLEAN/prefix/bin/opencode-unlimited" ]; then
            ok "uninstall preserves native opencode and removes wrapper"
        else
            bad "uninstall cleanup damaged native opencode or left wrapper"
        fi
    else
        bad "launcher cleanup block failed to run"
    fi

    CLEAN2="$TMP/clean2"
    mkdir -p "$CLEAN2/home/.local/bin" "$CLEAN2/prefix/bin"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$CLEAN2/home/.local/bin/opencode"
    ln -s "$CLEAN2/home/.local/bin/opencode" "$CLEAN2/prefix/bin/opencode"
    if HOME="$CLEAN2/home" PREFIX="$CLEAN2/prefix" bash "$WIRE/cleanup.sh"; then
        if [ ! -L "$CLEAN2/prefix/bin/opencode" ]; then
            ok "uninstall removes legacy opencode symlink"
        else
            bad "uninstall left legacy opencode symlink"
        fi
    else
        bad "launcher cleanup block failed for legacy symlink"
    fi
else
    bad "launcher cleanup block not found"
fi

echo "----"
if [ "$fail" -eq 0 ]; then
    echo "LAUNCHER SMOKE PASSED"
else
    echo "LAUNCHER SMOKE FAILED"
fi
exit "$fail"
