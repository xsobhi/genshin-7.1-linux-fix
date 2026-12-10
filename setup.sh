#!/bin/bash
# Set up Genshin Impact (Epic Games version) on Linux the way this repo describes:
#   1. Heroic Games Launcher (.deb from its GitHub releases), if it isn't installed
#   2. dwproton (checksum-verified) into Heroic's Proton folder
#   3. NTSync kernel module, loaded now and at every boot
#   4. Cinnamon: fullscreen games bypass the compositor; bigger NVIDIA shader cache;
#      zram compressed swap + swappiness (keeps the game out of disk swap); earlier background reclaim and
#      MemoryLow for the game's cgroup (keeps the game's own memory out of swap); "performance" power profile
#   5. the Genshin entry in Heroic's per-game settings: dwproton + the environment variables
#      (only once the game is installed in Heroic, so run this again after installing it)
#   6. "Genshin Impact" in the menu and on the desktop, with the game's icon, starting it through
#      scripts/genshin-launch.sh (.deb Heroic)
#
#   ./setup.sh                 do everything (asks for your password for steps 1, 3 and 4)
#   DWPROTON_VERSION=dwproton-11.0-13 ./setup.sh   use a specific dwproton release
# Safe to run again: finished steps are skipped.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
REPO=$PWD

APP_NAME=41869934302e4b8cafac2d3c0e7c293d          # Genshin Impact, Epic Games Store
HEROIC_CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}/heroic
PROTON_DIR=$HEROIC_CONFIG/tools/proton
DWPROTON_API=https://dawn.wine/api/v1/repos/dawn-winery/dwproton/releases
HEROIC_API=https://api.github.com/repos/Heroic-Games-Launcher/HeroicGamesLauncher/releases/latest

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

[[ $(uname -m) == x86_64 ]] || die "x86_64 Linux is required"
for c in curl python3 tar sha512sum; do command -v "$c" >/dev/null || die "$c is needed: sudo apt install $c"; done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# --- 1. Heroic ------------------------------------------------------------------------
heroic_bin() {
    if [[ -x /opt/Heroic/heroic ]]; then echo /opt/Heroic/heroic
    elif command -v flatpak >/dev/null && flatpak info com.heroicgameslauncher.hgl >/dev/null 2>&1; then echo flatpak
    fi
}
if [[ -z "$(heroic_bin)" ]]; then
    command -v apt-get >/dev/null || die "Install Heroic first (https://heroicgameslauncher.com), then run this again"
    say "Installing Heroic Games Launcher"
    url=$(curl -fsSL "$HEROIC_API" | python3 -c '
import json, sys
for a in json.load(sys.stdin)["assets"]:
    if a["name"].endswith("-linux-amd64.deb"):
        print(a["browser_download_url"]); break')
    [[ -n "$url" ]] || die "could not find Heroic's .deb on its releases page"
    curl -fL --retry 3 --progress-bar -o "$tmp/heroic.deb" "$url"
    sudo apt-get install -y "$tmp/heroic.deb"
else
    say "Heroic: installed ($(heroic_bin))"
fi
if [[ "$(heroic_bin)" == flatpak ]]; then
    PROTON_DIR=$HOME/.var/app/com.heroicgameslauncher.hgl/config/heroic/tools/proton
    HEROIC_CONFIG=$HOME/.var/app/com.heroicgameslauncher.hgl/config/heroic
fi

# --- 2. dwproton ----------------------------------------------------------------------
release=$(curl -fsSL "$DWPROTON_API?limit=20") || die "could not reach dawn.wine for dwproton"
version=${DWPROTON_VERSION:-$(python3 -c 'import json, sys; print(json.load(sys.stdin)[0]["tag_name"])' <<<"$release")}
DWPROTON=$PROTON_DIR/$version-x86_64
if [[ -x "$DWPROTON/proton" ]]; then
    say "dwproton: $version already in $PROTON_DIR"
else
    say "Downloading $version (~340 MB)"
    read -r tar_url sum_url < <(python3 -c '
import json, sys
want = sys.argv[1]
for r in json.load(sys.stdin):
    if r["tag_name"] == want:
        urls = {a["name"]: a["browser_download_url"] for a in r["assets"]}
        print(urls[want + "-x86_64.tar.xz"], urls[want + "-x86_64.sha512sum"]); break
' "$version" <<<"$release") || true
    [[ -n "${tar_url:-}" ]] || die "dwproton release $version not found"
    curl -fL --retry 3 --progress-bar -o "$tmp/$version-x86_64.tar.xz" "$tar_url"
    curl -fsSL -o "$tmp/sum" "$sum_url"
    (cd "$tmp" && grep -- "$version-x86_64.tar.xz" sum | sha512sum -c --quiet) || die "dwproton checksum mismatch"
    mkdir -p "$PROTON_DIR"
    tar -xJf "$tmp/$version-x86_64.tar.xz" -C "$PROTON_DIR"
    [[ -x "$DWPROTON/proton" ]] || die "unexpected dwproton archive layout"
fi

# --- 3. NTSync --------------------------------------------------------------------------
if [[ -e /dev/ntsync ]] && [[ -f /etc/modules-load.d/ntsync.conf ]]; then
    say "NTSync: on"
elif modinfo ntsync >/dev/null 2>&1; then
    say "Turning on NTSync (now and at every boot)"
    sudo modprobe ntsync
    echo ntsync | sudo tee /etc/modules-load.d/ntsync.conf >/dev/null
else
    warn "this kernel has no ntsync module (needs Linux 6.14+): the game will use fsync and run slower"
fi

# --- 4. desktop tweaks -------------------------------------------------------------------
if gsettings list-keys org.cinnamon.muffin 2>/dev/null | grep -qx unredirect-fullscreen-windows; then
    gsettings set org.cinnamon.muffin unredirect-fullscreen-windows true
    say "Cinnamon: fullscreen games bypass the compositor"
fi
envd=${XDG_CONFIG_HOME:-$HOME/.config}/environment.d
if [[ ! -f "$envd/nvidia-shader-cache.conf" ]]; then
    mkdir -p "$envd"
    printf '__GL_SHADER_DISK_CACHE_SIZE=10737418240\n__GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1\n' \
        > "$envd/nvidia-shader-cache.conf"
    say "NVIDIA shader cache: 10 GB (from your next login)"
fi
# Swap: Linux's default (swappiness 60, disk swap) swapped the game's own memory out to disk to keep page
# cache for the asset files it streams; reading it back makes the game hitch. Like Windows' memory
# compression, a zram device (compressed swap in RAM) takes idle app memory (Discord, browser) first and reads
# back in microseconds. Without zram the baseline is swappiness 10; the zram service raises it to 100 while up.
if [[ ! -f /etc/sysctl.d/99-genshin-swappiness.conf ]]; then
    echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-genshin-swappiness.conf >/dev/null
    sudo sysctl -q -w vm.swappiness=10
    say "vm.swappiness: 10 (baseline, now and at every boot)"
fi
# kswapd starts reclaiming at 2 % free memory instead of 0.1 %, so the game's threads don't have to stop and
# reclaim memory themselves (direct reclaim) when it streams a new area
if [[ ! -f /etc/sysctl.d/99-genshin-reclaim.conf ]]; then
    echo 'vm.watermark_scale_factor=200' | sudo tee /etc/sysctl.d/99-genshin-reclaim.conf >/dev/null
    sudo sysctl -q -w vm.watermark_scale_factor=200
    say "vm.watermark_scale_factor: 200 (background reclaim starts earlier, now and at every boot)"
fi
# memory.low on the game's cgroup (set by genshin-tuning below) only counts if every parent cgroup has at least
# that much protection too; they all default to 0. Half of RAM or RAM minus 5 GB, whichever is more (the game
# grew to ~7.5 GB with its cached asset files on a 16 GB laptop).
mem_low=$(awk '/MemTotal/{t=$2/1048576; h=t/2; r=t-5; print int(h > r ? h : r) "G"}' /proc/meminfo)
memlow_conf() { printf '# Genshin: let the game cgroup'"'"'s memory.low take effect (genshin-7.1-linux-fix)\n[%s]\nMemoryLow=%s\n' "$1" "$mem_low"; }
if ! grep -qs "MemoryLow=$mem_low" /etc/systemd/system/user@.service.d/50-genshin-memory.conf; then
    for unit in user.slice:Slice user-.slice:Slice user@.service:Service; do
        sudo mkdir -p "/etc/systemd/system/${unit%%:*}.d"
        memlow_conf "${unit##*:}" | sudo tee "/etc/systemd/system/${unit%%:*}.d/50-genshin-memory.conf" >/dev/null
    done
    sudo systemctl daemon-reload
    sudo systemctl set-property --runtime user.slice MemoryLow="$mem_low"
    sudo systemctl set-property --runtime "user-$(id -u).slice" MemoryLow="$mem_low"
    sudo systemctl set-property --runtime "user@$(id -u).service" MemoryLow="$mem_low"
    say "Memory protection for the game's cgroup: $mem_low (system part)"
fi
user_units=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
if ! grep -qs "MemoryLow=$mem_low" "$user_units/app.slice.d/50-genshin-memory.conf"; then
    mkdir -p "$user_units/app.slice.d"
    memlow_conf Slice > "$user_units/app.slice.d/50-genshin-memory.conf"
    systemctl --user daemon-reload
    systemctl --user set-property --runtime app.slice MemoryLow="$mem_low"
    say "Memory protection for the game's cgroup: $mem_low (user part)"
fi
# While the game runs: CPU turbo capped (stops the 100 °C boost/throttle cycle) and MemoryLow on the game's cgroup,
# whichever way it was started. Settings: /etc/default/genshin-tuning
if ! cmp -s system/genshin-tuning.sh /usr/local/sbin/genshin-tuning ||
    ! cmp -s system/genshin-tuning.service /etc/systemd/system/genshin-tuning.service; then
    sudo install -m755 system/genshin-tuning.sh /usr/local/sbin/genshin-tuning
    sudo install -m644 system/genshin-tuning.service /etc/systemd/system/genshin-tuning.service
    sudo systemctl daemon-reload
    sudo systemctl enable genshin-tuning.service
    sudo systemctl restart genshin-tuning.service
    say "genshin-tuning: CPU capped at 80 % and the game's memory protected while it runs"
fi
if modinfo zram >/dev/null 2>&1 && ! cmp -s system/zram-swap.service /etc/systemd/system/zram-swap.service; then
    sudo install -m644 system/zram-swap.service /etc/systemd/system/zram-swap.service
    sudo systemctl daemon-reload
    sudo systemctl enable --now zram-swap.service
    say "zram: 8 GB compressed swap in RAM, used before disk swap (now and at every boot)"
fi
# "balanced" lets idle cores drop to 400 MHz and keeps the CPU's energy preference low (power-profiles-daemon
# remembers the choice across reboots; undo with: powerprofilesctl set balanced)
if command -v powerprofilesctl >/dev/null && [[ "$(powerprofilesctl get 2>/dev/null)" != performance ]]; then
    powerprofilesctl set performance 2>/dev/null && say "Power profile: performance"
fi

# --- 5. Heroic's settings for Genshin ------------------------------------------------------
games_config=$HEROIC_CONFIG/GamesConfig/$APP_NAME.json
installed=$HEROIC_CONFIG/legendaryConfig/legendary/installed.json
if [[ ! -f "$games_config" ]] && grep -qs "\"$APP_NAME\"" "$installed"; then
    # installed (or imported) in Heroic, but its settings were never opened: start from Heroic's defaults
    mkdir -p "$(dirname "$games_config")"
    python3 - "$games_config" "$HEROIC_CONFIG/config.json" "$APP_NAME" <<'PY'
import json, os, sys
path, heroic_config, app = sys.argv[1:]
try:
    defaults = json.load(open(heroic_config)).get("defaultSettings", {})
except (OSError, ValueError):
    defaults = {}
prefixes = defaults.get("defaultWinePrefix") or os.path.expanduser("~/Games/Heroic/Prefixes")
game = {k: v for k, v in defaults.items() if k not in ("defaultInstallPath", "defaultWinePrefix", "defaultSteamPath")}
game["winePrefix"] = os.path.join(prefixes, "Genshin Impact")
json.dump({app: game, "version": "v0", "explicit": True}, open(path, "w"), indent=2)
PY
fi
if [[ -f "$games_config" ]]; then
    cp "$games_config" "$games_config.bak"
    python3 - "$games_config" "$DWPROTON/proton" "$version" <<'PY'
import json, sys
path, proton, version = sys.argv[1:]
with open(path) as f:
    cfg = json.load(f)
app = next(k for k in cfg if k != "version")
game = cfg[app]
game["wineVersion"] = {"bin": proton, "name": f"Proton - {version}-x86_64", "type": "proton"}
game.update({"disableUMU": False, "autoInstallDxvk": True, "autoInstallVkd3d": True,
             "enableEsync": True, "enableFsync": True})
want = {"WINE_ENABLE_TIMEOUT_FIX": "1", "UMU_USE_STEAM": "1",
        "WINE_DISABLE_VULKAN_OPWR": "1", "PROTON_USE_XALIA": "0",
        # environment.d isn't read by every desktop session (not by Cinnamon on LightDM), so set them here too
        "__GL_SHADER_DISK_CACHE_SIZE": "10737418240", "__GL_SHADER_DISK_CACHE_SKIP_CLEANUP": "1"}
env = [e for e in game.get("enviromentOptions", []) if e.get("key") not in want]
env += [{"key": k, "value": v} for k, v in want.items()]
game["enviromentOptions"] = env  # (sic: Heroic's own spelling)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
PY
    say "Heroic: Genshin set to $version with the environment variables (old settings: $games_config.bak)"
    command -v prime-select >/dev/null &&
        [[ "$(prime-select query)" == on-demand ]] &&
        python3 - "$games_config" <<'PY'
import json, sys
path = sys.argv[1]
cfg = json.load(open(path))
cfg[next(k for k in cfg if k != "version")]["nvidiaPrime"] = True  # hybrid mode: run on the NVIDIA GPU
json.dump(cfg, open(path, "w"), indent=2)
PY
else
    warn "Genshin isn't installed in Heroic yet. Open Heroic, sign in to Epic, install Genshin Impact,"
    warn "then run ./setup.sh again to apply its settings."
fi

# --- 6. menu entry ---------------------------------------------------------------------------
data=${XDG_DATA_HOME:-$HOME/.local/share}
icon=heroic
# the game's own icon, taken from GenshinImpact.exe (needs icoutils)
install_path=$(python3 -c '
import json, sys
try: print(json.load(open(sys.argv[1]))[sys.argv[2]]["install_path"])
except Exception: pass' "$installed" "$APP_NAME")
exe="$install_path/games/Genshin Impact game/GenshinImpact.exe"
if [[ -n "$install_path" && -f "$exe" ]]; then
    command -v wrestool >/dev/null || { command -v apt-get >/dev/null && sudo apt-get install -y -qq icoutils >/dev/null; } || true
    if command -v wrestool >/dev/null && wrestool -x -t 14 "$exe" -o "$tmp" 2>/dev/null &&
        icotool -x -o "$tmp" "$tmp"/*.ico 2>/dev/null; then
        for size in 48 64 128 256; do
            for png in "$tmp"/*_${size}x${size}x32.png; do
                [[ -f "$png" ]] && install -Dm644 "$png" "$data/icons/hicolor/${size}x${size}/apps/genshin-impact.png"
            done
        done
        [[ -f "$data/icons/hicolor/256x256/apps/genshin-impact.png" ]] && icon=genshin-impact
        gtk-update-icon-cache -q "$data/icons/hicolor" 2>/dev/null || true
    fi
fi
if [[ "$(heroic_bin)" == /opt/Heroic/heroic ]]; then
    mkdir -p "$data/applications"
    entry=$data/applications/genshin-impact-heroic.desktop
    cat > "$entry" <<EOF
[Desktop Entry]
Type=Application
Name=Genshin Impact
Comment=Start Genshin Impact through Heroic (waits until Heroic is online)
Exec="$REPO/scripts/genshin-launch.sh"
Icon=$icon
Terminal=false
Categories=Game;
EOF
    say "Menu entry: Genshin Impact (starts it through scripts/genshin-launch.sh)"
    desktop=$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")
    if [[ -d "$desktop" ]]; then
        install -m 755 "$entry" "$desktop/genshin-impact.desktop"
        gio set "$desktop/genshin-impact.desktop" metadata::trusted true 2>/dev/null || true
        say "Desktop shortcut: $desktop/genshin-impact.desktop"
    fi
fi

echo
say "Done. Check your connection with: scripts/check-dispatch-latency.sh"
