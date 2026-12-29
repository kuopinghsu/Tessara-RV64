#!/bin/bash
# Runs inside the tessara-rv64-tools container: /src = linux/, /dl = build/dl, /out = build/linux, /work = volume
set -e
export ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu-
J=-j$(nproc)
mkdir -p /work /out
if [ ! -x /work/busybox ]; then
  mkdir -p /work/bb
  tar xf /dl/busybox/busybox-1.36.1.tar.bz2 -C /work/bb --strip-components=1
  cd /work/bb
  make defconfig > /dev/null
  sed -i 's/.*CONFIG_STATIC is not set.*/CONFIG_STATIC=y/; s/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
  yes "" | make oldconfig > /dev/null || true
  make $J busybox > /out/busybox.log 2>&1 || { tail -30 /out/busybox.log; exit 1; }
  cp busybox /work/busybox
fi
riscv64-linux-gnu-gcc -O2 -static /src/fptest.c -o /work/fptest -lm
riscv64-linux-gnu-gcc -O2 -static -march=rv64gc_zicboz_zfa_zfhmin /src/hwtest.c -o /work/hwtest
cp /src/init /src/initramfs.list /work/
[ -d /work/linux-6.12.123 ] || tar xf /dl/linux/linux-6.12.123.tar.xz -C /work
cd /work/linux-6.12.123
make allnoconfig KCONFIG_ALLCONFIG=/src/kernel.config > /dev/null
make $J Image > /out/kernel.log 2>&1 || { grep -B2 -A8 -E 'rror' /out/kernel.log | head -40; exit 1; }
cp arch/riscv/boot/Image vmlinux System.map .config /out/
ls -la /out/Image
