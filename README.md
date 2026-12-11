# Genshin Impact 7.1 on Linux (Epic / Heroic) — why it crashes and how we got it running

Genshin Impact **7.1.0** (Epic Games version, launched through **Heroic** + Proton) closed about 2 seconds
after pressing *Start Game*, with no window. This repo documents how we diagnosed it, what did **not**
work, and the setup that finally runs it — plus a few performance fixes.

> ⚠️ **Read the risk section before copying anything.** The working setup uses a Wine patch that
> changes a network timeout value inside the running game's memory. Many Linux/macOS players use it,
> and we found no ban reports, but HoYoverse does not support Linux and we cannot promise it is safe.

Tested on: Linux Mint 22.3 (Cinnamon, X11), kernel 7.0, MSI Katana 15 (i7-13620H + RTX 4060 Laptop,
NVIDIA 595 open driver, PRIME on-demand), Heroic 2.22.3, game 7.1.0 (Epic channel, `cps=pcseaepic`).

## Quick setup (step by step)

This runs through **Heroic Games Launcher** (Epic version of the game) with **dwproton**. It does *not* use
Steam, Steam's Proton, or the After Effects Wine from [after-effects-linux](https://github.com/xsobhi/after-effects-linux).

1. **NVIDIA driver** (NVIDIA laptops/PCs): a fresh Linux Mint uses `nouveau`, which can't run the game well.
   Open **Driver Manager**, pick the recommended `nvidia-driver-…-open`, and restart. Check with `nvidia-smi`.
2. **Get this repo and run the setup script:**
   ```sh
   git clone https://github.com/xsobhi/genshin-7.1-linux-fix.git
   cd genshin-7.1-linux-fix
   ./setup.sh
   ```
   It installs Heroic (if missing), downloads the latest dwproton into Heroic's Proton folder (checksum
   verified), turns on NTSync, sets the Cinnamon, NVIDIA shader-cache, zram swap, memory and power-profile tweaks, and installs
   `genshin-tuning.service` (CPU turbo cap and memory protection while the game runs). It asks for your
   password once (Heroic, NTSync and zram).
   Use a specific dwproton with `DWPROTON_VERSION=dwproton-11.0-13 ./setup.sh`.
3. **Open Heroic**, sign in to your **Epic Games** account (*Log in* → Epic Games), find **Genshin Impact** in
   the library (claim it free on the Epic store first if it isn't there) and **Install** it. Pick
   *dwproton* as the Wine version if Heroic asks. The download is large (~100 GB with all voice packs).
   **Already installed from Windows** (e.g. on an NTFS games drive)? Don't add it with *Add Game*: a manual
   entry starts `launcher_epic.exe` without your Epic login, so HoYoPlay hangs. Use the game's page in the
   Epic library → **Import Game** and pick the `GenshinImpact` folder (the one with `launcher_epic.exe`);
   nothing is downloaded again. Make the drive mount at boot first (see
   [Game on a second disk](#game-on-a-second-disk-game-is-not-available); for NTFS use `ntfs-3g` and add
   `uid=1000,gid=1000,windows_names` to the options).
4. **Run `./setup.sh` again** once the game is installed: now it writes Genshin's Heroic settings
   (dwproton, the environment variables in the table below, its own Wine prefix, the NVIDIA GPU on hybrid
   laptops) and puts **Genshin Impact** in the menu and on the desktop with the game's icon. Your old settings
   are kept as `.bak`.
5. **Start the game** from the **Genshin Impact** desktop icon or menu entry (it waits until Heroic is online, see
   [the launch race](#heroic-launch-race-hoyoplay-never-opens)). HoYoPlay opens; press *Start Game*.
6. **Still closing after ~2 s?** Run `scripts/check-dispatch-latency.sh`, then check
   `games/Genshin Impact game/driverError.log` and the sections below.

Doing it by hand instead: install Heroic, extract dwproton into `~/.config/heroic/tools/proton/`, select it in
Heroic → Genshin → **Settings → Wine**, add the four variables under **Settings → Advanced → Environment
Variables**, and follow [Performance fixes](#performance-fixes-lag-map-tiles-not-loading-fps-drops).

### Checking the settings

- Heroic → Genshin → Settings → **Wine**: Wine version is `Proton - dwproton-…`.
- Settings → **Advanced → Environment Variables**: `WINE_ENABLE_TIMEOUT_FIX=1`, `UMU_USE_STEAM=1`,
  `WINE_DISABLE_VULKAN_OPWR=1`, `PROTON_USE_XALIA=0`.
- Settings → **Other**: *Use Dedicated Graphics Card* on (hybrid laptops in *on-demand* mode).
- `ls /dev/ntsync` exists.

### Common problems

| Problem | Fix |
|---|---|
| Game closes ~2 s after *Start Game*, `driverError.log`: `initDriver Failed: Error [4,1114,0]` | The environment variables aren't applied, or the Wine version isn't dwproton: see *Checking the settings* |
| `Error [4,643,0]` | `UMU_USE_STEAM=1` missing or UMU disabled in Heroic (`disableUMU` must be off) |
| HoYoPlay never opens | Started from a `heroic://` link before Heroic was online: use the menu entry / `scripts/genshin-launch.sh` |
| "Game is not available" in Heroic | The game's folder (e.g. a second disk) isn't mounted: see [Game on a second disk](#game-on-a-second-disk-game-is-not-available) |
| Low FPS, map tiles load slowly | NTSync not on (`ls /dev/ntsync`), the game running on the Intel GPU, or battery power-saving: plug in |
| Short random freezes while exploring | The game is being swapped out to disk: zram, see [Performance fixes](#performance-fixes-lag-map-tiles-not-loading-fps-drops) |
| FPS drops when entering new areas | The game's own memory is swapped out: `MemoryLow` (`setup.sh`, item 7 of [Performance fixes](#performance-fixes-lag-map-tiles-not-loading-fps-drops)); first-time shader compiles go away on the second visit |

---

## Symptom

- HoYoPlay opens fine; after *Start Game* the game process lives ~2 s, then exits.
- `games/Genshin Impact game/driverError.log`:
  ```
  initDriver Failed: Error [4,1114,0].
  ```
- Wine/Proton log:
  ```
  err:module:import_dll Library WDFLDR.SYS (which is needed by L"C:\\windows\\system32\\HoYoKProtect.sys") not found
  err:ntoskrnl:ZwLoadDriver failed to create driver L"\\Registry\\Machine\\System\\CurrentControlSet\\Services\\HoYoProtect": c0000142
  ```

`HoYoKProtect.sys` is HoYoverse's Windows **kernel** anti-cheat driver. It can never load under Wine.
But the game normally does **not** try to load it on Linux — so the real question is *why it tried*.

## Root cause (measured, not guessed)

At startup the game uses its **own built-in libcurl 7.51** (not WinHTTP) to fetch a security
configuration from `dispatchosglobal.yuanshen.com`, with a **~1 second total timeout**.

- If the config arrives in time **and** the game runs under Steam's `steam.exe` environment, it
  follows HoYoverse's server-side config and runs **without** the kernel driver (this is why it works
  for many Linux players).
- If the request fails for **any** reason — timeout **or** no network at all — 7.1 falls back to loading
  the kernel driver → impossible under Wine → the game exits.

That dispatch host sits behind Cloudflare Spectrum, only speaks **TLS 1.2**, and forwards to a distant
origin (~300 ms per round trip from our location). The exchange needs 4 sequential round trips:

| Event (passive `tcpdump` on the host) | Time |
|---|---|
| TCP connect to Cloudflare edge | +15 ms |
| TLS ServerHello (origin reached) | +0.60 s |
| TLS finished, HTTP request sent | +0.93 s |
| **Game hangs up the connection itself** | **+0.99 s** |
| Server reply arrives (too late) | +1.24 s |
| `driverError.log` written | +1.42 s |

`curl` measurement, repeated: TLS done ≈ 0.95 s, full reply ≈ **1.25 s** — always over the limit.
Regional game servers were fast (EU 0.13 s, US 0.25 s, Asia 0.63 s); only this global dispatch is slow.

On **Windows** the exact same timeout happens too — but there the fallback (loading the kernel driver)
simply succeeds, so nobody notices. That's why "it works on Windows" and fails on Linux with the same
internet connection.

Check your own latency with [`scripts/check-dispatch-latency.sh`](scripts/check-dispatch-latency.sh).
If the total is comfortably under ~0.9 s, you probably don't need the timeout fix at all.

## What did NOT work

| Attempt | Result |
|---|---|
| Stock Proton 10 | timeout → driver → crash `[4,1114,0]` |
| Different DNS resolvers (1.1.1.1, 8.8.8.8, 9.9.9.9) | all return the same Cloudflare IP |
| VPN in Singapore (math) | direct RTT ~272 ms → 4 × 272 ms ≈ 1.09 s, still over the limit |
| Start the game offline, reconnect later | **fails on 7.1** — the driver is loaded on *any* config failure |
| Spritz-Wine with `WINE_ENABLE_TIMEOUT_FIX=1` (plain Wine) | config now arrives, but no `steam.exe` environment for the game → crash `[4,643,0]` |
| "Giving the anti-cheat a kernel" (WDF stubs) | not possible under Wine; faking it is the riskiest option and reportedly fails anyway |

## The setup that works

**Runner:** [dwproton](https://dawn.wine/dawn-winery/dwproton) (a Proton fork for these games; first tested with
`dwproton-11.0-13`, `11.0-17` still contains the same patches; verify the `.sha512sum` from the release page,
`setup.sh` does). It contains the `ws2_32` timeout patch and runs
the game inside the Proton/Steam environment.

**Environment variables** (Heroic → Genshin → Settings → Advanced → Environment Variables):

| Variable | Why |
|---|---|
| `WINE_ENABLE_TIMEOUT_FIX=1` | raises the game's libcurl timeout so the real config from HoYoverse arrives |
| `UMU_USE_STEAM=1` | run through `steam.exe` — the anti-cheat's Linux path needs it |
| `WINE_DISABLE_VULKAN_OPWR=1` | part of dwproton's own Genshin fix |
| `PROTON_USE_XALIA=0` | optional: disables Proton's accessibility helper (wasted ~10 % CPU in-game) |

Why set them manually: dwproton applies its Genshin fix (`umu-genshin`: `UMU_USE_STEAM=1`,
`WINE_DISABLE_VULKAN_OPWR=1`) only when it launches `GenshinImpact.exe` directly. The **Epic** version is
launched as `launcher_epic.exe` with UMU id `umu-7d690c122fde4c60bed85405f343ad10`, so the fix is **not**
applied automatically.

Example per-game Heroic config: [`heroic/GamesConfig-example.json`](heroic/GamesConfig-example.json)
(Epic app id `41869934302e4b8cafac2d3c0e7c293d`).

### Heroic launch race (HoYoPlay never opens)

If you launch through a `heroic://launch?...` link (desktop shortcut) **while Heroic is not running**,
Heroic may process the launch before its connectivity check finishes (`Epic is Offline right now`).
`launcher_epic.exe` then gets an **empty** `-AUTH_PASSWORD=` and waits forever — HoYoPlay never appears.
Fix: start Heroic first, wait for `Connectivity: online` in `heroic.log`, then launch.
[`scripts/genshin-launch.sh`](scripts/genshin-launch.sh) does exactly that. It waits for Heroic's *new*
log file (so an "online" line from the last session can't fire too early) and ignores repeat clicks
while a launch is already in progress. Point a desktop shortcut's `Exec=` at it.

### Game on a second disk ("game is not available")

Heroic shows *not available* if the install folder is missing, e.g. a games partition that didn't mount
at boot. The `winePrefix` / install paths in the config are just wherever you installed (Heroic's
default is `~/Games/Heroic`). For a separate partition, mount it on first access so a slow disk can
never be skipped at boot, e.g. in `/etc/fstab`:
```
UUID=<your-uuid>  /mnt/games  ext4  defaults,noatime,nofail,x-systemd.automount,x-systemd.device-timeout=30s  0  2
```
Also make sure no custom early-boot service is ordered `After=local-fs.target` *and*
`Before=systemd-udev-trigger.service`: that deadlocks boot for 90 s and every non-root disk gets skipped.

## Performance fixes (lag, map tiles not loading, FPS drops)

1. **NTSync** — Genshin does huge amounts of thread synchronisation. Without NTSync, Wine fell back to
   fsync, the game used ~3 CPU cores and the map loaded only a small square around the player.
   ```sh
   sudo modprobe ntsync
   echo ntsync | sudo tee /etc/modules-load.d/ntsync.conf
   ```
   dwproton's wineserver uses `/dev/ntsync` automatically when it exists (opt-out: `PROTON_NO_NTSYNC`).
2. **Don't composite fullscreen games (Cinnamon):**
   `gsettings set org.cinnamon.muffin unredirect-fullscreen-windows true`
3. **Bigger NVIDIA shader cache** (`~/.config/environment.d/nvidia-shader-cache.conf`):
   ```
   __GL_SHADER_DISK_CACHE_SIZE=10737418240
   __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
   ```
   Not every session reads `environment.d` (Cinnamon on LightDM doesn't: the variables never reached the game),
   so `setup.sh` also adds both to Genshin's Heroic environment variables. Shader compiles still cause a few
   hitches the first time you see a new area or effect (DXVK's shader threads jumped to 35–58 % CPU in those
   bursts); the compiled shaders are cached in `~/.cache/nvidia/GLCache`, so a second visit is smooth.
4. **CPU thermals** — remaining FPS dips on this laptop were the CPU sitting at 90–95 °C and throttling
   (GPU only ~35 % busy). Max fans (MSI Cooler Boost via the `msi-ec` driver) raised average CPU clocks ~8 %.
5. **Swap hitches — zram** — short random freezes while exploring. With the default swappiness (60) and
   16 GB RAM, Linux swapped ~2.8 GB out **to disk** during 6 minutes of play (bursts of 100–380 MB/s),
   ~950 MB of it the game's own memory, even with ~5 GB "available": the kernel preferred keeping page cache
   for the asset files the game streams. Reading those pages back from disk stalls the game. Windows
   compresses idle memory in RAM first (memory compression), so it's smooth there with Discord and a browser open.
   The Linux equivalent is **zram**: [`system/zram-swap.service`](system/zram-swap.service) (installed by
   `setup.sh`) makes an 8 GB zstd-compressed swap in RAM with higher priority than the disk swap, and sets
   `vm.swappiness=100`, `vm.page-cluster=0` while it's up (zram reads back in microseconds, so idle apps go
   there instead of the game's cache being dropped). The disk swap stays as overflow; without zram the
   baseline is `vm.swappiness=10` (`/etc/sysctl.d/99-genshin-swappiness.conf`).
   ```sh
   sudo install -m644 system/zram-swap.service /etc/systemd/system/
   sudo systemctl enable --now zram-swap.service
   swapon --show   # /dev/zram0 with PRIO 100
   ```
6. **Performance power profile** — on `balanced` (MSI "comfort" mode) idle cores fall to 400 MHz and the CPU's
   energy preference is `balance_performance`. `powerprofilesctl set performance` (kept across reboots; the
   launch script also sets it, skip with `GENSHIN_KEEP_POWER_PROFILE=1`). Watch temperatures: the CPU already
   reaches ~93 °C here, so Cooler Boost (`echo on | sudo tee /sys/devices/platform/msi-ec/cooler_boost`) is
   worth it if you don't mind the fan noise.
7. **FPS drops in new areas — keep the game's memory out of swap.** zram (5.) made swapping cheap, but with
   `vm.swappiness=100` the kernel swapped the *game's own* memory too: 1.2 GB of it was in zram after 6 minutes,
   while ~4.7 GB stayed "available". Entering a new area, the game had to fault that back in while loading the
   new assets, and its threads stopped to reclaim memory themselves (direct reclaim). Seconds with a stutter had
   12x the swap-ins and 25x the direct reclaim of smooth seconds; shader compiles explained only a few bursts.
   Two fixes, both in `setup.sh`:
   - **`MemoryLow` on the game's cgroup**: the kernel reclaims from everything else (browser, Discord, caches)
     before touching the game's memory, file cache included. `genshin-tuning.service` (item 11) sets it on the
     game's cgroup whenever the game starts, however it was started. The kernel caps a cgroup's protection at its
     parents' protection and those default to 0, so the first attempt did **nothing**; the service also gives
     every parent (`app.slice`, `user@<uid>.service`, `user-<uid>.slice`, `user.slice`) the same `MemoryLow`,
     **only while the game runs**. (Permanent protection on the parents, as an earlier version did with drop-ins,
     goes to whatever else runs in them when the game doesn't: the browser and Discord stayed in RAM while After
     Effects, in the desktop session's cgroup, had 5 GB swapped out.) Size: half of RAM or RAM minus 5 GB,
     whichever is more (10 GB on 16 GB; the game grew to ~7.5 GB with its cached asset files, past a first 7 GB
     limit). Check that it works:
     `grep low /sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/app.slice/app-heroic-*.scope/memory.events`
     counts the times reclaim skipped the game.
   - **`vm.watermark_scale_factor=200`** (`/etc/sysctl.d/99-genshin-reclaim.conf`): background reclaim (kswapd)
     starts at 2 % free instead of 0.1 %, so the game's threads rarely have to do it themselves.

   Measured over ~7 minutes each, same machine, normal exploring (not an identical route):

   | | before | after |
   | --- | --- | --- |
   | stutters (frame > 2x median) | 35 / min | 10.5 / min |
   | freezes > 100 ms | 9.1 / min | 2.1 / min |
   | 1 % low / 0.1 % low | 11.5 / 3.5 fps | 25.3 / 7.6 fps |
   | 99th percentile frame | 31.7 ms | 21.3 ms |

   The "after" run still paid for memory swapped out before the fix, so a fresh start does better.
8. **Fractional scaling (Cinnamon, X11).** At 125 % Cinnamon draws the whole screen at 3072x1728 and shrinks it
   to the 1080p panel. Unlike Windows (where 125 % is only a DPI setting), a fullscreen game is part of that
   picture: the 1080p frame is stretched to 3072x1728 by Wine, copied from the NVIDIA to the Intel GPU at 2.5x the
   size and shrunk back. The game still says 1080p, but every frame is scaled twice (softer, more GPU work and
   latency). [`scripts/display-scale.sh`](scripts/display-scale.sh) switches to 100 % while the game runs and back
   when Genshin and its launcher have exited (the launch script does it; `GENSHIN_KEEP_SCALING=1` skips it). It
   doesn't save anything to `~/.config/cinnamon-monitors.xml`. Single monitor only.
9. **Game on an NTFS drive: use the kernel's `ntfs3` driver** instead of ntfs-3g (FUSE, one userspace process).
   Same speed for one reader, but with 8 parallel readers (how the game streams assets) on the same NVMe:
   ntfs3 601 MB/s vs ntfs-3g 256 MB/s. Three things to get right, all learned the hard way:
   - **Loading it.** Linux Mint blacklists ntfs3 (`/usr/lib/modprobe.d/mint-blacklist-ntfs3.conf`), and
     `/etc/modules-load.d` honours the blacklist (`Module 'ntfs3' is deny-listed`: the drive didn't mount after a
     reboot), but `modprobe ntfs3` by name works. [`system/load-ntfs3.service`](system/load-ntfs3.service) does
     that at every boot: the file manager mounts drives through udisks and `mount`, not systemd, so loading it
     only before the systemd mount isn't enough. udisks (USB drives etc.) stays on ntfs-3g.
   - **Dirty volumes.** ntfs3 refuses an NTFS volume marked dirty, which ntfs-3g mounts. A crash or power loss
     while ntfs3 has it mounted is worse: the volume is left dirty *and* its `$Volume` record (MFT record 3) out
     of sync with `$MFTMirr`, which ntfs-3g refuses too ("`$MFTMirr does not match $MFT (record 3)`"); after one
     hard power-off the games drive mounted with neither. [`system/mount.ntfs3-fallback`](system/mount.ntfs3-fallback)
     is a `mount` helper for the fstab type `ntfs3-fallback`: ntfs3 first; if it refuses, ntfs-3g; if both refuse
     with that mirror mismatch, `ntfsfix -d` (syncs the mirror, clears the flag) and ntfs3 again. Every fallback
     and repair is logged: `journalctl -t ntfs3-fallback`. `ntfsfix -d` also empties the NTFS journal, so the
     helper never repairs a volume Windows left hibernated (Fast Startup); with Windows on the same machine,
     turn Fast Startup off, or set `NTFS3_FALLBACK_AUTOFIX=0` in `/etc/default/ntfs3-fallback`. Both cases were
     tested on an NTFS image put in those states.
   - **Mount it at boot**, not with `x-systemd.automount`: with automount, a click in the file manager made udisks
     and the automount race for the same directory ("Error mounting system-managed device").
   ```sh
   sudo install -m644 system/load-ntfs3.service /etc/systemd/system/
   sudo systemctl enable load-ntfs3.service
   sudo install -m755 system/mount.ntfs3-fallback /usr/sbin/
   printf '[defaults]\nntfs_drivers=ntfs\n' | sudo tee /etc/udisks2/mount_options.conf
   # /etc/fstab, games drive (type ntfs3-fallback, no x-systemd.automount), e.g.
   # UUID=...  /media/you/Games  ntfs3-fallback  defaults,uid=1000,gid=1000,windows_names,nofail,x-systemd.requires=load-ntfs3.service,x-systemd.device-timeout=30s  0  0
   sudo systemctl daemon-reload
   ```
   Use the UUID in fstab, not `/dev/nvme…`: the two NVMe drives here swap names between boots.
10. **Measure it yourself:** [`scripts/perf-monitor.sh`](scripts/perf-monitor.sh) `[seconds]` while playing prints
    FPS, 1 % / 0.1 % lows and stutters, and compares stutter seconds with smooth ones (CPU temperature and clock,
    throttling, page faults, disk reads, swap-ins). It doesn't touch the game: it times DXVK's `dxvk-submit`
    thread, which sleeps once per frame, from the kernel's scheduler events (needs `perf` and sudo).
11. **Cap the CPU's turbo while playing (the biggest single fix on this laptop).** Uncapped, the i7-13620H boosted
    to 4.7–4.9 GHz, reached 100 °C within moments and was throttled ~75 times a second (avg 88 °C); each clock drop
    was a stutter, even with no swapping. Capped at 80 % (`intel_pstate/max_perf_pct`, ~3.9 GHz max) it stayed at
    ~60 °C with no throttling. Same session, 5 minutes each:

    | | uncapped | capped at 80 % |
    | --- | --- | --- |
    | stutters (frame > 2x median) | 35 / min | 8.4 / min |
    | freezes > 100 ms | 44 | 2 |
    | 1 % low / 0.1 % low | 11.4 / 3.7 fps | 30.6 / 11.2 fps |
    | 99th percentile frame | 32.5 ms | 19.1 ms |
    | average | 60.1 fps | 61.3 fps |
    | CPU temperature | 87.9 °C | 59.6 °C |

    The GPU (~40 % busy) is never the limit at 60 FPS, so nothing is lost. [`system/genshin-tuning.sh`](system/genshin-tuning.sh)
    (installed by `setup.sh` as `genshin-tuning.service`) watches for `GenshinImpact.exe`, caps the CPU and sets the
    game's `MemoryLow` when it appears, and restores the CPU when it exits, whether the game was started from the
    desktop icon, Heroic or HoYoPlay. Settings in `/etc/default/genshin-tuning`: `GENSHIN_CPU_MAX_PERF=80`
    (100 = off), `GENSHIN_MEMORY_LOW=10G` (0 = off). Other cpufreq drivers (AMD) get the same cap through
    `scaling_max_freq`. Log: `journalctl -u genshin-tuning`.

Not fixed yet: the game's main thread waits in a loop of alertable sleeps (`SleepEx(…, TRUE)` → `NtDelayExecution`,
~50 % of the thread's time). Under Wine every alertable sleep is a wineserver round trip (NTSync doesn't cover it),
~100k a second: ~65 % of a core plus ~34 % in wineserver, where Windows spends almost nothing. It doesn't limit
FPS at 60, but it adds CPU heat. To try: let DXVK limit the frame rate (`DXVK_FRAME_RATE=60`) with a higher
in-game cap, so the game blocks in present instead of sleeping in that loop.

## Risk — please read

- `WINE_ENABLE_TIMEOUT_FIX` (patch `0009-HACK-ws2_32` from
  [Spritz-Wine](https://github.com/NelloKudo/spritz-wine)) walks the game's heap for libcurl's handle
  (magic `0xC0DEDBAD`) and overwrites its timeout fields. It changes only a network timeout and nothing
  is faked towards the anti-cheat — the game receives and follows HoYoverse's genuine config — but it
  **is** a modification of a protected game's memory.
- Everything else here (Proton, `steam.exe`, NTSync, compositor, shader cache) is ordinary Linux/Proton
  behaviour.
- Don't stack anything else on top (FPS unlockers, 3DMigoto/mods, ReShade, injected overlays).
- Use at your own risk. This is not affiliated with HoYoverse, Epic, Valve or any Wine project.

## Credits / references

- Timeout patch: [Spritz-Wine `0009-HACK-ws2_32-Allow-changing-request-timeout…`](https://github.com/NelloKudo/spritz-wine/tree/master/patches/0001-spritz) (teapot4195, NelloKudo, Lily)
- [dwproton](https://dawn.wine/dawn-winery/dwproton) and its `umu-genshin` protonfix
- TwintailLauncher [#325](https://github.com/TwintailTeam/TwintailLauncher/issues/325) — explanation of the security-config timeout
- YAAGL [#763](https://github.com/yaagl/yet-another-anime-game-launcher/issues/763), [#764](https://github.com/yaagl/yet-another-anime-game-launcher/issues/764), [#551](https://github.com/yaagl/yet-another-anime-game-launcher/issues/551)
- AAGL [#694](https://github.com/an-anime-team/an-anime-game-launcher/issues/694) (WDF stub still fails)
- [Heroic wiki — Anime Games](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/wiki/Anime-Games)
