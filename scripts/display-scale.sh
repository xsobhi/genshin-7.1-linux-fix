#!/bin/bash
# Switch Cinnamon's fractional scaling off while the game runs, and back afterwards.
#
# On X11, Cinnamon's fractional scaling (e.g. 125 %) draws the whole screen at a bigger size (3072x1728 for a
# 1080p panel) and shrinks it to the panel. A fullscreen game is part of that picture: its 1080p frame is
# stretched to 3072x1728 by Wine, copied from the NVIDIA GPU to the Intel GPU at 2.5x the size, then shrunk
# back to 1080p by the X server. Windows' 125 % is only a DPI setting, so games there skip all of this.
#
#   scripts/display-scale.sh off       remember the current layout, then put every monitor at 100 %
#   scripts/display-scale.sh restore   put the remembered layout back
# Changes are "temporary" in Cinnamon's terms: nothing is written to ~/.config/cinnamon-monitors.xml.
set -euo pipefail
STATE=${XDG_RUNTIME_DIR:-/tmp}/genshin-display-scale.json
python3 - "${1:-}" "$STATE" <<'PY'
import json, os, sys
from gi.repository import Gio, GLib

action, state = sys.argv[1], sys.argv[2]
NAME = PATH = "org.cinnamon.Muffin.DisplayConfig"
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
def call(method, args=None):
    return bus.call_sync(NAME, "/" + PATH.replace(".", "/"), NAME, method, args, None, 0, -1, None).unpack()

serial, monitors, logical, props = call("GetCurrentState")
if not props.get("x11-fractional-scaling", True) and action == "off":
    sys.exit(0)
current_mode = {}
for (connector, *_), modes, _ in monitors:
    for mode in modes:
        if mode[6].get("is-current"):
            current_mode[connector] = mode[0]

def apply(layout):
    lm = [(x, y, scale, transform, primary, [(c, current_mode[c], {}) for c in conns])
          for x, y, scale, transform, primary, conns in layout]
    call("ApplyMonitorsConfig", GLib.Variant("(uua(iiduba(ssa{sv}))a{sv})", (serial, 1, lm, {})))

now = [(x, y, scale, transform, primary, [spec[0] for spec in specs])
       for x, y, scale, transform, primary, specs, _ in logical]
if action == "off":
    if all(abs(m[2] - 1.0) < 1e-6 for m in now):
        sys.exit(0)                                  # already 100 %: nothing to undo later
    if len(now) != 1:
        sys.exit("display-scale: more than one monitor, leaving scaling alone")  # positions would shift
    json.dump(now, open(state, "w"))
    apply([(x, y, 1.0, t, p, c) for x, y, _, t, p, c in now])
    print("display scale: 100 % while playing")
elif action == "restore":
    if not os.path.exists(state):
        sys.exit(0)
    saved = json.load(open(state))
    apply([tuple(m) for m in saved])
    os.remove(state)
    print("display scale restored")
else:
    sys.exit("usage: display-scale.sh off|restore")
PY
