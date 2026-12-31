#!/data/data/com.termux/files/usr/bin/bash
# OpenCode Termux Unlimited (proot) Uninstaller
# Clean removal of binaries, daemons, proxies, and the Ubuntu proot container

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

echo -e "${CYAN}${BOLD}=== OpenCode Termux Unlimited (proot) Uninstaller ===${NC}"

echo "[*] Stopping active background daemons..."
# Stop only this install's proxy/bridge through their own managers (PID-scoped).
# No broad `pkill -9 -f` patterns: other harnesses on this device share names
# and ports.
[ -x "$HOME/.local/bin/opencode-proxy" ] && "$HOME/.local/bin/opencode-proxy" stop >/dev/null 2>&1 || true
[ -x "$HOME/.local/bin/openrouter-bridge" ] && "$HOME/.local/bin/openrouter-bridge" stop >/dev/null 2>&1 || true

echo "[*] Stopping proot container sessions (ubuntu)..."
if command -v proot-distro >/dev/null 2>&1; then
    proot-distro kill --signal KILL ubuntu 2>/dev/null || true
    pkill -9 -f "(installed-rootfs|containers)/ubuntu" 2>/dev/null || true
else
    echo "[*] proot-distro not found; skipping proot session cleanup."
fi

echo "[*] Removing installed binaries and wrappers..."
# >>> launcher command cleanup (preserve native opencode)
rm -f "$HOME/.local/bin/opencode" 2>/dev/null || true
rm -f "$HOME/.local/bin/opencode-bin" 2>/dev/null || true
rm -f "$HOME/.local/bin/opencode-bin.orig" 2>/dev/null || true
rm -f "$HOME/.local/bin/opencode-bin.pre-glm" 2>/dev/null || true
rm -f "$HOME/.local/bin/opencode-proxy" 2>/dev/null || true
rm -f "$HOME/.local/bin/openrouter-bridge" 2>/dev/null || true
rm -f "${PREFIX:-/data/data/com.termux/files/usr}/bin/opencode-unlimited" 2>/dev/null || true
# Remove the legacy `opencode` command only when it is our symlink.
if [ -L "${PREFIX:-/data/data/com.termux/files/usr}/bin/opencode" ] && \
   [ "$(readlink "${PREFIX:-/data/data/com.termux/files/usr}/bin/opencode" 2>/dev/null || true)" = "$HOME/.local/bin/opencode" ]; then
    rm -f "${PREFIX:-/data/data/com.termux/files/usr}/bin/opencode" 2>/dev/null || true
fi
# <<< launcher command cleanup

echo "[*] Removing proxy runtimes and engines..."
rm -rf "$HOME/.opencode-proxy" 2>/dev/null || true
rm -rf "$HOME/.local/share/openrouter-bridge" 2>/dev/null || true
rm -rf "$HOME/.opencode-proot" 2>/dev/null || true

if command -v proot-distro >/dev/null 2>&1; then
    echo -e "\n${YELLOW}Do you also want to remove the Ubuntu proot rootfs? This frees ~400MB+ (proot-distro remove ubuntu) [y/N]: ${NC}"
    read -r -t 10 remove_rootfs || remove_rootfs="n"
    case "$remove_rootfs" in
        [yY][eE][sS]|[yY])
            echo "[*] Removing Ubuntu proot rootfs..."
            proot-distro remove ubuntu 2>/dev/null || true
            echo -e "${GREEN}[+] Ubuntu proot rootfs removed.${NC}"
            ;;
        *)
            echo "[*] Preserving Ubuntu proot rootfs (proot-distro remove ubuntu to delete it later)."
            ;;
    esac
else
    echo -e "\n[*] proot-distro not found; no Ubuntu rootfs to remove."
fi

# ~/.config/opencode is shared with the native OpenCode installation (it holds
# service.json, cli.json, and the real opencode.jsonc). Never delete it here.
echo "[*] Preserving ~/.config/opencode (shared with native OpenCode; edit it by hand if you want the proxy provider removed)."
rm -rf "$HOME/.config/openrouter-bridge" 2>/dev/null || true

echo -e "\n${GREEN}${BOLD}[✓] Uninstallation complete! OpenCode has been removed cleanly.${NC}"
