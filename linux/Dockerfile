# Cross-build environment for the Linux image and for synthesis.
FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
      gcc-riscv64-linux-gnu libc6-dev-riscv64-cross binutils-riscv64-linux-gnu \
      gcc libc6-dev make bc flex bison perl python3 xz-utils bzip2 cpio kmod \
      libssl-dev libelf-dev rsync file device-tree-compiler yosys \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /work
