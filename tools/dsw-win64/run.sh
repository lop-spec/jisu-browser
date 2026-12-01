#!/usr/bin/env bash
set -euo pipefail
root=${DSW_BUILD_ROOT:-/mnt/workspace/dsw-build}
source "$root/build-env.sh"
export LC_ALL=C GIT_TERMINAL_PROMPT=0
script=$(readlink -f -- "$0")
here=$(dirname -- "$script")
mode=${1:-start}
work=$root/cache/jisu-win64
out=$root/out/jisu-win64
sha=191f82c33fc0ff9ddaeedab90e6406a54a8e76c6
tree=12a5a54cf0d98198e97ca29576c0b7fdaff1aec9
src=$root/src/jisu-win64/miniblink132-$sha
build=$work/build-$sha
prefix=$root/toolchains/jisu-win64
llvm=$prefix/llvm-19.1.7
export LD_LIBRARY_PATH="$llvm/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
mkdir -p "$work" "$out"
state() { printf '%s\t%s\n' "$(date -Iseconds)" "$1" > "$out/status.next"; mv "$out/status.next" "$out/status"; }
source_ready() { test -f "$work/source-$sha.complete" && test -f "$src/mbvip/core/mb.h"; }
case $mode in
check)
  missing=0
  if ! source_ready; then printf 'Source not ready: %s\n' "$src" >&2; missing=1; fi
  bash "$here/toolchain.sh" "$root" check || missing=1
  if ((missing)); then exit 1; fi
  printf 'Source and build tools are ready on the persistent workspace.\n'
  exit 0;;
status)
  if test -f "$out/status"; then cat "$out/status"; else printf 'not started\n'; fi
  if test -f "$out/build.log"; then tail -8 "$out/build.log"; fi
  if test -f "$out/source-fetch.log"; then tail -3 "$out/source-fetch.log"; fi
  exit 0;;
start)
  nohup bash "$script" build >> "$out/launch.log" 2>&1 </dev/null &
  printf 'Build requested (PID %s). Log: %s/build.log\n' "$!" "$out"
  exit 0;;
prepare|build|_synced);;
*) echo 'usage: bash build-jisu.sh [start|status|check|prepare|build]' >&2; exit 2;;
esac
# Keep the same lock across the fetch, checkout, and re-exec of the updated script.
if [[ $mode != _synced ]]; then exec 9>>"$work/build.lock"; fi
flock -n 9 || { echo 'A build already owns this workspace'; exit 1; }
exec >> "$out/build.log" 2>&1
trap 'rc=$?; if ((rc)); then state "failed ($rc): $stage"; fi' EXIT
repo=$(cd -- "$here/../.." && pwd)
if [[ $mode == build ]]; then
  stage=sync-main
  state "$stage"
  printf '\n%s: fetching origin/main\n' "$(date -Iseconds)"
  if ! git -C "$repo" diff --quiet HEAD --; then
    echo 'Build checkout has tracked changes; leaving them untouched.' >&2
    exit 1
  fi
  if ! timeout 90 git -C "$repo" -c credential.helper= -c http.version=HTTP/1.1 \
      fetch --no-tags --no-recurse-submodules origin refs/heads/main; then
    echo 'Could not fetch origin/main; no build was started.' >&2
    exit 1
  fi
  revision=$(git -C "$repo" rev-parse --verify 'FETCH_HEAD^{commit}')
  if ! git -C "$repo" merge-base --is-ancestor HEAD "$revision"; then
    echo 'Build checkout cannot fast-forward to origin/main; leaving it untouched.' >&2
    exit 1
  fi
  git -C "$repo" checkout --detach "$revision"
  printf 'Building Jisu commit %s\n' "$revision"
  exec bash "$script" _synced
fi
stage=source
printf '\n%s: %s\n' "$(date -Iseconds)" "$stage"
state "$stage"
fetch_source() (
  if test -f "$work/source-$sha.complete" && test -f "$src/mbvip/core/mb.h"; then return; fi
  incoming=$work/source-$sha.incomplete
  mkdir -p "$incoming" "$(dirname "$src")"
  git init -q "$incoming"
  remote=https://github.com/weolar/miniblink132.git
  if ! git -C "$incoming" cat-file -e "$sha^{commit}" 2>/dev/null; then
    f=$work/miniblink132-$sha.tar.gz
    if test -s "$f" || ! timeout 900 git -C "$incoming" -c credential.helper= -c http.version=HTTP/1.1 -c http.lowSpeedLimit=128 -c http.lowSpeedTime=90 fetch --no-tags --depth=1 "$remote" "$sha"; then
      # Use the official snapshot if Git transport drops the pack. Recreate and
      # compare the Git tree, including file modes, before accepting the snapshot.
      staging=$work/verified-source-$sha
      mkdir -p "$staging"
      if ! test -s "$f"; then
        curl -fSL --http1.1 --retry 2 --connect-timeout 10 --speed-time 90 --speed-limit 128 --max-time 3600 \
          "https://codeload.github.com/weolar/miniblink132/tar.gz/$sha" -o "$f.part"
        gzip -t "$f.part"
        mv "$f.part" "$f"
      fi
      tar --extract --gzip --no-same-owner --file "$f" --directory "$staging" --strip-components=1
      git init -q "$staging"
      git -C "$staging" -c core.autocrlf=false -c core.filemode=true add -f -- .
      test "$(git -C "$staging" write-tree)" = "$tree"
      test ! -e "$src"
      mv "$staging" "$src"
      touch "$work/source-$sha.complete"
      return
    fi
  fi
  git -C "$incoming" -c core.autocrlf=false checkout --detach "$sha"
  test "$(git -C "$incoming" rev-parse 'HEAD^{tree}')" = "$tree"
  test ! -e "$src"
  mv "$incoming" "$src"
  touch "$work/source-$sha.complete"
)
if ! source_ready || ! bash "$here/toolchain.sh" "$root" check; then
  fetch_source >"$out/source-fetch.log" 2>&1 &
  source_pid=$!
  stage=toolchain
  state "$stage"
  toolchain_rc=0
  bash "$here/toolchain.sh" "$root" || toolchain_rc=$?
  stage=source
  state "$stage"
  source_rc=0
  wait "$source_pid" || source_rc=$?
  # Reap the source worker before reporting failure; it holds the build lock.
  if ((toolchain_rc)); then stage=toolchain; exit "$toolchain_rc"; fi
  if ((source_rc)); then exit "$source_rc"; fi
fi
if [[ $mode == prepare ]]; then state prepared; exit 0; fi
stage=generate
state "$stage"
python3 "$here/build.py" generate --source "$src" --build "$build" --tools "$llvm" \
  --sdk "$prefix/msvc-sdk-26100" --nasm "$prefix/bin/nasm"
stage=compile
state "$stage"
export NINJA_STATUS='[%f/%t] '
threads=$(nproc)
if read -r quota period < /sys/fs/cgroup/cpu.max 2>/dev/null && [[ $quota != max ]]; then
  threads=$(( (quota+period-1)/period ))
elif test -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us; then
  quota=$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us)
  period=$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us)
  if ((quota>0)); then threads=$(( (quota+period-1)/period )); fi
fi
"$prefix/bin/ninja" -C "$build" -j "${DSW_JOBS:-$threads}"
stage=package
state "$stage"
python3 "$here/build.py" package --build "$build" --tools "$llvm" --output "$out/$sha"
state package-ready
