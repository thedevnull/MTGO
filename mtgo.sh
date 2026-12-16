#!/usr/bin/env bash
# Build and run MTGO with the patched Wine in a container (Docker or Podman).
#
#   ./mtgo.sh build      build the image, compiling Wine with the patches (slow)
#   ./mtgo.sh install    build the image with the prebuilt Wine from the GitHub
#                        release that matches these patches (no compiling)
#   ./mtgo.sh            start MTGO (sets up the prefix on first run)
#   ./mtgo.sh debug      start MTGO with an audio debug log (data dir/mtgo-debug.log)
#   ./mtgo.sh winecfg    open winecfg (Audio tab -> Test sound)
#   ./mtgo.sh shell      shell inside the container
#   ./mtgo.sh check      list the errors in the last run's log (data dir/mtgo-run.log)
#   ./mtgo.sh install-docker   install Docker (Arch/CachyOS, Debian, Ubuntu, Fedora)
#
# Environment:
#   ENGINE     docker or podman (default: podman if installed, else docker)
#   IMAGE      image name (default: mtgo-wine:11.23)
#   MTGO_DATA  where the Wine prefix lives (default: ~/.local/share/mtgo-wine)
#   MTGO_DRIVER  auto, wayland or x11 (default auto: wayland on a Wayland desktop)
#   MTGO_RENDERER  software (default: WPF software rendering) or gdi (old setup)
#   WINEDEBUG  Wine debug channels, passed to the container (e.g. +keyboard)
#   MTGO_REPO  GitHub repository with the prebuilt Wine (default: thedevnull/MTGO)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${ENGINE:-$(command -v podman || command -v docker || true)}"
IMAGE="${IMAGE:-mtgo-wine:11.23}"
DATA="${MTGO_DATA:-$HOME/.local/share/mtgo-wine}"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
RUN_LOG="$DATA/mtgo-run.log"

cmd="${1:-run}"

# The prebuilt Wine is published as a GitHub release whose tag names the Wine
# version and a hash of the patches, so "install" always gets a Wine built
# from exactly the patches in this folder.
wine_version() { sed -n 's/^ARG WINE_VERSION=//p' "$HERE/Dockerfile"; }
# Hash of what goes into the Wine build: the patches and the Dockerfile's
# wine-build stage (packages and configure options).
patches_hash() (
    LC_ALL=C   # fixed order of the patch files
    { cat "$HERE"/patches/*.patch
      sed -n '/ AS wine-build$/,/ AS wine-prebuilt$/p' "$HERE/Dockerfile"; } | sha256sum | cut -c1-12
)
release_tag()   { echo "wine-$(wine_version)-mtgo-$(patches_hash)"; }
release_asset() { echo "wine-mtgo-$(wine_version)-$(patches_hash)-x86_64.tar.xz"; }

case "$cmd" in
    release-tag)   release_tag; exit 0 ;;    # used by the GitHub workflow
    release-asset) release_asset; exit 0 ;;
esac

# Errors in the last run: Wine "err:" lines, the scripts' own errors and
# messages from Mesa/the GPU driver. Exit status 1 if there are any.
if [ "$cmd" = check ]; then
    [ -f "$RUN_LOG" ] || { echo "No log yet: run $0 first." >&2; exit 1; }
    errors="$(grep -E ':err:|\[mtgo\] ERROR|^(amdgpu|radeonsi|MESA|libEGL|libGL)' "$RUN_LOG" \
              | sed -E 's/^[0-9a-f]{4}://' | sort | uniq -c | sort -rn || true)"
    if [ -z "$errors" ]; then
        echo "No errors in $RUN_LOG"
        exit 0
    fi
    echo "Errors in $RUN_LOG (count, message):"
    echo "$errors"
    exit 1
fi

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

# Build the image with BuildKit: docker buildx, or podman (buildah). Docker's
# legacy builder ("docker build" without buildx) builds every stage of the
# Dockerfile, so it would compile Wine even for "install".
build_image() {
    if [ "$(basename "$ENGINE")" = docker ]; then
        if ! "$ENGINE" buildx version >/dev/null 2>&1; then
            echo "Docker's buildx plugin (BuildKit) is not installed." >&2
            echo "Install it with: $HERE/install-docker.sh" >&2
            exit 1
        fi
        exec "$ENGINE" buildx build --load -t "$IMAGE" "$@" "$HERE"
    fi
    exec "$ENGINE" build -t "$IMAGE" "$@" "$HERE"
}

if [ "$cmd" = build ]; then
    build_image "${@:2}"
fi

if [ "$cmd" = install ]; then
    repo="${MTGO_REPO:-thedevnull/MTGO}"
    url="https://github.com/$repo/releases/download/$(release_tag)/$(release_asset)"
    if ! curl -fsIL -o /dev/null "$url"; then
        echo "No prebuilt Wine for these patches at:" >&2
        echo "  $url" >&2
        echo "Compile it instead with: $0 build" >&2
        exit 1
    fi
    echo "Using prebuilt Wine: $url"
    build_image --build-arg WINE_SOURCE=prebuilt --build-arg WINE_PREBUILT_URL="$url" "${@:2}"
fi

if ! "$ENGINE" image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "Image $IMAGE not found, run: $0 build" >&2
    exit 1
fi

mkdir -p "$DATA"

# SYS_PTRACE only lets the container's processes compare their own file
# descriptors with kcmp(), which the default seccomp profile blocks without it.
# Mesa uses kcmp() on the GPU device; without it, it prints "amdgpu:
# os_same_file_description couldn't determine if two DRM fds reference the
# same file description".
args=(run --rm --name mtgo-wine
      --ipc=host
      --security-opt label=disable
      --cap-add SYS_PTRACE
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

# Wine debug channels, e.g. WINEDEBUG=+msg ./mtgo.sh
[ -n "${WINEDEBUG:-}" ] && args+=(-e WINEDEBUG)

case "${MTGO_RENDERER:-software}" in
    software|gdi) args+=(-e MTGO_RENDERER="${MTGO_RENDERER:-software}") ;;
    *) echo "MTGO_RENDERER must be software or gdi." >&2; exit 1 ;;
esac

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

# GPU. Mesa in the image has drivers for AMD, Intel and nouveau only: with
# NVIDIA's proprietary driver it finds none, and every process prints libEGL
# warnings ("failed to create dri2 screen"). WPF draws in software anyway, so
# there Mesa uses its software renderer and the GPU is not passed.
if [ -e /proc/driver/nvidia/version ]; then
    args+=(-e LIBGL_ALWAYS_SOFTWARE=1)
elif [ -d /dev/dri ]; then
    args+=(--device /dev/dri)
    # The GPU nodes belong to the video and render groups, which docker's
    # --user leaves out ("failed to open /dev/dri/card1: Permission denied").
    if [ "$(basename "$ENGINE")" != podman ]; then
        for group in video render; do
            gid="$(getent group "$group" | cut -d: -f3)"
            [ -n "$gid" ] && args+=(--group-add "$gid")
        done
    fi
fi

case "$cmd" in
    run)     args+=("$IMAGE" run) ;;
    debug)   args+=(-e DEBUG=1 "$IMAGE" run) ;;
    winecfg) args+=("$IMAGE" winecfg) ;;
    shell)   exec "$ENGINE" "${args[@]}" -it "$IMAGE" shell ;;
    setup)   args+=("$IMAGE" setup) ;;
    *)       echo "Unknown command: $cmd" >&2; exit 1 ;;
esac

# Show the output and keep a copy for "./mtgo.sh check" (and the one before).
[ -f "$RUN_LOG" ] && mv -f "$RUN_LOG" "${RUN_LOG%.log}.prev.log"
"$ENGINE" "${args[@]}" 2>&1 | tee "$RUN_LOG"
exit "${PIPESTATUS[0]}"
