#!/usr/bin/env bash
# Variables consumed by the sourced writer.
# shellcheck disable=SC2034
# Exercise the release writer with real GNU tar, without running a backup.
set -euo pipefail
script="$(dirname "$0")/../../pkg/usr/local/emhttp/plugins/unbackup/scripts/backup"
# shellcheck disable=SC1090
source <(sed -n '/^write_archive() {$/,/^}$/p' "$script")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
docker_snapshot_type=btrfs-recursive
docker_snapshot_path="$tmp/snapshot"
docker_source_rel=system/docker
docker_transform='s#^system/docker\(/\|$\)#mnt/user/system/docker\1#'
tar_excludes=(--exclude='*.skip')
src=snapshot/system/docker
out=restored/mnt/user/system/docker
mkdir -p "$src/layer with spaces" appdata boot restored
printf 'payload\n' >appdata/a
ln appdata/a boot/b
printf 'omitted\n' >appdata/a.skip
printf '{}' >docker-btrfs-subvolumes.json
printf 'nested\n' >"$src/layer with spaces/file"
chmod 0640 "$src/layer with spaces/file"
ln "$src/layer with spaces/file" "$src/also"
ln -s 'layer with spaces/file' "$src/link"
touch "$src/data.skip"
long=$(printf '%0150d' 1)
touch "$src/$long"
if command -v python3 >/dev/null; then
  python3 - "$src/also" appdata/a <<'PYTHON'
import os, struct, sys
# Linux POSIX ACL xattr v2, including one named user and its mask.
acl = struct.pack("<I", 2) + b"".join(struct.pack("<HHI", tag, perm, uid)
    for tag, perm, uid in [(1,6,0xffffffff), (2,4,12345), (4,4,0xffffffff),
                           (16,4,0xffffffff), (32,0,0xffffffff)])
for path in sys.argv[1:]:
    os.setxattr(path, "user.unbackup", b"fixture")
    os.setxattr(path, "system.posix_acl_access", acl)
PYTHON
fi
args=(appdata boot manifest.txt docker-btrfs-subvolumes.json)
for size in 0 1 511 512 513 4096 65537; do
  truncate -s "$size" manifest.txt
  write_archive "${args[@]}" 2>log | cat >result.tar
  tar -tf result.tar >listing
  [[ $(grep -c '^manifest.txt$' listing) == 1 ]]
  [[ $(grep -c '^mnt/user/system/docker/also$' listing) == 1 ]]
  [[ $(grep -c '^Total bytes written:' log) == 2 ]]
  [[ $(awk '/^Total bytes written:/ {n+=$4} END {print n-1024}' log) == "$(stat -c%s result.tar)" ]]
done
tar --acls --xattrs --numeric-owner -xf result.tar -C restored
cmp manifest.txt restored/manifest.txt
cmp docker-btrfs-subvolumes.json restored/docker-btrfs-subvolumes.json
cmp "$src/also" "$out/also"
[[ restored/appdata/a -ef restored/boot/b && "$out/also" -ef "$out/layer with spaces/file" ]]
[[ $(readlink "$out/link") == 'layer with spaces/file' && -f "$out/$long" ]]
[[ $(stat -c '%u:%g:%a' "$out/also") == "$(stat -c '%u:%g:%a' "$src/also")" ]]
[[ ! -e restored/appdata/a.skip && ! -e "$out/data.skip" ]]
if command -v python3 >/dev/null; then
  python3 - "$src/also" "$out/also" appdata/a restored/appdata/a <<'PYTHON'
import os, sys
for a, b in zip(sys.argv[1::2], sys.argv[2::2]):
    for key in ("user.unbackup", "system.posix_acl_access"):
        assert os.getxattr(a, key) == os.getxattr(b, key)
PYTHON
  echo 'PASS extended attributes and POSIX ACLs in both sections' >&2
fi
if write_archive missing 2>log | cat >/dev/null; then exit 1; fi
if grep -q 'Docker Btrfs snapshot' log; then exit 1; fi
docker_source_rel=missing
if write_archive "${args[@]}" 2>log | cat >/dev/null; then exit 1; fi
echo 'PASS standard tar restore, boundary sizes, links, paths, exclusions, byte totals and both writer failures' >&2
cat result.tar
