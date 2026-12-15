#!/usr/bin/env bash
# Container entrypoint: sets up the Wine prefix on first run, then starts MTGO.
#
# Commands:
#   run       (default) set up if needed, then start MTGO
#   setup     only create/upgrade the prefix
#   winecfg   open winecfg (e.g. to test audio)
#   shell     interactive shell inside the container
#   <other>   run the given command
set -euo pipefail

SETUP_URL="https://mtgo.patch.daybreakgames.com/patch/mtg/live/client/setup.exe"
MTGO_DIR="$WINEPREFIX/drive_c/mtgo"
READY="$WINEPREFIX/.mtgo-ready"
VERSION_FILE="$WINEPREFIX/.mtgo-version"
NET_DIR="$WINEPREFIX/drive_c/windows/Microsoft.NET"

# Bump this and add a migrate_vN function to change existing prefixes.
PREFIX_VERSION=3

# ClickOnce deployment service (dfsvc.exe), activated over COM by System.Deployment.
DFSVC_CLSID="{20FD4E26-8E0F-4F73-A0E0-F27B8C57BE6F}"

# Wine debug output: fixme messages off unless WINEDEBUG is given (mtgo.sh
# passes it through) or DEBUG=1 asks for the audio channels.
if [ "${DEBUG:-0}" = 1 ]; then
    export WINEDEBUG="${WINEDEBUG:-+seh,+winmm,+mmdevapi,+dmo}"
else
    export WINEDEBUG="${WINEDEBUG:-fixme-all}"
fi

log() { echo "[mtgo] $*"; }
die() { echo "[mtgo] ERROR: $*" >&2; exit 1; }

########################################################################
# Prefix creation (first run)
########################################################################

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
        if curl -fsSL -o "$dir/$file.part" "$base/$file"; then
            mv "$dir/$file.part" "$dir/$file"
        else
            rm -f "$dir/$file.part"
        fi
    done
}

create_prefix() {
    [ -f "$READY" ] && return 0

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

    if [ ! -e "$NET_DIR/Framework64/v4.0.30319/clr.dll" ] ||
       [ ! -e "$WINEPREFIX/drive_c/windows/system32/dfshim.dll" ]; then
        die ".NET Framework 4.8 was not installed correctly."
    fi

    log "Downloading the MTGO installer"
    mkdir -p "$MTGO_DIR"
    curl -fsSL -o "$MTGO_DIR/setup.exe" "$SETUP_URL"

    echo 1 > "$VERSION_FILE"
    touch "$READY"
    log "Prefix created"
}

########################################################################
# Prefix upgrades: each step runs once, on new and on existing prefixes
########################################################################

prefix_version() {
    if [ -f "$VERSION_FILE" ]; then cat "$VERSION_FILE"
    elif [ -f "$WINEPREFIX/.mtgo-v2" ]; then echo 2   # marker of older versions
    else echo 1
    fi
}

run_ngen() {
    # Compile the .NET assemblies queued by the installer. On Windows a background
    # service does this; in Wine it never runs, so MTGO would JIT them while playing.
    local fw ngen
    for fw in Framework64 Framework; do
        ngen="$NET_DIR/$fw/v4.0.30319/ngen.exe"
        if [ -f "$ngen" ]; then
            log "ngen executeQueuedItems ($fw), log in /data/ngen.log"
            wine "$ngen" executeQueuedItems >>/data/ngen.log 2>&1 || true
        fi
    done
    wineserver -w
}

migrate_v2() {
    log "Installing Calibri/Tahoma and compiling .NET native images (several minutes)"
    prefetch_fonts
    winetricks -q calibri tahoma
    wineserver -w
    run_ngen
}

migrate_v3() {
    # System.Deployment (setup.exe / rundll32 dfshim.dll) first asks COM for the
    # ClickOnce service. Windows has no LocalServer32 entry for it either, so that
    # fails and .NET starts dfsvc.exe itself and polls until the service is up;
    # Wine logs every failed attempt as "err:ole:create_server class ... not
    # registered". With the entry, COM starts dfsvc.exe on the first request and
    # waits for it: no failed attempts, and ClickOnce starts faster.
    local view fw
    log "Registering the ClickOnce service (dfsvc.exe) with COM"
    for view in 64 32; do
        fw=Framework; [ "$view" = 64 ] && fw=Framework64
        [ -f "$NET_DIR/$fw/v4.0.30319/dfsvc.exe" ] || die "dfsvc.exe not found in $fw"
        wine reg add "HKLM\\Software\\Classes\\CLSID\\$DFSVC_CLSID\\LocalServer32" \
            /ve /d "C:\\windows\\Microsoft.NET\\$fw\\v4.0.30319\\dfsvc.exe" \
            /f /reg:"$view" >/dev/null
    done
    wineserver -w
}

rundll32_config() {
    # wine.inf has wineboot call DllRegisterServer of mscoree.dll whenever Wine
    # changes. With .NET installed that is Microsoft's mscoree.dll, and inside
    # rundll32.exe (not a .NET program) it applies the legacy activation
    # policy, which only accepts .NET 2.0/3.5: it finds no version and shows
    # the "install .NET Framework" dialog (SHIM_NOVERSION_FOUND). A config
    # file lets rundll32.exe use .NET 4, as .NET documents for such hosts.
    local dir
    for dir in system32 syswow64; do
        dir="$WINEPREFIX/drive_c/windows/$dir"
        if [ ! -d "$dir" ] || [ -f "$dir/rundll32.exe.config" ]; then continue; fi
        printf '%s\r\n' '<?xml version="1.0"?>' '<configuration>' \
            '  <startup useLegacyV2RuntimeActivationPolicy="true">' \
            '    <supportedRuntime version="v4.0"/>' \
            '  </startup>' '</configuration>' > "$dir/rundll32.exe.config"
    done
}

update_wine_prefix() {
    # When the image brings a different Wine, the first wine command updates
    # the prefix from wine.inf; do it here so the log says so.
    local inf stamp
    inf="$(dirname "$(command -v wine)")/../share/wine/wine.inf"
    stamp="$(cat "$WINEPREFIX/.update-timestamp" 2>/dev/null || true)"
    case "$stamp" in disable*) return 0 ;; esac
    [ -f "$inf" ] && [ "${stamp%%[!0-9]*}" = "$(stat -c %Y "$inf")" ] && return 0
    log "Wine changed: updating the prefix"
    wine wineboot -u
    wineserver -w
}

upgrade_prefix() {
    local v
    v="$(prefix_version)"
    while [ "$v" -lt "$PREFIX_VERSION" ]; do
        v=$((v + 1))
        log "Upgrading prefix to version $v"
        "migrate_v$v"
        echo "$v" > "$VERSION_FILE"
    done
    rm -f "$WINEPREFIX/.mtgo-v2"
}

########################################################################
# Per-run settings
########################################################################

configure_session() {
    # Graphics driver (MTGO_DRIVER, set by mtgo.sh): wayland = Wine's native
    # Wayland driver with X11 as fallback; x11 = X11 only (XWayland on Wayland).
    #
    # Rendering (MTGO_RENDERER): WPF shows a black window when it draws through
    # Direct3D on Wine, so WPF's own software renderer is used (WPF's documented
    # DisableHWAcceleration switch) and wined3d keeps its default renderer.
    # MTGO_RENDERER=gdi restores the old setup (wined3d with 3D disabled).
    #
    # Wine picks these up when its session starts, so wait for that session to end.
    local drivers=x11 renderer='-' reg="$WINEPREFIX/.mtgo-session.reg"
    [ "${MTGO_DRIVER:-x11}" = wayland ] && drivers=wayland,x11
    case "${MTGO_RENDERER:-software}" in
        software) ;;
        gdi)      renderer='"gdi"' ;;
        *)        die "MTGO_RENDERER must be software or gdi." ;;
    esac
    log "Graphics driver: $drivers, renderer: ${MTGO_RENDERER:-software}"

    cat > "$reg" <<EOF
REGEDIT4

[HKEY_CURRENT_USER\\Software\\Wine\\Drivers]
"Graphics"="$drivers"

[HKEY_CURRENT_USER\\Software\\Wine\\Direct3D]
"renderer"=$renderer

[HKEY_CURRENT_USER\\Software\\Microsoft\\Avalon.Graphics]
"DisableHWAcceleration"=dword:00000001
EOF
    wine regedit /S "$(winepath -w "$reg")"
    wineserver -w
    rm -f "$reg"
}

tune_wpf() {
    # WPF flags that keep MTGO's UI from freezing / pinning a CPU core.
    find "$WINEPREFIX/drive_c/users" -path '*Apps/2.0*' -iname 'MTGO.exe.config' -exec sed -i -E \
      's/("(DisableAutomationPeer|PurgeAutomationEvents|DisableStylusInput|DisableTabletDevices)" value=")false/\1true/g' \
      {} + 2>/dev/null || true
}

########################################################################
# Running MTGO
########################################################################

# Is a process whose program name (argv[0], lowercased) matches $1 running?
proc_running() {
    local f name
    for f in /proc/[0-9]*/cmdline; do
        IFS= read -r -d '' name < "$f" 2>/dev/null || continue
        # shellcheck disable=SC2254 # $1 is a glob on purpose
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

prepare_prefix() {
    create_prefix
    rundll32_config
    update_wine_prefix
    upgrade_prefix
}

log_build() {
    local list=/opt/wine-mtgo/share/wine/mtgo-patches.txt
    log "Wine: $(wine --version 2>/dev/null), patches: $(tr '\n' ' ' < "$list" 2>/dev/null || echo unknown)"
    log "WINEDEBUG=$WINEDEBUG"
}

run_mtgo() {
    log_build
    prepare_prefix
    configure_session
    tune_wpf
    cd "$MTGO_DIR"

    if [ "${DEBUG:-0}" = 1 ]; then
        log "Debug log: /data/mtgo-debug.log"
        wine setup.exe 2>&1 | tee /data/mtgo-debug.log
    else
        wine setup.exe
    fi

    wait_for_mtgo
}

case "${1:-run}" in
    run)     run_mtgo ;;
    setup)   prepare_prefix ;;
    winecfg) prepare_prefix; configure_session; wine winecfg; wineserver -w ;;
    shell)   exec bash ;;
    *)       exec "$@" ;;
esac
