FROM debian:bookworm-slim

ARG VERSION="dev"

LABEL org.opencontainers.image.title="eBlockerOS 4 Enhanced (Unofficial)" \
      org.opencontainers.image.description="Unofficial community-enhanced eBlockerOS 4.0.3 multi-arch Docker container (amd64 & arm64) with 25 integrated stability, compatibility, and ad-blocking PRs." \
      org.opencontainers.image.source="https://github.com/jimmysofat6864/eBlocker-Enhanced" \
      org.opencontainers.image.version="${VERSION}"

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      tzdata \
      zstd \
      tar \
      iproute2 \
      iputils-ping \
      procps \
      util-linux \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /import
COPY eblocker-rootfs.tar.zst /import/eblocker-rootfs.tar.zst
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

VOLUME ["/eblocker-root"]

ENTRYPOINT ["/bin/sh", "/entrypoint.sh"]
