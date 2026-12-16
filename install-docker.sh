#!/usr/bin/env bash
# Installs Docker, starts it, and lets your user run it without sudo.
#
#   ./install-docker.sh
#
# Supported: Arch and derivatives (CachyOS, EndeavourOS, Manjaro), Debian,
# Ubuntu and derivatives (Mint, Pop!_OS) and Fedora.
#   Arch:           distribution packages (pacman)
#   Debian/Ubuntu:  Docker's official repository, or the distribution's
#                   docker.io if that repository has no build for your release
#   Fedora:         Docker's official repository, or the distribution's
#                   moby-engine if that repository has no build for your release
#
# Being in the "docker" group gives root-equivalent access to this machine.
# Podman (rootless, no group needed) is an alternative; mtgo.sh prefers it
# when it is installed.
set -euo pipefail

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    command -v sudo >/dev/null || { echo "This script needs sudo (or run it as root)." >&2; exit 1; }
    SUDO=sudo
fi
TARGET_USER="${SUDO_USER:-$(id -un)}"

[ -r /etc/os-release ] || { echo "Cannot detect the distribution (/etc/os-release is missing)." >&2; exit 1; }
# shellcheck disable=SC1091
. /etc/os-release
ids=" ${ID:-} ${ID_LIKE:-} "
is_like() { case "$ids" in *" $1 "*) return 0 ;; esac; return 1; }

install_arch() {
    # -Syu: Arch does not support partial upgrades, so update the system too
    $SUDO pacman -Syu --needed docker docker-compose docker-buildx containerd
}

install_debian() {
    local repo codename
    if is_like ubuntu; then
        repo=ubuntu
        codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    else
        repo=debian
        codename="${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}"
    fi

    $SUDO apt-get update
    $SUDO apt-get install -y ca-certificates curl

    if [ -n "$codename" ] &&
       curl -fsSL "https://download.docker.com/linux/$repo/dists/$codename/Release" >/dev/null 2>&1; then
        echo "Using Docker's repository ($repo $codename)."
        $SUDO install -m 0755 -d /etc/apt/keyrings
        $SUDO curl -fsSL "https://download.docker.com/linux/$repo/gpg" -o /etc/apt/keyrings/docker.asc
        $SUDO chmod a+r /etc/apt/keyrings/docker.asc
        $SUDO tee /etc/apt/sources.list.d/docker.sources >/dev/null <<SRC
Types: deb
URIs: https://download.docker.com/linux/$repo
Suites: $codename
Components: stable
Signed-By: /etc/apt/keyrings/docker.asc
SRC
        $SUDO apt-get update
        $SUDO apt-get install -y docker-ce docker-ce-cli containerd.io \
            docker-buildx-plugin docker-compose-plugin
    else
        echo "Docker's repository has no packages for $repo '${codename:-?}'; using the distribution's docker.io."
        $SUDO apt-get install -y docker.io
        $SUDO apt-get install -y docker-compose-v2 2>/dev/null ||
            $SUDO apt-get install -y docker-compose 2>/dev/null || true
    fi
}

install_fedora() {
    local repofile=/etc/yum.repos.d/docker-ce.repo
    local probe
    probe="https://download.docker.com/linux/fedora/${VERSION_ID:-0}/$(uname -m)/stable/repodata/repomd.xml"

    if curl -fsSL "$probe" >/dev/null 2>&1; then
        echo "Using Docker's repository (Fedora ${VERSION_ID})."
        [ -f "$repofile" ] ||
            curl -fsSL https://download.docker.com/linux/fedora/docker-ce.repo | $SUDO tee "$repofile" >/dev/null
        $SUDO dnf -y install docker-ce docker-ce-cli containerd.io \
            docker-buildx-plugin docker-compose-plugin
    else
        echo "Docker's repository has no packages for Fedora ${VERSION_ID:-?} yet; using Fedora's moby-engine."
        $SUDO dnf -y install moby-engine docker-compose
    fi
}

# BuildKit, through the buildx plugin: mtgo.sh builds with "docker buildx".
# Also run when Docker was already installed, which may be without it.
buildx_ok() { docker buildx version >/dev/null 2>&1; }
install_buildx() {
    buildx_ok && return 0
    echo "Installing Docker's buildx plugin (BuildKit)."
    if is_like arch; then
        $SUDO pacman -Syu --needed docker-buildx
    elif is_like debian || is_like ubuntu; then
        $SUDO apt-get update
        # docker-buildx-plugin comes with Docker's repository, docker-buildx
        # with the distribution's docker.io
        $SUDO apt-get install -y docker-buildx-plugin 2>/dev/null ||
            $SUDO apt-get install -y docker-buildx
    elif is_like fedora; then
        # docker-buildx-plugin: Docker's repository; docker-buildx: Fedora's
        # package for moby-engine (Fedora 41 and later)
        $SUDO dnf -y install docker-buildx-plugin 2>/dev/null ||
            $SUDO dnf -y install docker-buildx
    fi
    if ! buildx_ok; then
        echo "Could not install Docker's buildx plugin; install it with your package manager" >&2
        echo "(docker-buildx or docker-buildx-plugin), then run ./mtgo.sh build." >&2
        exit 1
    fi
}

if command -v docker >/dev/null; then
    echo "Docker is already installed: $(docker --version)"
elif is_like arch; then
    install_arch
elif is_like debian || is_like ubuntu; then
    install_debian
elif is_like fedora; then
    install_fedora
else
    echo "Unsupported distribution: ${PRETTY_NAME:-$ID}." >&2
    echo "Install Docker or Podman with your package manager, then run ./mtgo.sh build." >&2
    exit 1
fi

install_buildx
echo "buildx: $(docker buildx version)"

# Start the daemon now and at every boot
if command -v systemctl >/dev/null && [ -d /run/systemd/system ]; then
    $SUDO systemctl enable --now docker
else
    echo "systemd not found: start the Docker daemon yourself (e.g. sudo service docker start)." >&2
fi

# Let the user run docker without sudo
if [ "$TARGET_USER" != root ]; then
    $SUDO groupadd -f docker
    if id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx docker; then
        echo "$TARGET_USER is already in the docker group."
    else
        $SUDO usermod -aG docker "$TARGET_USER"
        echo "Added $TARGET_USER to the docker group."
    fi
    if ! id -nG | tr ' ' '\n' | grep -qx docker; then
        echo
        echo "mtgo.sh picks up the new group by itself, so you can go on with:"
        echo "    ./mtgo.sh build"
        echo "To use 'docker' directly in other terminals, log out and back in (or reboot)."
    fi
fi

echo "Docker is ready."
