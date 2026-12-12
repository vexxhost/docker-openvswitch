# SPDX-FileCopyrightText: © 2025 VEXXHOST, Inc.
# SPDX-License-Identifier: Apache-2.0

ARG FROM=debian:13.5@sha256:d07d1b51c39f51188e60be9b64e6bf769fa94e187f092bc32b91305cfa34ba5a

FROM ${FROM} AS builder
WORKDIR /src
RUN apt-get update && \
    apt-get install --no-install-recommends -y \
        gcc \
        libarchive-dev \
        libbpf-dev \
        libbsd-dev \
        libc6-dev \
        libfdt-dev \
        libibverbs-dev \
        libisal-dev \
        libjansson-dev \
        libnuma-dev \
        libpcap-dev \
        libssl-dev \
        libunbound-dev \
        libxdp-dev \
        pkg-config \
        xz-utils

FROM builder AS dpdk
WORKDIR /src/dpdk
RUN apt-get update && \
    apt-get install --no-install-recommends -y \
        meson \
        python3-pyelftools
ARG DPDK_VERSION=23.11.7
ADD https://fast.dpdk.org/rel/dpdk-${DPDK_VERSION}.tar.xz /src
RUN --network=none tar -xf /src/dpdk-${DPDK_VERSION}.tar.xz -C /src/dpdk --strip-components=1 \
        && rm /src/dpdk-${DPDK_VERSION}.tar.xz
RUN --network=none \
    meson setup \
        --prefix=/usr \
        --libdir=lib/$(gcc -print-multiarch) \
        --buildtype=plain \
        -Ddisable_apps="*" \
        -Denable_libs="bbdev,bitratestats,bpf,cmdline,cryptodev,dmadev,gro,gso,hash,ip_frag,latencystats,member,meter,metrics,pcapng,pdump,security,stack,vhost" \
        -Denable_drivers="baseband/acc,bus/auxiliary,bus/pci,bus/vdev,bus/vmbus,common/iavf,common/mlx5,common/nfp,mempool/ring,net/bnxt,net/e1000,net/enic,net/failsafe,net/i40e,net/iavf,net/ice,net/ixgbe,net/mlx5,net/netvsc,net/nfp,net/qede,net/ring,net/tap,net/vdev_netvsc,net/vhost,net/virtio" \
        -Ddefault_library=static \
        -Dcpu_instruction_set=generic \
        -Dmax_ethports=1024 \
        -Dmax_numa_nodes=8 \
        build
RUN --network=none ninja -C build
RUN --network=none meson test -C build --suite fast-tests
RUN --network=none meson install -C build --destdir /out/dpdk

FROM builder AS ovs-source
WORKDIR /src/ovs
RUN apt-get update && \
    apt-get install --no-install-recommends -y \
        autoconf \
        automake \
        g++ \
        libcap-ng-dev \
        libtool \
        make \
        openssl \
        python3 \
        quilt
ARG OVS_COMMIT=afd0a6c522a0288e8120fe6c6c2617de4a1ca981
ADD https://github.com/openvswitch/ovs.git#${OVS_COMMIT} /src/ovs
COPY patches /patches
RUN --network=none \
    QUILT_PATCHES=/patches \
    QUILT_PC=/src/.pc \
    QUILT_PATCH_OPTS="--unified -p1" \
    quilt push -a --fuzz=0 --leave-rejects

# Use the oldest supported Neutron glibc and keep DPDK out of Python wheels.
FROM ubuntu:22.04@sha256:b000e69a50ff940390233025e7a337fb8469b509e2334fa4d018ac30f3e18cdb AS dev-build
RUN apt-get update && \
    apt-get install --no-install-recommends -y \
        autoconf automake build-essential libtool pkg-config python3-dev
WORKDIR /src/ovs
COPY --from=ovs-source /src/ovs/ .
RUN --network=none ./boot.sh
RUN --network=none ./configure --prefix=/usr --disable-ssl CFLAGS='-O2 -fPIC'
RUN --network=none \
    make include/odp-netlink.h include/odp-netlink-macros.h lib/ovsdb-server-idl.h lib/vswitch-idl.h && \
    make -j$(nproc) lib/libopenvswitch.la && \
    make install-openvswitchincludeHEADERS install-openflowincludeHEADERS DESTDIR=/out && \
    install -Dm644 lib/.libs/libopenvswitch.a /out/usr/lib/libopenvswitch.a

# Link against only the exported files and catch unresolved symbols at import.
RUN --network=none \
    mkdir -p /tmp/ovs && \
    cc -shared -fPIC $(python3-config --includes) -I/out/usr/include \
        python/ovs/_json.c -L/out/usr/lib -lopenvswitch -o /tmp/ovs/_json.so && \
    cd /tmp && \
    python3 -c 'from ovs import _json; p = _json.Parser(); p.feed("[42]"); assert p.finish() == [42]'

FROM scratch AS dev
COPY --from=dev-build /out/ /

FROM ovs-source AS openvswitch
RUN --network=none ./boot.sh
COPY --from=dpdk /out/dpdk /
RUN --network=none \
    ./configure \
        --prefix=/usr \
        --localstatedir=/var \
        --sysconfdir=/etc \
        --with-dpdk=static
RUN --network=none make -j$(nproc)
RUN --network=none make check TESTSUITEFLAGS=-j$(nproc)
RUN --network=none make install DESTDIR=/out/ovs

FROM ${FROM} AS runtime
ARG TARGETARCH
ARG TARGETOS
ADD --chmod=755 https://github.com/krallin/tini/releases/download/v0.19.0/tini-${TARGETARCH} /tini
RUN groupadd -r -g 42424 openvswitch && \
    useradd -r -g openvswitch -u 42424 openvswitch
RUN apt-get update && \
    apt-get install --no-install-recommends -y \
        iproute2 \
        iptables \
        jq \
        libarchive13t64 \
        libatomic1 \
        libbpf1 \
        libbsd0 \
        libc6 \
        libfdt1 \
        libibverbs-dev \
        libisal2 \
        libjansson4 \
        libnuma1 \
        libpcap0.8t64 \
        libssl3t64 \
        libunbound8 \
        libxdp1 \
        python3-netifaces \
        tcpdump && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*
ARG OVSINIT_VERSION=0.3.0
ADD --chmod=755 https://github.com/vexxhost/ovsinit/releases/download/v${OVSINIT_VERSION}/ovsinit_v${OVSINIT_VERSION}_${TARGETOS}_${TARGETARCH} /usr/bin/ovsinit
COPY --from=openvswitch /out/ovs /
