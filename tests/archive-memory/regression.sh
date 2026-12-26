#!/usr/bin/env bash
# Characterize GNU tar 1.35 on Linux. No Docker daemon or Btrfs needed inside the test.
set -euo pipefail
export LC_ALL=C
grep -q 'GNU tar) 1\.35$' <<<"$(tar --version)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p system/docker/btrfs/subvolumes appdata boot
touch manifest.txt docker-btrfs-subvolumes.json
truncate -s 128M system/docker.img
flags=(--numeric-owner --xattrs --acls --transform='s#^system/#mnt/user/system/#')
declare -A rss
measure() {
  local name=$1 pid peak=0 v
  shift
  mkfifo stream
  cat stream >/dev/null & local reader=$!
  tar "${flags[@]}" -cf - "$@" >stream & pid=$!
  while [[ -r /proc/$pid/status ]]; do
    v=$(awk '/VmHWM/{print $2}' /proc/$pid/status 2>/dev/null || true)
    if (( v > peak )); then peak=$v; fi
    sleep .005
  done
  wait "$pid"
  wait "$reader"
  rm stream
  (( peak > 0 )) || { echo "No RSS sample for $name" >&2; exit 1; }
  printf '%s %d KiB\n' "$name" "$peak"
  rss[$name]=$peak
}
measure image appdata boot system/docker.img manifest.txt
for i in {1..32}; do
  dir=system/docker/btrfs/subvolumes/$(printf '%064d' "$i")
  mkdir "$dir"
  (cd "$dir"; truncate -s 1024 {0001..4096})
  if (( i == 8 )); then
    measure quarter appdata boot system/docker manifest.txt docker-btrfs-subvolumes.json
  fi
done
measure layers appdata boot system/docker manifest.txt docker-btrfs-subvolumes.json
measure single system/docker
measure diagnostic --hard-dereference appdata boot system/docker manifest.txt docker-btrfs-subvolumes.json
(( rss[layers] > rss[quarter] + 8192 && rss[layers] > rss[image] + 12288 &&
   rss[single] < rss[image] + 4096 && rss[diagnostic] < rss[image] + 4096 )) ||
  { echo 'Expected GNU tar 1.35 memory behavior was not reproduced' >&2; exit 1; }
# Restore semantics guard against taking the diagnostic shortcut.
mkdir restored staged
echo payload >appdata/a
ln appdata/a boot/b
ln -s a appdata/link
tar "${flags[@]}" -cf - appdata boot manifest.txt | tar -C restored -xf -
[[ restored/appdata/a -ef restored/boot/b && $(readlink restored/appdata/link) == a ]]
cmp appdata/a restored/appdata/a
# A single common root must still represent real hard links.
mv appdata boot manifest.txt staged/
tar "${flags[@]}" -cf - staged | tar -C restored -xf -
[[ restored/staged/appdata/a -ef restored/staged/boot/b ]]
cmp staged/appdata/a restored/staged/appdata/a
echo "PASS archive memory controls and hard-link restores"
