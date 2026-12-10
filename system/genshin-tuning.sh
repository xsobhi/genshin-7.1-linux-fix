#!/bin/bash
# While Genshin runs (however it was started: desktop icon, Heroic, HoYoPlay), keep it smooth:
#   - CPU turbo capped (default 80 %): uncapped, this laptop's CPU boosted to 4.9 GHz, hit 100 °C within
#     moments and throttled ~75 times a second; those clock drops were stutters. Capped it stayed at ~60 °C
#     with no throttling, and the GPU (~40 % busy) never was the limit at 60 FPS.
#   - MemoryLow on the game's cgroup, so the kernel reclaims other apps' memory before the game's
#     (its parent cgroups get the same protection from setup.sh, otherwise this has no effect).
# The CPU limit is restored when the game exits or this service stops.
# Settings: /etc/default/genshin-tuning (GENSHIN_CPU_MAX_PERF=80, GENSHIN_MEMORY_LOW=10G; 100 / 0 turn them off)
GENSHIN_CPU_MAX_PERF=80
GENSHIN_MEMORY_LOW=
# shellcheck source=/dev/null
[[ -r /etc/default/genshin-tuning ]] && . /etc/default/genshin-tuning
if [[ -z $GENSHIN_MEMORY_LOW ]]; then  # half of RAM or RAM minus 5 GB, whichever is more
    GENSHIN_MEMORY_LOW=$(awk '/MemTotal/{t=$2/1048576; h=t/2; r=t-5; print int(h > r ? h : r) "G"}' /proc/meminfo)
fi

PSTATE=/sys/devices/system/cpu/intel_pstate/max_perf_pct
saved=()
cap_cpu() {
    (( GENSHIN_CPU_MAX_PERF > 0 && GENSHIN_CPU_MAX_PERF < 100 )) || return
    (( ${#saved[@]} )) && return  # already capped (game restarted)
    if [[ -w $PSTATE ]]; then
        saved=("$PSTATE=$(cat $PSTATE)")
        echo "$GENSHIN_CPU_MAX_PERF" > $PSTATE
    else  # other cpufreq drivers (amd-pstate, acpi-cpufreq): per-CPU maximum frequency
        for c in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
            saved+=("$c/scaling_max_freq=$(cat "$c/scaling_max_freq")")
            echo $(( $(cat "$c/cpuinfo_max_freq") * GENSHIN_CPU_MAX_PERF / 100 )) > "$c/scaling_max_freq"
        done
    fi
    echo "game started: CPU capped at $GENSHIN_CPU_MAX_PERF %"
}
restore_cpu() {
    (( ${#saved[@]} )) || return
    for s in "${saved[@]}"; do echo "${s#*=}" > "${s%%=*}"; done
    saved=()
    echo "CPU limit restored"
}
protect_memory() {
    local cg=/sys/fs/cgroup$(awk -F:: '/^0::/{print $2}' "/proc/$1/cgroup" 2>/dev/null)
    [[ $GENSHIN_MEMORY_LOW != 0 && -w $cg/memory.low ]] || return
    numfmt --from=iec "$GENSHIN_MEMORY_LOW" > "$cg/memory.low" &&
        echo "MemoryLow=$GENSHIN_MEMORY_LOW on ${cg#/sys/fs/cgroup}"
    local dir=${cg%/*}
    while [[ $dir != /sys/fs/cgroup ]]; do
        [[ $(cat "$dir/memory.low") != 0 ]] ||
            echo "warning: ${dir#/sys/fs/cgroup} has no MemoryLow, so it has no effect: run setup.sh"
        dir=${dir%/*}
    done
}
trap 'restore_cpu; exit 0' TERM INT

running=
while sleep 3 & wait $!; do
    pid=$(pgrep -f 'GenshinImpact\.exe' | head -1)
    if [[ -n $pid && $pid != "$running" ]]; then
        running=$pid
        cap_cpu
        sleep 5   # let the game settle into its cgroup
        protect_memory "$pid"
    elif [[ -z $pid && -n $running ]]; then
        running=
        restore_cpu
    fi
done
