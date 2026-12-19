#!/bin/sh
# Rebuilds the two files in DuoLM/Resources/Linux. Needs an x86 Linux machine with gcc, flex, bison, bc, python3, git.
set -e
here=$(cd "$(dirname "$0")" && pwd); work=${WORK:-$here/work}; out=$here/../DuoLM/Resources/Linux
KERNEL=v6.12.99 ALPINE=v3.22
mkdir -p "$work" "$out"
if [ ! -f "$work/bzImage" ]; then
  [ -d "$work/kernel" ] || git clone --depth 1 --branch $KERNEL https://github.com/gregkh/linux "$work/kernel"
  ( cd "$work/kernel"; make ARCH=i386 tinyconfig; scripts/kconfig/merge_config.sh -m .config "$here/kernel.config"
    make ARCH=i386 olddefconfig; make ARCH=i386 -j"$(nproc)" bzImage; cp arch/x86/boot/bzImage "$work/bzImage" )
fi
[ -d "$work/alpine" ] || git clone --depth 1 --branch $ALPINE https://github.com/alpinelinux/docker-alpine "$work/alpine"
( cd "$work/alpine"; grep " [*]\{0,1\}x86/" checksums.sha512 | sha512sum -c - )
python3 "$here/make_initrd.py" "$work"/alpine/x86/alpine-minirootfs-*-x86.tar.gz "$here/overlay" "$out/initrd.bin"
cp "$work/bzImage" "$out/kernel.bin"
ls -l "$out"
