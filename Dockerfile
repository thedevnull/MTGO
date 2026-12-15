# Wine 11.23 + MTGO sound patches, packaged to run Magic: The Gathering Online.
#
#   ./mtgo.sh build     compile Wine here (stage "wine-build", takes a while)
#   ./mtgo.sh install   use the prebuilt Wine from the GitHub release (stage "wine-prebuilt")
#
# Build args:
#   WINE_SOURCE   build (default) or prebuilt
#   WINE_VERSION  Wine release tag to build (default 11.23)
#   WINE_GIT      Wine git repository (default: official WineHQ GitLab)
#   WINE_PREBUILT_URL  URL of the prebuilt wine-mtgo-*.tar.xz (its .sha256 must sit next to it)

ARG UBUNTU=24.04
ARG WINE_SOURCE=build

########################################################################
# Wine compiled from source with the patches applied
########################################################################
FROM ubuntu:${UBUNTU} AS wine-build

ARG WINE_VERSION=11.23
ARG WINE_GIT=https://gitlab.winehq.org/wine/wine.git
ARG DEBIAN_FRONTEND=noninteractive
# Docker's classic builder (no BuildKit) builds every stage, also this one for
# ./mtgo.sh install, which uses the prebuilt Wine: then every step is skipped.
ARG WINE_SOURCE

RUN if [ "$WINE_SOURCE" = prebuilt ]; then exit 0; fi; apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates git make gcc flex bison pkg-config \
        gcc-mingw-w64 g++-mingw-w64 gettext \
        libx11-dev libxext-dev libxrandr-dev libxi-dev libxcursor-dev \
        libxcomposite-dev libxinerama-dev libxfixes-dev libxrender-dev \
        libfreetype-dev libfontconfig-dev \
        libpulse-dev libasound2-dev \
        libgl-dev libvulkan-dev libdbus-1-dev libgnutls28-dev \
        libwayland-dev libwayland-bin libxkbcommon-dev libxkbregistry-dev libegl-dev \
        libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libusb-1.0-0-dev \
    && rm -rf /var/lib/apt/lists/*

RUN if [ "$WINE_SOURCE" = prebuilt ]; then exit 0; fi; git clone --depth 1 --branch "wine-${WINE_VERSION}" "${WINE_GIT}" /src/wine

COPY patches/ /src/patches/
RUN if [ "$WINE_SOURCE" = prebuilt ]; then exit 0; fi; cd /src/wine && for p in /src/patches/*.patch; do \
        echo "Applying $p"; git apply --verbose "$p" || exit 1; \
    done

RUN if [ "$WINE_SOURCE" = prebuilt ]; then exit 0; fi; mkdir /src/build && cd /src/build \
    && ../wine/configure --prefix=/opt/wine-mtgo \
        --enable-archs=i386,x86_64 --disable-tests \
        --with-x --with-wayland --with-pulse --with-freetype --with-gnutls \
        --with-gstreamer --with-usb \
    && make -j"$(nproc)" \
    && make install \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-unix/winewayland.so \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-unix/winegstreamer.so \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-windows/wineusb.sys \
    && rm -rf /opt/wine-mtgo/include /opt/wine-mtgo/share/man

# Record which patches this Wine has; the entrypoint logs it at start.
RUN if [ "$WINE_SOURCE" = prebuilt ]; then exit 0; fi; (cd /src/patches && ls *.patch) > /opt/wine-mtgo/share/wine/mtgo-patches.txt

########################################################################
# Prebuilt Wine from the GitHub release (same build as above)
########################################################################
FROM ubuntu:${UBUNTU} AS wine-prebuilt

ARG WINE_PREBUILT_URL
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
    && rm -rf /var/lib/apt/lists/*

# Docker's classic builder (no BuildKit) builds every stage, also this one when
# it is not used: then there is no URL and the stage is left empty.
RUN if [ -z "${WINE_PREBUILT_URL}" ]; then \
        echo "WINE_PREBUILT_URL not set: prebuilt stage not used"; mkdir -p /opt/wine-mtgo; exit 0; \
    fi \
    && cd /tmp \
    && file="${WINE_PREBUILT_URL##*/}" \
    && curl -fL --retry 3 -o "$file" "${WINE_PREBUILT_URL}" \
    && curl -fL --retry 3 -o "$file.sha256" "${WINE_PREBUILT_URL}.sha256" \
    && sha256sum -c "$file.sha256" \
    && tar -xJf "$file" -C /opt \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-unix/winewayland.so \
    && test -f /opt/wine-mtgo/lib/wine/x86_64-unix/winegstreamer.so \
    && rm -f "$file" "$file.sha256"

########################################################################
# Runtime image
########################################################################
FROM wine-${WINE_SOURCE} AS wine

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
        libusb-1.0-0 libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 \
        gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-libav \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL -o /usr/local/bin/winetricks \
        https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks \
    && chmod 755 /usr/local/bin/winetricks

COPY --from=wine /opt/wine-mtgo /opt/wine-mtgo
RUN test -x /opt/wine-mtgo/bin/wine \
    || { echo "No Wine in the image: use ./mtgo.sh build or ./mtgo.sh install"; exit 1; }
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
