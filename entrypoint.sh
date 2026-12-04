#!/usr/bin/env bash
# Container entrypoint: sets up the Wine prefix on first run, then starts MTGO.
#
# Commands:
#   run       (default) set up if needed, then start MTGO
#   setup     only create/repair the prefix
#   winecfg   open winecfg (e.g. to test audio)
#   shell     interactive shell inside the container
#   <other>   run the given command
set -euo pipefail

SETUP_URL="https://mtgo.patch.daybreakgames.com/patch/mtg/live/client/setup.exe"
MTGO_DIR="$WINEPREFIX/drive_c/mtgo"
READY="$WINEPREFIX/.mtgo-ready"

log() { echo "[mtgo] $*"; }

prefetch_fonts() {
    # The original font download sites are often slow or down; pauleve/docker-mtgo
    # keeps copies. winetricks checks the hashes and downloads anything missing itself.
    local base="https://github.com/pauleve/docker-mtgo/releases/download/artifacts"
    local cache="${XDG_CACHE_HOME:-$HOME/.cache}/winetricks"
    local item dir file
    for item in corefonts/arial32 corefonts/times32 corefonts/trebuc32 \
                corefonts/verdan32 PowerPointViewer/PowerPointViewer; do
        dir="$cache/${item%/*}"; file="${item#*/}.exe"
        mkdir -p "$dir"
        [ -s "$dir/$file" ] && continue
        curl -fsSL -o "$dir/$file.part" "$base/$file" && mv "$dir/$file.part" "$dir/$file" \
            || rm -f "$dir/$file.part"
    done
}

run_ngen() {
    # Compile the .NET assemblies queued by the installer. On Windows a background
    # service does this; in Wine it never runs, so MTGO would JIT them while playing.
    local fw ngen
    for fw in Framework64 Framework; do
        ngen="$WINEPREFIX/drive_c/windows/Microsoft.NET/$fw/v4.0.30319/ngen.exe"
        if [ -f "$ngen" ]; then
            log "ngen executeQueuedItems ($fw), log in /data/ngen.log"
            wine "$ngen" executeQueuedItems >>/data/ngen.log 2>&1 || true
        fi
    done
    wineserver -w
}

setup_prefix() {
    if [ -f "$READY" ]; then
        return 0
    fi

    log "Wine: $(wine --version)"
    log "Creating prefix in $WINEPREFIX (first run, takes several minutes)"
    mkdir -p "$HOME"

    # Skip the Mono/Gecko prompts: the real .NET Framework is installed next.
    WINEDLLOVERRIDES="mscoree,mshtml=" wine wineboot -i
    wineserver -w

    log "Installing corefonts"
    prefetch_fonts
    winetricks -q corefonts
    wineserver -w

    # The .NET installer can hang on machines with many cores: pin it to one.
    log "Installing .NET Framework 4.8"
    taskset -c 0 winetricks -f -q dotnet48
    wineserver -w

    log "Setting renderer=gdi (avoids a black window in WPF)"
    winetricks -q renderer=gdi
    wineserver -w

    if [ ! -e "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/clr.dll" ] || \
       [ ! -e "$WINEPREFIX/drive_c/windows/system32/dfshim.dll" ]; then
        log "ERROR: .NET Framework 4.8 was not installed correctly."
        exit 1
    fi

    log "Downloading the MTGO installer"
    mkdir -p "$MTGO_DIR"
    curl -fsSL -o "$MTGO_DIR/setup.exe" "$SETUP_URL"

    touch "$READY"
    log "Prefix ready"
}

update_prefix() {
    # Runs once, also on prefixes created by older versions of this script.
    local marker="$WINEPREFIX/.mtgo-v2"
    [ -f "$marker" ] && return 0
    log "Updating prefix: Calibri/Tahoma fonts and .NET native images (once, several minutes)"
    prefetch_fonts
    winetricks -q calibri tahoma
    wineserver -w
    run_ngen
    touch "$marker"
}

set_graphics_driver() {
    # MTGO_DRIVER (set by mtgo.sh): wayland = Wine's native Wayland driver, with
    # X11 as fallback; x11 = X11 only (XWayland on a Wayland desktop). Wine picks
    # the driver when its session starts, so wait for that session to end.
    local drivers=x11
    [ "${MTGO_DRIVER:-x11}" = wayland ] && drivers=wayland,x11
    log "Graphics driver: $drivers"
    wine reg add 'HKCU\Software\Wine\Drivers' /v Graphics /d "$drivers" /f >/dev/null 2>&1 || true
    wineserver -w
}

tune_wpf() {
    # WPF flags that keep MTGO's UI from freezing / pinning a CPU core.
    find "$WINEPREFIX/drive_c/users" -path '*Apps/2.0*' -iname 'MTGO.exe.config' -exec sed -i -E \
      's/("(DisableAutomationPeer|PurgeAutomationEvents|DisableStylusInput|DisableTabletDevices)" value=")false/\1true/g' \
      {} + 2>/dev/null || true
}

# Is a process whose program name (argv[0], lowercased) matches $1 running?
proc_running() {
    local f name
    for f in /proc/[0-9]*/cmdline; do
        IFS= read -r -d '' name < "$f" 2>/dev/null || continue
        case "${name,,}" in $1) return 0 ;; esac
    done
    return 1
}
mtgo_running() { proc_running '*mtgo.exe'; }
wine_running() { proc_running '*wineserver'; }

wait_for_mtgo() {
    # setup.exe (ClickOnce) returns as soon as MTGO is launched, and background
    # processes such as the ClickOnce service (dfsvc.exe) keep running after MTGO
    # closes. Wait for MTGO.exe to start and exit, then stop Wine. A short grace
    # period covers MTGO restarting itself after an update.
    local started=0 gone=0
    while wine_running; do
        if mtgo_running; then
            started=1; gone=0
        elif [ "$started" = 1 ]; then
            gone=$((gone + 1))
            [ "$gone" -ge 5 ] && break
        fi
        sleep 2
    done
    if [ "$started" = 1 ]; then
        log "MTGO closed, stopping Wine"
        wineserver -k 2>/dev/null || true
    fi
    wineserver -w 2>/dev/null || true
}

run_mtgo() {
    setup_prefix
    update_prefix
    set_graphics_driver
    tune_wpf
    cd "$MTGO_DIR"

    if [ "${DEBUG:-0}" = 1 ]; then
        export WINEDEBUG="${WINEDEBUG:-+seh,+winmm,+mmdevapi,+dmo}"
        log "Debug log: /data/mtgo-debug.log"
        wine setup.exe 2>&1 | tee /data/mtgo-debug.log
    else
        export WINEDEBUG="${WINEDEBUG:-fixme-all}"
        wine setup.exe
    fi

    wait_for_mtgo
}

case "${1:-run}" in
    run)     run_mtgo ;;
    setup)   setup_prefix; update_prefix ;;
    winecfg) setup_prefix; set_graphics_driver; wine winecfg; wineserver -w ;;
    shell)   exec bash ;;
    *)       exec "$@" ;;
esac
