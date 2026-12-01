#!/usr/bin/env bash
set -euo pipefail
# Called by run.sh inside the DSW workspace. LLVM package hashes came from the
# signed apt.llvm.org Release and Packages index. TUNA mirrors that same index.
root=$1
here=$(cd -- "$(dirname -- "$0")" && pwd)
cache=$root/cache/jisu-win64
prefix=$root/toolchains/jisu-win64
llvm=$prefix/llvm-19.1.7
sdk=$prefix/msvc-sdk-26100
mkdir -p "$cache/llvm-19.1.7" "$cache/xwin-0.10.0" "$prefix/bin"
export LD_LIBRARY_PATH="$llvm/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
bin=$llvm/usr/lib/llvm-19/bin

if ! test -f "$llvm/.complete"; then
  cd "$cache/llvm-19.1.7"
  while read -r size sha file; do
    name=${file##*/}
    if test -d "$name.ranges" && ! test -d "$name.ranges-393216"; then mv "$name.ranges" "$name.ranges-393216"; fi
    python3 "$here/download.py" "https://mirrors.tuna.tsinghua.edu.cn/llvm-apt/jammy/$file" "$size" "$sha" "$name"
    dpkg-deb -x "$name" "$llvm"
  done < "$here/llvm.lock"
  # The pinned Linux package ships clang but not the clang-cl driver alias.
  # Clang selects the MSVC-compatible command line from the executable name.
  if ! test -e "$bin/clang-cl" && ! test -L "$bin/clang-cl"; then
    ln -s clang "$bin/clang-cl"
  fi
  for t in clang-cl lld-link llvm-lib llvm-rc llvm-ml llvm-readobj; do
    test -x "$bin/$t" || { echo "Missing LLVM tool: $bin/$t" >&2; exit 1; }
    ldd "$bin/$t" | awk '/not found/ {print; bad=1} END {exit bad}'
  done
  "$bin/clang-cl" --version
  touch "$llvm/.complete"
fi
if ! test -f "$sdk/.complete"; then
  cd "$cache/xwin-0.10.0"
  f=xwin-0.10.0-x86_64-unknown-linux-musl.tar.gz
  hash=d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88
  if ! printf '%s  %s\n' "$hash" "$f" | sha256sum -c --status; then
    python3 "$here/download.py" https://api.github.com/repos/Jake-Shadle/xwin/releases/assets/511704619 3416863 "$hash" "$f" 32768
  fi
  tar -xzf "$f" --strip-components=1 --wildcards '*/xwin'
  install -m755 xwin "$prefix/bin/xwin"
  "$prefix/bin/xwin" --accept-license --arch x86_64 --crt-version 14.44 --sdk-version 10.0.26100 \
    --cache-dir "$cache/xwin-0.10.0/packages" --timeout 150 splat --output "$sdk"
  test -d "$sdk/sdk/include/um" && test -d "$sdk/crt/include"
  touch "$sdk/.complete"
fi
if ! test -x "$prefix/bin/nasm"; then
  cd "$cache"
  # apt-cache's authenticated Ubuntu index provides the URL, size and digest.
  version=2.15.05-1
  metadata=$(apt-cache show "nasm=$version")
  size=$(awk '/^Size: / {print $2; exit}' <<< "$metadata")
  sha=$(awk '/^SHA256: / {print $2; exit}' <<< "$metadata")
  file=$(awk '/^Filename: / {print $2; exit}' <<< "$metadata")
  python3 "$here/download.py" "https://archive.ubuntu.com/ubuntu/$file" "$size" "$sha" "${file##*/}"
  dpkg-deb -x "${file##*/}" "$cache/nasm"
  install -m755 "$cache/nasm/usr/bin/nasm" "$prefix/bin/nasm"
fi
