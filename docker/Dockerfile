# One build context for the ASIC runner, simulator and PDF renderer.
FROM docker:29-cli AS docker-cli
FROM verilator/verilator:v5.054 AS verilator

FROM debian:trixie-slim AS base
ENV LANG=C.UTF-8
WORKDIR /work

FROM base AS syn
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates g++ make python3 \
    && rm -rf /var/lib/apt/lists/*
ENV PYTHONUNBUFFERED=1

# The upstream sv2v release binary is x86-64. Build this target with --platform linux/amd64.
FROM base AS sv2v-download
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /tmp/sv2v.zip https://github.com/zachjs/sv2v/releases/download/v0.0.13/sv2v-Linux.zip \
    && echo '552799a1d76cd177b9b4cc63a3e77823a3d2a6eb4ec006569288abeff28e1ff8  /tmp/sv2v.zip' | sha256sum -c - \
    && unzip -j /tmp/sv2v.zip sv2v-Linux/sv2v sv2v-Linux/LICENSE sv2v-Linux/NOTICE -d /sv2v

FROM base AS sv2v
COPY --from=sv2v-download /sv2v/sv2v /usr/local/bin/sv2v
COPY --from=sv2v-download /sv2v/LICENSE /sv2v/NOTICE /usr/share/doc/sv2v/

FROM base AS spike
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates device-tree-compiler g++ git make \
    && rm -rf /var/lib/apt/lists/*
ARG SPIKE_REV=7d673bdd2582a39e39d128167c80d0e068124f5d
ARG SPIKE_JOBS=6
RUN git init /tmp/spike \
    && git -C /tmp/spike fetch --depth=1 https://github.com/riscv-software-src/riscv-isa-sim.git "$SPIKE_REV" \
    && git -C /tmp/spike checkout --detach FETCH_HEAD \
    && git -C /tmp/spike submodule update --init --recursive --depth=1 \
    && mkdir /tmp/spike/build \
    && cd /tmp/spike/build \
    && CFLAGS=-O2 CXXFLAGS=-O2 ../configure --prefix=/opt/riscv --without-boost --without-boost-asio \
    && make -j"$SPIKE_JOBS" install \
    && rm -rf /tmp/spike

FROM spike AS riscv-tests
ARG RISCV_TESTS_REV=7cd98fb4c6c96ef2b9c98f232a3538d444eb089e
RUN git init /opt/riscv-tests \
    && git -C /opt/riscv-tests fetch --depth=1 https://github.com/riscv-software-src/riscv-tests.git "$RISCV_TESTS_REV" \
    && git -C /opt/riscv-tests checkout --detach FETCH_HEAD \
    && git -C /opt/riscv-tests submodule update --init --depth=1 env

FROM base AS riscv-c-headers
# The benchmarks use the project's bare-metal runtime. They only need libc headers.
RUN apt-get update \
    && cd /tmp \
    && apt-get download picolibc-riscv64-unknown-elf \
    && dpkg-deb --fsys-tarfile picolibc-riscv64-unknown-elf_*.deb \
       | tar -x ./usr/lib/picolibc/riscv64-unknown-elf/include ./usr/share/doc/picolibc-riscv64-unknown-elf/copyright \
    && rm -rf /var/lib/apt/lists/* picolibc-riscv64-unknown-elf_*.deb

FROM base AS sim
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates ccache device-tree-compiler g++ gcc-riscv64-unknown-elf git liblz4-dev make perl python3 python3-yaml zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx
COPY --from=spike /opt/riscv /opt/riscv
COPY --from=riscv-tests /opt/riscv-tests/benchmarks /opt/riscv-tests/benchmarks
COPY --from=riscv-tests /opt/riscv-tests/env /opt/riscv-tests/env
COPY --from=riscv-tests /opt/riscv-tests/isa /opt/riscv-tests/isa
COPY --from=riscv-tests /opt/riscv-tests/LICENSE /opt/riscv-tests/LICENSE
COPY --from=riscv-c-headers /tmp/usr/lib/picolibc/riscv64-unknown-elf/include /opt/riscv-headers
COPY --from=riscv-c-headers /tmp/usr/share/doc/picolibc-riscv64-unknown-elf/copyright /usr/share/doc/picolibc-riscv64-unknown-elf/copyright
COPY --from=verilator /usr/local/bin/verilator /usr/local/bin/verilator_bin /usr/local/bin/
COPY --from=verilator /usr/local/share/verilator /usr/local/share/verilator
ENV RV=/opt/riscv CROSS=/usr/bin/riscv64-unknown-elf- BAREMETAL_CPPFLAGS="-isystem /opt/riscv-headers"

FROM sim AS sim-coremark
ARG COREMARK_REV=96a71e474305e2ba177bcc5427a46f5429582bc8
RUN git init /opt/coremark \
    && git -C /opt/coremark fetch --depth=1 https://github.com/eembc/coremark.git "$COREMARK_REV" \
    && git -C /opt/coremark checkout --detach FETCH_HEAD \
    && rm -rf /opt/coremark/.git
ENV CM_BUNDLED_SRC=/opt/coremark

FROM sim AS newlib-build
RUN apt-get update && apt-get install -y --no-install-recommends newlib-source xz-utils \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /tmp/newlib-src /tmp/newlib-build \
    && tar -xf /usr/src/newlib/newlib-*.tar.xz --strip-components=1 -C /tmp/newlib-src \
    && cd /tmp/newlib-build \
    && CFLAGS_FOR_TARGET='-O2 -march=rv64gc -mabi=lp64d -mcmodel=medany' \
       /tmp/newlib-src/configure --target=riscv64-unknown-elf --prefix=/opt/newlib \
        --disable-multilib --disable-newlib-supplied-syscalls --enable-newlib-io-long-long \
    && make -j8 MAKEINFO=true \
    && make install MAKEINFO=true

FROM sim AS sim-newlib
COPY --from=newlib-build /opt/newlib/riscv64-unknown-elf /opt/newlib
COPY --from=newlib-build /usr/share/doc/newlib-source/copyright /usr/share/doc/newlib/copyright
ENV NEWLIB_FLAGS="-isystem /opt/newlib/include -L/opt/newlib/lib" EMB_INC=/opt/newlib/include

FROM sim-newlib AS sim-coremark-pro
ARG COREMARK_PRO_REV=4832cc67b0926c7a80a4b7ce0ce00f4640ea6bec
RUN git init /opt/coremark-pro \
    && git -C /opt/coremark-pro fetch --depth=1 https://github.com/eembc/coremark-pro.git "$COREMARK_PRO_REV" \
    && git -C /opt/coremark-pro checkout --detach FETCH_HEAD \
    && rm -rf /opt/coremark-pro/.git
ENV CMP_BUNDLED_SRC=/opt/coremark-pro

FROM sim AS sim-zephyr
RUN apt-get update && apt-get install -y --no-install-recommends cmake ninja-build python3-venv \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/zephyr-venv \
    && /opt/zephyr-venv/bin/pip install --no-cache-dir pyelftools PyYAML jsonschema packaging anytree intelhex semver
ENV ZVENV=/opt/zephyr-venv

FROM ruby:3.3.6-slim-bookworm AS pdf
RUN gem install --no-document asciidoctor-pdf -v 2.3.27
ENV LANG=C.UTF-8
WORKDIR /work/docs
