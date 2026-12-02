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

check() {
  local item missing=0
  for item in "$bin"/{clang-cl,lld-link,llvm-lib,llvm-rc,llvm-ml,llvm-readobj} "$prefix/bin"/{nasm,ninja,xwin}; do
    if ! test -x "$item"; then printf 'Missing tool: %s\n' "$item" >&2; missing=1; fi
  done
  for item in "$llvm/.complete" "$sdk/.complete" "$sdk/crt/include/vcruntime.h" \
              "$sdk/crt/include/atldef.h" "$sdk/crt/lib/x86_64/atls.lib" \
              "$sdk/sdk/include/shared/dxgitype.h"; do
    if ! test -f "$item"; then printf 'Missing toolchain file: %s\n' "$item" >&2; missing=1; fi
  done
  return "$missing"
}
if [[ ${2:-} == check ]]; then check; exit; fi

install_ubuntu_tool() (
  set -e
  local name=$1 size=$2 hash=$3 file=$4 archive=${4##*/}
  test -x "$prefix/bin/$name" && exit 0
  mkdir -p "$cache/ubuntu-jammy"
  cd "$cache/ubuntu-jammy"
  if ! printf '%s  %s\n' "$hash" "$archive" | sha256sum -c --status 2>/dev/null; then
    local url=https://archive.ubuntu.com/ubuntu/$file
    if curl -fsSL --connect-timeout 8 --max-time 35 "$url" -o "$archive.direct" &&
       test "$(stat -c %s "$archive.direct")" = "$size" &&
       printf '%s  %s\n' "$hash" "$archive.direct" | sha256sum -c --status; then
      mv "$archive.direct" "$archive"
    else
      python3 "$here/download.py" "$url" "$size" "$hash" "$archive"
    fi
  fi
  dpkg-deb -x "$archive" "$name"
  install -m755 "$name/usr/bin/$name" "$prefix/bin/$name"
)
# Versions and digests are from the signed Ubuntu Jammy package index.
install_ubuntu_tool nasm 375168 3e2725cfcb308642e1de289e749ad3aad90266d1d6db7f9261ed45ce8f3d734d pool/universe/n/nasm/nasm_2.15.05-1_amd64.deb
install_ubuntu_tool ninja 111368 ca8aae8ac7efad41d1f96a7e227653bd62b24e89cc7ddb18cec262f1869877b2 pool/universe/n/ninja-build/ninja-build_1.10.1-1_amd64.deb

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
if ! test -f "$sdk/.complete" || ! test -f "$sdk/crt/include/atldef.h" || ! test -f "$sdk/crt/lib/x86_64/atls.lib"; then
  cd "$cache/xwin-0.10.0"
  f=xwin-0.10.0-x86_64-unknown-linux-musl.tar.gz
  hash=d870eb4b2f390878af6da1ccd3cf321d22fcb72720984853b4be732ae597fc88
  if ! printf '%s  %s\n' "$hash" "$f" | sha256sum -c --status; then
    python3 "$here/download.py" https://api.github.com/repos/Jake-Shadle/xwin/releases/assets/511704619 3416863 "$hash" "$f" 32768
  fi
  tar -xzf "$f" --strip-components=1 --wildcards '*/xwin'
  install -m755 xwin "$prefix/bin/xwin"
  "$prefix/bin/xwin" --accept-license --arch x86_64 --include-atl --crt-version 14.44.17.14 --sdk-version 10.0.26100 \
    --cache-dir "$cache/xwin-0.10.0/packages" --timeout 150 splat --output "$sdk"
  test -d "$sdk/sdk/include/um" && test -d "$sdk/crt/include"
  touch "$sdk/.complete"
fi
check
