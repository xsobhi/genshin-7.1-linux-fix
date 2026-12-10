#!/bin/bash
# While Genshin runs (however it was started: desktop icon, Heroic, HoYoPlay), keep it smooth:
#   - CPU turbo capped (default 80 %): uncapped, this laptop's CPU boosted to 4.9 GHz, hit 100 °C within
#     moments and throttled ~75 times a second; those clock drops were stutters. Capped it stayed at ~60 °C
#     with no throttling, and the GPU (~40 % busy) never was the limit at 60 FPS.
#   - MemoryLow on the game's cgroup and its parents, so the kernel reclaims other apps' memory before the game's.
# Both are undone when the game exits or this service stops.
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
# The kernel caps a cgroup's protection at its parents' protection (all 0 by default), so the game's cgroup and
# every parent up to the root get it, and only while the game runs: permanent protection on the parents would
# go to whatever else runs in them (browser, Discord) and leave other apps' memory (e.g. After Effects, in the
# desktop session's cgroup) to be swapped instead.
protected=()
protect_memory() {
    [[ $GENSHIN_MEMORY_LOW != 0 ]] || return
    local cg=/sys/fs/cgroup$(awk -F:: '/^0::/{print $2}' "/proc/$1/cgroup" 2>/dev/null) bytes dir changed=
    bytes=$(numfmt --from=iec "$GENSHIN_MEMORY_LOW") || return
    dir=$cg
    while [[ $dir == "$CGROOT"/* && -w $dir/memory.low ]]; do
        if [[ $(cat "$dir/memory.low") != "$bytes" ]]; then
            [[ " ${protected[*]} " == *" $dir "* ]] || protected+=("$dir")
            echo "$bytes" > "$dir/memory.low" && changed=1
        fi
        dir=${dir%/*}
    done
    [[ -n $changed ]] && echo "MemoryLow=$GENSHIN_MEMORY_LOW on ${cg#"$CGROOT"} and its parents"
}
unprotect_memory() {
    (( ${#protected[@]} )) || return
    for dir in "${protected[@]}"; do [[ -w $dir/memory.low ]] && echo 0 > "$dir/memory.low"; done
    protected=()
    echo "memory protection removed"
}
CGROOT=/sys/fs/cgroup
trap 'restore_cpu; unprotect_memory; exit 0' TERM INT

running=
while sleep 3 & wait $!; do
    pid=$(pgrep -x 'GenshinImpact.e' | head -1)   # process name (Wine: the .exe name, cut to 15 characters)
    if [[ -n $pid && $pid != "$running" ]]; then
        running=$pid
        cap_cpu
    elif [[ -n $pid ]]; then
        protect_memory "$pid"   # from the second check on (the game has settled in its cgroup); re-applied if reset
    elif [[ -n $running ]]; then
        running=
        restore_cpu
        unprotect_memory
    fi
done
