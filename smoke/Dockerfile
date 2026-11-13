# Smoke test for the LENTE toolchain (phase F1).
# Every external input is pinned by version and verified by hash.
# Build:  docker build -t lente-smoke:f1 smoke
# Run:    docker run --rm lente-smoke:f1

ARG DEBIAN_IMAGE=debian:13.7-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2

# ---------------------------------------------------------------------------
# toolchain: Zig, a static Capstone and the Lua sources in the Zig cache
# ---------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS toolchain

ARG TARGETARCH
ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256_AMD64=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
ARG ZIG_SHA256_ARM64=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795
ARG CAPSTONE_VERSION=5.0.9
ARG CAPSTONE_SHA256=0619da31af08152600af95c481527ef6d756c0a8404fca7544a4fdf6dfc2c0f9
ARG LUA_VERSION=5.5.1
ARG LUA_SHA256=1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce
# Hash the zlua package declares for its Lua 5.5 dependency.
ARG LUA_ZIG_HASH=N-V-__8AAPqeFQDipy0CdI6MKBmwYYarybBTO3IIJPrSzH_w
# lua.org resets non-browser connections on some networks; the PUC-Rio mirror
# serves the same tarball and the checksum above is the one lua.org publishes.
ARG LUA_BASE_URL=https://www.tecgraf.puc-rio.br/lua/mirror/ftp

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils make cmake gcc g++ libc6-dev \
 && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    case "${TARGETARCH}" in \
      amd64) zig_arch=x86_64;  zig_sha="${ZIG_SHA256_AMD64}" ;; \
      arm64) zig_arch=aarch64; zig_sha="${ZIG_SHA256_ARM64}" ;; \
      *) echo "unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSLo /tmp/zig.tar.xz \
      "https://ziglang.org/download/${ZIG_VERSION}/zig-${zig_arch}-linux-${ZIG_VERSION}.tar.xz"; \
    echo "${zig_sha}  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm /tmp/zig.tar.xz
ENV PATH=/opt/zig:${PATH}

# Only the two architectures LENTE disassembles are compiled in.
RUN set -eu; \
    curl -fsSLo /tmp/capstone.tar.gz \
      "https://github.com/capstone-engine/capstone/archive/refs/tags/${CAPSTONE_VERSION}.tar.gz"; \
    echo "${CAPSTONE_SHA256}  /tmp/capstone.tar.gz" | sha256sum -c -; \
    mkdir -p /tmp/capstone; \
    tar -xzf /tmp/capstone.tar.gz -C /tmp/capstone --strip-components=1; \
    cmake -S /tmp/capstone -B /tmp/capstone/build \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/opt/capstone \
      -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DBUILD_SHARED_LIBS=OFF \
      -DCAPSTONE_BUILD_TESTS=OFF \
      -DCAPSTONE_BUILD_CSTOOL=OFF \
      -DCAPSTONE_ARCHITECTURE_DEFAULT=OFF \
      -DCAPSTONE_X86_SUPPORT=ON \
      -DCAPSTONE_ARM64_SUPPORT=ON; \
    cmake --build /tmp/capstone/build --parallel "$(nproc)"; \
    cmake --install /tmp/capstone/build; \
    rm -rf /tmp/capstone /tmp/capstone.tar.gz

RUN useradd --create-home --uid 10001 --shell /usr/sbin/nologin lente
USER lente
WORKDIR /home/lente

# Seed the Zig package cache with the verified Lua sources so the build never
# has to reach lua.org. Packages are content-addressed: same files, same hash.
# The unpacked tree is fetched instead of the tarball because with Zig 0.17.1
# `zig fetch <tarball>` caches an archive that later fails its own hash check.
RUN set -eu; \
    curl -fsSLo /tmp/lua.tar.gz "${LUA_BASE_URL}/lua-${LUA_VERSION}.tar.gz"; \
    echo "${LUA_SHA256}  /tmp/lua.tar.gz" | sha256sum -c -; \
    mkdir /tmp/lua; \
    tar -xzf /tmp/lua.tar.gz -C /tmp/lua --strip-components=1; \
    test "$(zig fetch /tmp/lua)" = "${LUA_ZIG_HASH}"; \
    rm -rf /tmp/lua /tmp/lua.tar.gz

# ---------------------------------------------------------------------------
# build: unit tests, a short fuzzing session and the release binaries
# ---------------------------------------------------------------------------
FROM toolchain AS build

COPY --chown=lente:lente . /home/lente/smoke
WORKDIR /home/lente/smoke

# The integrated fuzzer needs the LLVM backend, hence the optimized mode.
RUN zig build test --summary all -Dcapstone=/opt/capstone \
 && zig build test --fuzz=50K -Doptimize=ReleaseSafe -Dcapstone=/opt/capstone \
 && zig build -Doptimize=ReleaseSafe -Dcapstone=/opt/capstone --prefix /home/lente/out

# ---------------------------------------------------------------------------
# smoke: the binaries plus binutils to cross-check them, nothing else
# ---------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS smoke

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      binutils-x86-64-linux-gnu binutils-aarch64-linux-gnu \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 10001 --shell /usr/sbin/nologin lente

USER lente
WORKDIR /home/lente/smoke
COPY --from=build --chown=lente:lente /home/lente/out/bin ./bin
COPY --chown=lente:lente scripts ./scripts
COPY --chown=lente:lente run-smoke.sh ./

# One-shot container: it runs the checks and exits, so there is nothing to probe.
HEALTHCHECK NONE
CMD ["sh", "./run-smoke.sh"]
