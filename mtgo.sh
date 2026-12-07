#!/usr/bin/env bash
# Build and run MTGO with the patched Wine in a container (Docker or Podman).
#
#   ./mtgo.sh build      build the image
#   ./mtgo.sh            start MTGO (sets up the prefix on first run)
#   ./mtgo.sh debug      start MTGO with an audio debug log (data dir/mtgo-debug.log)
#   ./mtgo.sh winecfg    open winecfg (Audio tab -> Test sound)
#   ./mtgo.sh shell      shell inside the container
#   ./mtgo.sh install-docker   install Docker (Arch/CachyOS, Debian, Ubuntu, Fedora)
#
# Environment:
#   ENGINE     docker or podman (default: podman if installed, else docker)
#   IMAGE      image name (default: mtgo-wine:11.23)
#   MTGO_DATA  where the Wine prefix lives (default: ~/.local/share/mtgo-wine)
#   MTGO_DRIVER  auto, wayland or x11 (default auto: wayland on a Wayland desktop)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${ENGINE:-$(command -v podman || command -v docker || true)}"
IMAGE="${IMAGE:-mtgo-wine:11.23}"
DATA="${MTGO_DATA:-$HOME/.local/share/mtgo-wine}"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

cmd="${1:-run}"

if [ "$cmd" = install-docker ]; then
    exec "$HERE/install-docker.sh"
fi

# No container engine: offer to install Docker
if [ -z "$ENGINE" ]; then
    if [ -t 0 ] && [ -t 1 ]; then
        read -rp "Neither docker nor podman is installed. Install Docker now? [Y/n] " ans
        case "$ans" in [nN]*) exit 1 ;; esac
        "$HERE/install-docker.sh"
        ENGINE="$(command -v docker || true)"
    fi
    [ -n "$ENGINE" ] || { echo "Install docker or podman first: $HERE/install-docker.sh" >&2; exit 1; }
fi

# Docker: the daemon must be running and this session must be allowed to use it
if [ "$(basename "$ENGINE")" = docker ] && [ -z "${DOCKER_HOST:-}" ]; then
    sock=/var/run/docker.sock
    if [ ! -S "$sock" ]; then
        echo "The Docker daemon is not running. Start it with: sudo systemctl enable --now docker" >&2
        exit 1
    fi
    if [ ! -w "$sock" ]; then
        # Just added to the docker group (install-docker.sh) but not logged in
        # again yet: run under that group with sg instead of asking for a reboot.
        if [ -z "${MTGO_SG:-}" ] && command -v sg >/dev/null &&
           id -nG "$(id -un)" | tr ' ' '\n' | grep -qx docker; then
            export MTGO_SG=1
            exec sg docker -c "$(printf '%q ' "$HERE/mtgo.sh" "$@")"
        fi
        echo "You are not allowed to use Docker. Run $HERE/install-docker.sh," >&2
        echo "or log out and back in if you just did." >&2
        exit 1
    fi
fi

if [ "$cmd" = build ]; then
    exec "$ENGINE" build -t "$IMAGE" "${@:2}" "$HERE"
fi

if ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "Image $IMAGE not found, run: $0 build" >&2
    exit 1
fi

mkdir -p "$DATA"

args=(run --rm --name mtgo-wine
      --ipc=host
      --security-opt label=disable
      -v "$DATA:/data")

# Run as the host user so files in $DATA and the audio socket belong to you
case "$(basename "$ENGINE")" in
    podman) args+=(--userns=keep-id) ;;
    *)      args+=(--user "$(id -u):$(id -g)") ;;
esac

# Display (X11 or XWayland)
if [ -z "${DISPLAY:-}" ]; then
    echo "DISPLAY is not set; start this from your desktop session." >&2
    exit 1
fi
args+=(-e DISPLAY -v /tmp/.X11-unix:/tmp/.X11-unix:ro)
if [ -n "${XAUTHORITY:-}" ] && [ -f "$XAUTHORITY" ]; then
    args+=(-e XAUTHORITY=/tmp/.Xauthority -v "$XAUTHORITY:/tmp/.Xauthority:ro")
fi

# Graphics driver: Wine's native Wayland driver avoids XWayland, whose window
# handling makes MTGO freeze when it opens windows and dialogs.
driver="${MTGO_DRIVER:-auto}"
wl="${WAYLAND_DISPLAY:-}"
[ -n "$wl" ] && [ "${wl:0:1}" != / ] && wl="$RUNTIME_DIR/$wl"
if [ "$driver" = auto ]; then
    if [ -n "$wl" ] && [ -S "$wl" ]; then driver=wayland; else driver=x11; fi
fi
case "$driver" in
    wayland)
        if [ -z "$wl" ] || [ ! -S "$wl" ]; then
            echo "MTGO_DRIVER=wayland, but no Wayland socket was found (WAYLAND_DISPLAY)." >&2
            exit 1
        fi
        args+=(-e XDG_RUNTIME_DIR=/run/wayland -e WAYLAND_DISPLAY=wayland-0
               -v "$wl:/run/wayland/wayland-0") ;;
    x11) ;;
    *) echo "MTGO_DRIVER must be auto, wayland or x11." >&2; exit 1 ;;
esac
args+=(-e MTGO_DRIVER="$driver")

# Audio: PulseAudio or PipeWire's pulse server
if [ -S "$RUNTIME_DIR/pulse/native" ]; then
    args+=(-e PULSE_SERVER=unix:/run/pulse/native
           -v "$RUNTIME_DIR/pulse/native:/run/pulse/native")
    if [ -f "$HOME/.config/pulse/cookie" ]; then
        args+=(-e PULSE_COOKIE=/tmp/pulse-cookie
               -v "$HOME/.config/pulse/cookie:/tmp/pulse-cookie:ro")
    fi
else
    echo "Warning: no PulseAudio/PipeWire socket at $RUNTIME_DIR/pulse/native, there will be no sound." >&2
fi

# GPU
[ -d /dev/dri ] && args+=(--device /dev/dri)

case "$cmd" in
    run)     args+=("$IMAGE" run) ;;
    debug)   args+=(-e DEBUG=1 "$IMAGE" run) ;;
    winecfg) args+=("$IMAGE" winecfg) ;;
    shell)   args+=(-it "$IMAGE" shell) ;;
    setup)   args+=("$IMAGE" setup) ;;
    *)       echo "Unknown command: $cmd" >&2; exit 1 ;;
esac

exec "$ENGINE" "${args[@]}"
