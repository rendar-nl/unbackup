#!/usr/bin/env bash
# Run only in the bounded disposable Linux container documented in README.md.
set -euo pipefail
export LC_ALL=C
grep -q 'GNU tar) 1\.35$' <<<"$(tar --version)"
[[ -f /.dockerenv && -f /test/identity.so ]]
limit=$(cat /sys/fs/cgroup/memory.max)
[[ $limit =~ ^[0-9]+$ ]] && (( limit <= 12*1024**3 )) || exit 2
layers=${1:-1386}
[[ $layers =~ ^[0-9]+$ ]] && (( layers >= 1 && layers <= 1386 )) || exit 2
cd "$(mktemp -d)"
mkdir -p system/docker/btrfs/subvolumes base/usr appdata boot
touch manifest.txt docker-btrfs-subvolumes.json
# Both runs use the same tree. The test library redirects every usr open
# to the sparse fixture and assigns distinct file identities on each visit.
mode=${2:-candidate}
for ((i=1;i<=layers;i++)); do
  printf -v path 'system/docker/btrfs/subvolumes/%064d' "$i"
  mkdir -p "$path/usr"
done
case $mode in
  baseline) args=(appdata boot system/docker manifest.txt docker-btrfs-subvolumes.json) ;;
  candidate) args=(system/docker) ;;
  *) exit 2 ;;
esac
(cd base/usr; truncate -s 24576 f{00001..40000}; truncate -s 25088 f{00001..05219})
flags=(--totals --xattrs --acls --numeric-owner --transform='s#^system/#mnt/user/system/#')
LD_PRELOAD=/test/identity.so tar "${flags[@]}" -cf /dev/null "${args[@]}" 2>stats &
pid=$!
peak=0
while [[ -r /proc/$pid/status ]]; do
  v=$(awk '/VmHWM/{print $2}' /proc/$pid/status 2>/dev/null || true)
  if (( v > peak )); then peak=$v; fi
  if (( SECONDS >= ${next:-0} )); then echo "$SECONDS s $peak KiB"; next=$((SECONDS+15)); fi
  sleep .1
done
rc=0
wait "$pid" || rc=$?
echo "Sampled peak $peak KiB, exit $rc"
tail -4 stats
(( rc == 0 ))
[[ $(grep "^Synthetic regular file visits:" stats | tail -1) == "Synthetic regular file visits: $((layers*40000))" ]]
if (( layers == 1386 )); then
  bytes=$(awk '/^Total bytes written:/{print $4}' stats)
  # The source log rounded the uncompressed stream to two decimals in TiB.
  (( bytes >= 1315 * 1024**4 / 1000 && bytes < 1325 * 1024**4 / 1000 ))
fi
if [[ $mode == candidate ]]; then
  (( peak > 0 && peak < 65536 )) || { echo "Docker tar exceeded 64 MiB or had no sample" >&2; exit 1; }
fi
