#!/usr/bin/env bash
# A virtual screen drawn and presented on the NVIDIA GPU, invisible on Mac's monitors.
#
# Xvfb (:99) has no DRI3, so every Godot frame is copied through the CPU (title screen ~11 fps there).
# This starts a headless sway (wlroots, Vulkan renderer on the NVIDIA render node, no outputs on any real
# monitor) and prints the env a test run exports. Idempotent: a second call reuses the running screen.
#
#   eval "$(realm/tools/gpu_screen.sh)"            # start if needed, export WAYLAND_DISPLAY etc.
#   godot --path . --display-driver wayland ...    # Godot presents on the GPU
#   realm/tools/gpu_screen.sh stop                 # take it down
#
# Also exported: GOC_GPU_X_DISPLAY, the screen's Xwayland (DRI3 on NVIDIA) for X-only tools; Godot itself
# should use the wayland driver. Size: GOC_GPU_SCREEN_SIZE (default 3024x1964, like :99).
# sway is not installed system-wide (no root): its Ubuntu debs are unpacked once into ~/sway-deb.
set -euo pipefail

RUN="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
STATE="$RUN/goc-gpu-screen"            # pid, env, log, config live here
ROOT="$HOME/sway-deb/root"
LIBS="$ROOT/usr/lib/x86_64-linux-gnu"
SIZE="${GOC_GPU_SCREEN_SIZE:-3024x1964}"
NODE="${GOC_GPU_RENDER_NODE:-}"
mkdir -p "$STATE"

# The NVIDIA render node (vendor 0x10de), not the AMD iGPU's.
if [ -z "$NODE" ]; then
	for d in /sys/class/drm/renderD*; do
		[ "$(cat "$d/device/vendor" 2>/dev/null)" = "0x10de" ] && NODE="/dev/dri/$(basename "$d")" && break
	done
fi

alive() { [ -f "$STATE/pid" ] && kill -0 "$(cat "$STATE/pid")" 2>/dev/null && [ -f "$STATE/env" ] \
	&& [ -S "$RUN/$(sed -n 's/^export WAYLAND_DISPLAY=//p' "$STATE/env")" ]; }

stop() { [ -f "$STATE/pid" ] && kill "$(cat "$STATE/pid")" 2>/dev/null || true; rm -f "$STATE/pid" "$STATE/env"; }
if [ "${1:-}" = "stop" ]; then stop; exit 0; fi

if alive; then cat "$STATE/env"; exit 0; fi
stop  # a half-started or dead screen is cleared first

# sway + wlroots from the Ubuntu archive, unpacked (no install, no root).
if [ ! -x "$ROOT/usr/bin/sway" ]; then
	mkdir -p "$HOME/sway-deb" && (cd "$HOME/sway-deb" \
		&& apt download sway libwlroots-0.19 libliftoff0 libseat1 libxcb-errors0 libxcb-ewmh2 >&2 \
		&& for f in *.deb; do dpkg -x "$f" root; done)
fi
[ -n "$NODE" ] && [ -w "$NODE" ] || { echo "gpu_screen: no writable NVIDIA render node ($NODE)" >&2; exit 1; }

# The output refresh is set high so the compositor's frame pacing never caps a test's fps.
cat > "$STATE/sway.conf" <<EOF
output HEADLESS-1 mode --custom ${SIZE}@1000Hz
default_border none
focus_follows_mouse no
xwayland enable
exec sh -c 'echo "\$WAYLAND_DISPLAY \$DISPLAY \$SWAYSOCK" > "$STATE/displays"'
EOF
rm -f "$STATE/displays"

env -u DISPLAY -u WAYLAND_DISPLAY -u SWAYSOCK \
	LD_LIBRARY_PATH="$LIBS" WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 \
	WLR_RENDERER=vulkan WLR_RENDER_DRM_DEVICE="$NODE" \
	setsid "$ROOT/usr/bin/sway" -c "$STATE/sway.conf" > "$STATE/sway.log" 2>&1 < /dev/null &
echo $! > "$STATE/pid"

# Wait (max 10 s) for sway to report its Wayland socket and Xwayland display.
WD=""; XD=""; SK=""
for _ in $(seq 100); do
	[ -s "$STATE/displays" ] && read -r WD XD SK < "$STATE/displays"
	[ -n "$WD" ] && [ -S "$RUN/$WD" ] && break
	kill -0 "$(cat "$STATE/pid")" 2>/dev/null || { cat "$STATE/sway.log" >&2; exit 1; }
	sleep 0.1
done
[ -n "$WD" ] || { echo "gpu_screen: sway did not come up, see $STATE/sway.log" >&2; exit 1; }

cat > "$STATE/env" <<EOF
export XDG_RUNTIME_DIR=$RUN
export WAYLAND_DISPLAY=$WD
export GOC_GPU_X_DISPLAY=$XD
export SWAYSOCK=$SK
unset DISPLAY
EOF
cat "$STATE/env"
