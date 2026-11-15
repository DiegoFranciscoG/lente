# LENTE: toolchain, build, test, coverage and runtime images.
# Versions and hashes of the toolchain live in toolchain.env.
#
#   docker build -t lente .                       the tool, with sample files
#   docker build --target test .                  every check; fails if any does
#   docker build --target coverage -t lente-cov . && \
#     docker run --rm --security-opt seccomp=unconfined lente-cov
#                                                 line coverage (kcov uses ptrace)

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

# ---------------------------------------------------------------------------
# source: the project, with every pinned dependency already fetched
# ---------------------------------------------------------------------------
FROM toolchain AS source

WORKDIR /home/lente/lente
# Dependencies first, so editing the code does not fetch them again.
COPY --chown=lente:lente build.zig build.zig.zon ./
RUN zig build --fetch=all
COPY --chown=lente:lente . .

# ---------------------------------------------------------------------------
# build: the release binary, the C library and the sample targets
# ---------------------------------------------------------------------------
FROM source AS build

RUN zig build -Doptimize=ReleaseSafe --prefix /home/lente/out \
 && zig build samples -Doptimize=ReleaseSafe --prefix /home/lente/out

# ---------------------------------------------------------------------------
# test: every check of the project; the image only builds if all of them pass
# ---------------------------------------------------------------------------
FROM source AS test

# Unit and integration tests (T-01, T-04, T-06, T-07, T-08, T-09, T-11).
RUN zig build test --summary all
# ELF map against readelf (T-05), end-to-end checks of the command line,
# the engine embedded on its own (T-10) and performance (T-12).
RUN zig build elf-check cli-check lib-check perf
# A short fuzzing session over every parser (T-03). The integrated fuzzer
# needs the LLVM backend, hence the optimised build.
RUN zig build test --fuzz=100K -Doptimize=ReleaseSafe

# ---------------------------------------------------------------------------
# coverage: run with --security-opt seccomp=unconfined (kcov uses ptrace)
# ---------------------------------------------------------------------------
FROM source AS coverage

CMD ["zig", "build", "coverage", "--prefix", "/home/lente/out"]

# ---------------------------------------------------------------------------
# runtime: the tool, the sample files and the practice lab, nothing else
# ---------------------------------------------------------------------------
FROM ${DEBIAN_IMAGE} AS runtime

# The base is pinned by digest; the security updates Debian has published
# since then are applied on top, so the image ships no issue with a fix.
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 10001 --shell /usr/sbin/nologin lente

COPY --from=build /home/lente/out/bin/lente /usr/local/bin/lente
COPY --from=build /home/lente/out/samples /opt/lente/samples
COPY samples/tiles.mfmt samples/album.larc /opt/lente/samples/
COPY lab /opt/lente/lab
COPY maps /opt/lente/maps
COPY LICENSE THIRD-PARTY-NOTICES.md /opt/lente/
COPY scripts/demo.sh /usr/local/bin/lente-demo

# UTF-8, so the workshop draws its lines and symbols.
ENV LANG=C.UTF-8
USER lente
WORKDIR /work

# A command-line tool: the check confirms the binary starts and finds its parts.
HEALTHCHECK --interval=30s --timeout=5s --retries=3 CMD ["lente", "version"]
ENTRYPOINT ["lente"]
CMD ["help"]
