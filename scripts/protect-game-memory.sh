#!/bin/bash
# Keep Genshin's memory in RAM while other apps get swapped/compressed first.
#
# Measured: with swappiness 100 (zram) the kernel compressed ~1.2 GB of the game's *own* memory into zram during
# 6 minutes of play while ~4.7 GB stayed "available". Whenever the game streamed a new area it had to fault that
# memory back in, and its threads did direct reclaim themselves: those seconds had 12x the swap-ins and nearly all
# of the 100-600 ms freezes. memory.low on the game's cgroup makes the kernel reclaim from everything else first
# (browser, Discord, other caches) and only touch the game's memory, file cache included, when nothing else is left.
#
#   scripts/protect-game-memory.sh          wait for the game (up to 10 min), then protect it
#   GENSHIN_MEMORY_LOW=6G scripts/protect-game-memory.sh
# Runtime only: it ends with the game's cgroup. scripts/genshin-launch.sh runs this in the background.
# Needs the parent cgroups protected as well (setup.sh does that once, with sudo).
for _ in $(seq 1 600); do
    P=$(pgrep -f 'GenshinImpact\.exe' | head -1) && break
    sleep 1
done
[[ -n "$P" ]] || exit 0
cg=$(awk -F:: '/^0::/{print $2}' /proc/"$P"/cgroup)
unit=${cg##*/}
[[ $unit == *.scope || $unit == *.service ]] || { echo "game isn't in its own systemd unit ($cg)" >&2; exit 1; }
# default: 8 GB, but never more than half of RAM
half=$(awk '/MemTotal/{print int($2/1024/1024/2)}' /proc/meminfo)
low=${GENSHIN_MEMORY_LOW:-$(( half < 8 ? half : 8 ))G}
systemctl --user set-property --runtime "$unit" MemoryLow="$low" &&
    echo "MemoryLow=$low on $unit (game pid $P)"
# the kernel caps a cgroup's protection at its parents' protection: setup.sh gives the parents MemoryLow
dir=/sys/fs/cgroup${cg%/*}
while [[ $dir != /sys/fs/cgroup ]]; do
    if [[ $(cat "$dir/memory.low" 2>/dev/null) == 0 ]]; then
        echo "warning: ${dir#/sys/fs/cgroup} has no MemoryLow, so this has no effect: run ./setup.sh" >&2
        exit 1
    fi
    dir=${dir%/*}
done
