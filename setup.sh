#!/bin/bash
# Set up Genshin Impact (Epic Games version) on Linux the way this repo describes:
#   1. Heroic Games Launcher (.deb from its GitHub releases), if it isn't installed
#   2. dwproton (checksum-verified) into Heroic's Proton folder
#   3. NTSync kernel module, loaded now and at every boot
#   4. Cinnamon: fullscreen games bypass the compositor; bigger NVIDIA shader cache
#   5. the Genshin entry in Heroic's per-game settings: dwproton + the environment variables
#      (only once the game is installed in Heroic, so run this again after installing it)
#   6. a "Genshin Impact" menu entry that starts it through scripts/genshin-launch.sh (.deb Heroic)
#
#   ./setup.sh                 do everything (asks for your password for steps 1 and 3)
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

# --- 5. Heroic's settings for Genshin ------------------------------------------------------
games_config=$HEROIC_CONFIG/GamesConfig/$APP_NAME.json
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
        "WINE_DISABLE_VULKAN_OPWR": "1", "PROTON_USE_XALIA": "0"}
env = [e for e in game.get("enviromentOptions", []) if e.get("key") not in want]
env += [{"key": k, "value": v} for k, v in want.items()]
game["enviromentOptions"] = env  # (sic: Heroic's own spelling)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
PY
    say "Heroic: Genshin set to $version with the environment variables (old settings: $games_config.bak)"
    [[ -e /proc/driver/nvidia/version ]] && command -v prime-select >/dev/null &&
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
apps=${XDG_DATA_HOME:-$HOME/.local/share}/applications
if [[ "$(heroic_bin)" == /opt/Heroic/heroic ]]; then
    mkdir -p "$apps"
    cat > "$apps/genshin-impact-heroic.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Genshin Impact
Comment=Start Genshin Impact through Heroic (waits until Heroic is online)
Exec="$REPO/scripts/genshin-launch.sh"
Icon=heroic
Terminal=false
Categories=Game;
EOF
    say "Menu entry: Genshin Impact (starts it through scripts/genshin-launch.sh)"
fi

echo
say "Done. Check your connection with: scripts/check-dispatch-latency.sh"
