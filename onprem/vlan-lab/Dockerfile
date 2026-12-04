FROM debian:bookworm-slim

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash bzip2 ca-certificates curl iproute2 iputils-ping procps python3 \
        qemu-system-x86 qemu-utils tcpdump util-linux \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /lab
ENTRYPOINT ["/lab/entrypoint.sh"]
