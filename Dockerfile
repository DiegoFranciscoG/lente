# LENTE: build, test and runtime images.
# Versions and hashes of the toolchain live in toolchain.env.
#
#   docker build -t lente .                     # runtime image
#   docker build --target test -t lente-test .  # full test suite

ARG DEBIAN_IMAGE=debian:13.7-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2

# ---------------------------------------------------------------------------
# toolchain: Zig, binutils to cross-check results and the Lua sources cached
# ---------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS toolchain

# binutils cross-check the ELF map and the disassembler; kcov measures coverage.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils \
      binutils-x86-64-linux-gnu binutils-aarch64-linux-gnu kcov \
 && rm -rf /var/lib/apt/lists/*

COPY toolchain.env scripts/install-zig.sh scripts/seed-lua.sh /opt/toolchain/
RUN sh /opt/toolchain/install-zig.sh /opt/toolchain/toolchain.env /opt/zig
ENV PATH=/opt/zig:${PATH}

RUN useradd --create-home --uid 10001 --shell /usr/sbin/nologin lente
USER lente
WORKDIR /home/lente
RUN sh /opt/toolchain/seed-lua.sh /opt/toolchain/toolchain.env
