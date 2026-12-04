#!/bin/bash
# Measure Genshin's frame times and what the system is doing while you play, without touching the game:
# no overlay, no injected library, nothing in the game's memory. Start the game, get in-world, then run
#   scripts/perf-monitor.sh [seconds]        (default 600; asks for sudo once, for perf)
# and play normally. At the end it prints FPS, 1 % / 0.1 % lows and stutters, and compares the seconds that
# stuttered with the smooth ones (CPU temperature/clock, thermal throttling, page faults, disk reads, swap-ins).
#
# How frames are counted: DXVK's "dxvk-submit" thread sleeps once per frame after handing the frame to the
# GPU. perf records the kernel's scheduler events for that one thread (sched:sched_switch, filtered by its
# thread id), and the time between two such sleeps is one frame. Telemetry comes from /proc, /sys and nvidia-smi.
set -euo pipefail
DUR=${1:-600}
OUT=${GENSHIN_MONITOR_DIR:-/tmp/genshin-monitor-$(date +%Y%m%d-%H%M%S)}

P=$(pgrep -f 'GenshinImpact\.exe' | head -1) || true
[[ -n "$P" ]] || { echo "Genshin isn't running" >&2; exit 1; }
SUBMIT=$(grep -lx dxvk-submit /proc/"$P"/task/*/comm 2>/dev/null | head -1 | cut -d/ -f5)
[[ -n "$SUBMIT" ]] || { echo "no dxvk-submit thread yet: wait until you're in-world" >&2; exit 1; }
command -v perf >/dev/null || { echo "perf is needed: sudo apt install linux-tools-\$(uname -r)" >&2; exit 1; }
mkdir -p "$OUT"
echo "game pid $P, dxvk-submit $SUBMIT; recording ${DUR}s into $OUT"
sudo true   # ask for the password now, not in the middle

python3 -c 'import time; print(time.time() - time.clock_gettime(time.CLOCK_MONOTONIC))' > "$OUT/boot_epoch"
sudo perf record -q -a -e sched:sched_switch --filter "prev_pid==$SUBMIT || next_pid==$SUBMIT" \
    -o "$OUT/sched.data" -- sleep "$DUR" >/dev/null 2>&1 &
PERF=$!
GPU=
if command -v nvidia-smi >/dev/null; then
    nvidia-smi --query-gpu=timestamp,utilization.gpu,clocks.gr,power.draw,temperature.gpu,clocks_throttle_reasons.active \
        --format=csv,noheader,nounits -lms 1000 > "$OUT/gpu.csv" &
    GPU=$!
fi
trap 'kill $GPU 2>/dev/null; sudo kill -INT $PERF 2>/dev/null' INT

# epoch avg_mhz pkg_temp core_throttle_count game_majflt game_read_kb pswpin
end=$((SECONDS + DUR))
while (( SECONDS < end )) && kill -0 "$P" 2>/dev/null; do
    printf '%s %s %s %s %s %s %s\n' "$(date +%s)" \
        "$(awk '/^cpu MHz/{s+=$4; n++} END{printf "%.0f", s/n}' /proc/cpuinfo)" \
        "$(sensors -u coretemp-isa-0000 2>/dev/null | awk '/temp1_input/{print int($2); exit}' || echo 0)" \
        "$(cat /sys/devices/system/cpu/cpu*/thermal_throttle/core_throttle_count 2>/dev/null | awk '{s+=$1} END{print s+0}')" \
        "$(awk '{print $12}' /proc/"$P"/stat)" \
        "$(awk '/read_bytes/{print int($2/1024)}' /proc/"$P"/io)" \
        "$(awk '/^pswpin /{print $2}' /proc/vmstat)" >> "$OUT/sys.log"
    sleep 1
done
kill $GPU 2>/dev/null || true
wait $PERF 2>/dev/null || true

sudo perf script -i "$OUT/sched.data" -F time,trace 2>/dev/null > "$OUT/sched.txt"
python3 - "$OUT" "$SUBMIT" <<'PY'
import re, sys, statistics as st
out, tid = sys.argv[1], sys.argv[2]
boot = float(open(f"{out}/boot_epoch").read())
rx = re.compile(r'([\d.]+):\s+prev_comm=.*prev_pid=(\d+) .*prev_state=(\S+) ==> .*next_pid=(\d+)')
marks, slept = [], None
for line in open(f"{out}/sched.txt"):
    m = rx.search(line)
    if not m:
        continue
    ts, prev, state, nxt = float(m[1]), m[2], m[3], m[4]
    if prev == tid and state.startswith(("S", "D")):
        slept = ts
    elif nxt == tid and slept is not None:
        if ts - slept > 0.001:        # the once-per-frame sleep (short ones are lock hand-offs)
            marks.append(slept)
        slept = None
ft = [(marks[i], (marks[i] - marks[i - 1]) * 1000) for i in range(1, len(marks))]
ft = [f for f in ft if f[1] < 2000]   # menus, alt-tab, loading screens
if len(ft) < 100:
    sys.exit("too few frames recorded")
d = sorted(x for _, x in ft); n = len(d); dur = ft[-1][0] - ft[0][0]; med = d[n // 2]
low = lambda p: 1000 / st.mean(d[int(n * (1 - p)):])
print(f"\nframes {n} in {dur:.0f}s: avg {n / dur:.1f} fps, median {med:.2f} ms, "
      f"p99 {d[int(n * .99)]:.1f} ms, max {d[-1]:.0f} ms")
print(f"1% low {low(.01):.1f} fps, 0.1% low {low(.001):.1f} fps")
spikes = [x for x in d if x > 2 * med]
print(f"stutters (frame > 2x median): {len(spikes)}, {len(spikes) / dur * 60:.1f}/min; "
      f"> 50 ms: {sum(x > 50 for x in d)}; > 100 ms: {sum(x > 100 for x in d)}")

tele = {}
for l in open(f"{out}/sys.log"):
    p = [int(x) for x in l.split()]
    tele[p[0]] = p[1:]
per = {}
for t, x in ft:
    per.setdefault(int(boot + t), []).append(x)
rows = []
for s, xs in sorted(per.items()):
    a, b = tele.get(s - 1), tele.get(s)
    if a and b:   # MHz, temp, throttles/s, majflt/s, read KB/s, swap-ins/s
        rows.append((max(xs), b[0], b[1], b[2] - a[2], b[3] - a[3], b[4] - a[4], b[5] - a[5]))
def show(name, grp):
    if grp:
        avg = [sum(r[i] for r in grp) / len(grp) for i in range(1, 7)]
        print(f"{name:14s}{len(grp):6d}{avg[0]:7.0f}{avg[1]:6.1f}{avg[2]:11.1f}{avg[3]:10.1f}{avg[4]:10.0f}{avg[5]:9.1f}")
print(f"\n{'':14s}{'secs':>6s}{'MHz':>7s}{'temp':>6s}{'thrott/s':>11s}{'majflt/s':>10s}{'readKB/s':>10s}{'swpin/s':>9s}")
show("stutter secs", [r for r in rows if r[0] > 2 * med])
show("smooth secs", [r for r in rows if r[0] <= 1.3 * med])
print(f"\nraw data: {out}")
PY
