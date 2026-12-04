# Wine 11.23 + MTGO sound patches, packaged to run Magic: The Gathering Online.
#
#   docker build -t mtgo-wine:11.23 .
#
# Build args:
#   WINE_VERSION  Wine release tag to build (default 11.23)
#   WINE_GIT      Wine git repository (default: official WineHQ GitLab)

ARG UBUNTU=24.04

########################################################################
# Stage 1: build Wine with the patches applied
########################################################################
FROM ubuntu:${UBUNTU} AS build

ARG WINE_VERSION=11.23
ARG WINE_GIT=https://gitlab.winehq.org/wine/wine.git
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates git make gcc flex bison pkg-config \
        gcc-mingw-w64 g++-mingw-w64 gettext \
        libx11-dev libxext-dev libxrandr-dev libxi-dev libxcursor-dev \
        libxcomposite-dev libxinerama-dev libxfixes-dev libxrender-dev \
        libfreetype-dev libfontconfig-dev \
        libpulse-dev libasound2-dev \
        libgl-dev libvulkan-dev libdbus-1-dev libgnutls28-dev \
        libwayland-dev libwayland-bin libxkbcommon-dev libxkbregistry-dev libegl-dev \
    && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 --branch "wine-${WINE_VERSION}" "${WINE_GIT}" /src/wine

COPY patches/ /src/patches/
RUN cd /src/wine && for p in /src/patches/*.patch; do \
        echo "Applying $p"; git apply --verbose "$p" || exit 1; \
    done

RUN mkdir /src/build && cd /src/build \
    && ../wine/configure --prefix=/opt/wine-mtgo \
        --enable-archs=i386,x86_64 --disable-tests \
        --with-x --with-wayland --with-pulse --with-freetype --with-gnutls \
    && make -j"$(nproc)" \
    && make install \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-unix/winewayland.so \
    && rm -rf /opt/wine-mtgo/include /opt/wine-mtgo/share/man

########################################################################
# Stage 2: runtime image
########################################################################
FROM ubuntu:${UBUNTU}

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl cabextract unzip p7zip-full xz-utils \
        libx11-6 libxext6 libxrandr2 libxi6 libxcursor1 libxcomposite1 \
        libxinerama1 libxfixes3 libxrender1 \
        libfreetype6 libfontconfig1 fonts-dejavu-core \
        libpulse0 libasound2t64 \
        libgl1 libgl1-mesa-dri libvulkan1 mesa-vulkan-drivers \
        libdbus-1-3 libgnutls30t64 \
        libwayland-client0 libwayland-egl1 libxkbcommon0 libxkbregistry0 \
        libegl1 libegl-mesa0 \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL -o /usr/local/bin/winetricks \
        https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks \
    && chmod 755 /usr/local/bin/winetricks

COPY --from=build /opt/wine-mtgo /opt/wine-mtgo
COPY entrypoint.sh /usr/local/bin/mtgo-entrypoint
RUN chmod 755 /usr/local/bin/mtgo-entrypoint

ENV PATH=/opt/wine-mtgo/bin:$PATH \
    WINE=/opt/wine-mtgo/bin/wine \
    WINESERVER=/opt/wine-mtgo/bin/wineserver \
    WINEARCH=win64 \
    WINEPREFIX=/data/prefix \
    HOME=/data

VOLUME /data
ENTRYPOINT ["/usr/local/bin/mtgo-entrypoint"]
CMD ["run"]
