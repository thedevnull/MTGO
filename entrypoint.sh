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

    log "Installing corefonts and .NET Framework 4.8"
    winetricks -q corefonts dotnet48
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

tune_wpf() {
    # WPF flags that keep MTGO's UI from freezing / pinning a CPU core.
    find "$WINEPREFIX/drive_c/users" -path '*Apps/2.0*' -iname 'MTGO.exe.config' -exec sed -i -E \
      's/("(DisableAutomationPeer|PurgeAutomationEvents|DisableStylusInput|DisableTabletDevices)" value=")false/\1true/g' \
      {} + 2>/dev/null || true
}

run_mtgo() {
    setup_prefix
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

    # setup.exe (ClickOnce) returns as soon as MTGO is launched; keep the
    # container alive until every Wine process has exited.
    wineserver -w
}

case "${1:-run}" in
    run)     run_mtgo ;;
    setup)   setup_prefix ;;
    winecfg) setup_prefix; wine winecfg; wineserver -w ;;
    shell)   exec bash ;;
    *)       exec "$@" ;;
esac
