# BepInEx loader plus the server-side plugins, staged here so the runtime image needs
# no network and no unzip. Every package is pinned by version AND sha256: Thunderstore
# lets an author re-upload a version in place, and whatever lands here runs as server
# code. To update one, bump its version and its hash together.
FROM ubuntu:24.04 AS mods
ARG BEPINEX_VERSION=5.4.2351
ARG BEPINEX_SHA256=bce631497976a93977ceb08e166712e6c31d15244956f89f17df092a9b62e29f
ARG JOTUNN_VERSION=2.30.2
ARG JOTUNN_SHA256=8aae92da2be0eb6820cd4cf57e2f6c1d6ad0d738d4915966e7c3d7a94e9a9b0f
ARG NPS_VERSION=1.15.0
ARG NPS_SHA256=834f443aef55de903362fab80e78d94fee5529cad5926ab665bc722cee9f779e

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl unzip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/mods
RUN set -eu; \
    fetch() { curl -fsSL -o "$1" "$2"; printf '%s  %s\n' "$3" "$1" | sha256sum -c -; }; \
    fetch bepinex.zip "https://thunderstore.io/package/download/denikson/BepInExPack_Valheim/${BEPINEX_VERSION}/" "${BEPINEX_SHA256}"; \
    fetch jotunn.zip  "https://thunderstore.io/package/download/ValheimModding/Jotunn/${JOTUNN_VERSION}/"        "${JOTUNN_SHA256}"; \
    fetch nps.zip     "https://thunderstore.io/package/download/MidnightMods/NetworkPerformanceSystem/${NPS_VERSION}/" "${NPS_SHA256}"

# Lay the files out exactly as they must sit next to valheim_server.x86_64, so the
# entrypoint only has to copy this tree in. winhttp.dll and the .dylib are the
# Windows/macOS halves of the pack and would never be loaded here.
RUN set -eu; \
    mkdir -p /out/BepInEx/plugins; \
    unzip -q bepinex.zip -d pack; \
    cp -a pack/BepInExPack_Valheim/BepInEx/core   /out/BepInEx/core; \
    cp -a pack/BepInExPack_Valheim/BepInEx/config /out/BepInEx/config; \
    cp -a pack/BepInExPack_Valheim/doorstop_libs  /out/doorstop_libs; \
    rm -f /out/doorstop_libs/*.dylib; \
    # Plugin zips are zipped on Windows, so their entries are named "plugins\Name.dll".
    # Extracting them would translate those paths and make unzip exit 1 on its warning;
    # -p streams one named member to stdout instead, which also pins exactly which DLL
    # each package is allowed to contribute.
    unzip -p jotunn.zip 'plugins*Jotunn.dll' > /out/BepInEx/plugins/Jotunn.dll; \
    unzip -p nps.zip 'plugins*NetworkPerformanceSystem.dll' > /out/BepInEx/plugins/NetworkPerformanceSystem.dll; \
    test -f /out/BepInEx/core/BepInEx.Preloader.dll; \
    test -f /out/doorstop_libs/libdoorstop_x64.so; \
    test -s /out/BepInEx/plugins/Jotunn.dll; \
    test -s /out/BepInEx/plugins/NetworkPerformanceSystem.dll

FROM steamcmd/steamcmd:ubuntu-24

# Valheim dedicated server: Steam app 896660, runs against the client's app id (892970).
ENV DEBIAN_FRONTEND=noninteractive

# upgrade: the steamcmd base lags Ubuntu's security pocket (libc6, apt, dbus CVEs).
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        libatomic1 \
        libpulse0 \
        # libparty.so (PlayFab Party, used by -crossplay) links against this; without
        # it the plugin fails to load and the server never gets a join code.
        libpulse-mainloop-glib0 \
        tini \
    && rm -rf /var/lib/apt/lists/*

# Ubuntu 24.04 ships a stock `ubuntu` user squatting on uid 1000; drop it so the
# server owns 1000 and bind-mounted ./data is writable by a normal host user.
RUN userdel -r ubuntu 2>/dev/null || true \
    && useradd -m -u 1000 -s /bin/bash valheim \
    && mkdir -p /valheim /config \
    && chown -R valheim:valheim /valheim /config

COPY --chown=valheim:valheim entrypoint.sh mkworld.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/mkworld.sh

# Inert unless BEPINEX=true: the entrypoint copies this into the install dir.
COPY --from=mods --chown=valheim:valheim /out /opt/bepinex

USER valheim
# The base image bakes HOME=/root, which a non-root USER cannot write — steamcmd
# stores its state under $HOME and dies on the first mkdir without this.
ENV HOME=/home/valheim
VOLUME ["/config"]
EXPOSE 2456/udp 2457/udp

# tini reaps the steamcmd children the server leaves behind.
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
