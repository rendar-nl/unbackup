#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID -eq 0 ]] || { echo 'Requires root for a disposable loopback filesystem.' >&2; exit 2; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d /var/tmp/unbackup-btrfs-test.XXXXXX)"
fs="${tmp}/fs"
cleanup() {
  if mountpoint -q "${fs}/docker/mounted"; then umount "${fs}/docker/mounted" || return; fi
  if mountpoint -q "${fs}"; then umount "${fs}" || { echo "Retained mounted fixture ${tmp}" >&2; return; }; fi
  rm -rf -- "${tmp}"
}
trap cleanup EXIT
mkdir "${fs}" "${tmp}/destination" "${tmp}/state" "${tmp}/bin"
truncate -s 256M "${tmp}/fixture.img"
mkfs.btrfs -q -f "${tmp}/fixture.img"
mount -o loop "${tmp}/fixture.img" "${fs}"
btrfs subvolume create "${fs}/docker" >/dev/null
mkdir -p "${fs}/docker/layers" "${fs}/appdata"
btrfs subvolume create "${fs}/docker/layers/layer with spaces" >/dev/null
btrfs subvolume create "${fs}/docker/layers/layer with spaces/nested" >/dev/null
printf root-data > "${fs}/docker/root-data"
printf layer-data > "${fs}/docker/layers/layer with spaces/data"
printf nested-data > "${fs}/docker/layers/layer with spaces/nested/data"
printf outside-sentinel > "${tmp}/outside"
ln -s "${tmp}/outside" "${fs}/docker/external-link"
btrfs property set -ts "${fs}/docker/layers/layer with spaces/nested" ro true
source_hash="$(sha256sum "${fs}/docker/layers/layer with spaces/nested/data")"
sed -e "s#^config_file=.*#config_file=\"${tmp}/settings.json\"#" \
    -e "s#^state_dir=.*#state_dir=\"${tmp}/state\"#" \
    -e "s#^lock_file=.*#lock_file=\"${tmp}/lock\"#" \
    "${root}/pkg/usr/local/emhttp/plugins/unbackup/scripts/backup" > "${tmp}/backup"
php -r 'file_put_contents($argv[1],json_encode([
 "APPDATA_ROOT"=>$argv[2]."/appdata","APPDATA_MODE"=>"templates","DESTINATION"=>$argv[3],
 "INCLUDE_APPDATA"=>"no","INCLUDE_BOOT"=>"no","INCLUDE_DOCKER_SOURCE"=>"yes", "DOCKER_SOURCE"=>$argv[2]."/docker",
 "KEEP_LAST"=>"4","ZSTD_LEVEL"=>"1","EXCLUDE_FILE"=>""]));' "${tmp}/settings.json" "${fs}" "${tmp}/destination"
bash "${tmp}/backup" > "${tmp}/backup.log" 2>&1 || { cat "${tmp}/backup.log"; exit 1; }
archive="$(find "${tmp}/destination" -maxdepth 1 -type f -name '*.tar.zst' -print -quit)"
[[ -n "${archive}" ]]
archive_hash="$(sha256sum "${archive}")"
zstd -dc "${archive}" | tar -xOf - docker-btrfs-subvolumes.json > "${tmp}/manifest.json"
php -r '$m=json_decode(file_get_contents($argv[1]),true,512,JSON_THROW_ON_ERROR);if(count($m["subvolumes"])!==3 || $m["subvolumes"][2]!==["path"=>"layers/layer with spaces/nested","readonly"=>true])exit(1);' "${tmp}/manifest.json"
[[ "$(sha256sum "${fs}/docker/layers/layer with spaces/nested/data")" == "${source_hash}" ]]
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" ]]
printf 'PASS real nested capture includes root, child, grandchild and original flags\n'

logical="${fs#/}/docker"
target="${fs}/restored/${logical}"
mkdir -p "$(dirname "${target}")"
restore="${root}/pkg/usr/local/emhttp/plugins/unbackup/scripts/restore-docker-btrfs.php"
php "${restore}" --prepare "${tmp}/manifest.json" "${target}"
zstd -dc "${archive}" | tar --xattrs --acls --numeric-owner -xf - -C "${fs}/restored" "${logical}"
php "${restore}" --seal "${tmp}/manifest.json" "${target}"
for rel in root-data 'layers/layer with spaces/data' 'layers/layer with spaces/nested/data'; do cmp "${fs}/docker/${rel}" "${target}/${rel}"; done
for rel in . 'layers/layer with spaces' 'layers/layer with spaces/nested'; do btrfs subvolume show "${target}/${rel}" >/dev/null; done
[[ "$(btrfs property get -ts "${target}/layers/layer with spaces/nested" ro)" == ro=true ]]
[[ -L "${target}/external-link" && "$(cat "${tmp}/outside")" == outside-sentinel ]]
if php "${restore}" --prepare "${tmp}/manifest.json" "${target}" > /dev/null 2>&1; then echo 'FAIL existing target accepted'; exit 1; fi
printf '{"schema":1,"subvolumes":[{"path":"../escape","readonly":false}]}' > "${tmp}/unsafe.json"
if php "${restore}" --prepare "${tmp}/unsafe.json" "${fs}/unsafe" > /dev/null 2>&1; then echo 'FAIL traversal accepted'; exit 1; fi
[[ ! -e "${fs}/unsafe" && ! -e "${fs}/escape" ]]
printf 'PASS real archive restore recreates subvolumes, bytes and readonly flags; existing/traversal targets refused\n'

cat > "${tmp}/bin/btrfs" <<EOF
#!/usr/bin/env bash
if [[ "\$1 \$2" == 'subvolume snapshot' && "\${@: -2:1}" == '${fs}/docker/layers/layer with spaces/nested' ]]; then exit 92; fi
exec /usr/bin/btrfs "\$@"
EOF
chmod +x "${tmp}/bin/btrfs"
if PATH="${tmp}/bin:${PATH}" bash "${tmp}/backup" > "${tmp}/failed.log" 2>&1; then echo 'FAIL injected snapshot failure accepted'; exit 1; fi
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" ]]
[[ "$(sha256sum "${archive}")" == "${archive_hash}" && "$(sha256sum "${fs}/docker/layers/layer with spaces/nested/data")" == "${source_hash}" ]]
printf 'PASS real partial snapshot failure cleans only owned captures and preserves source/archive\n'

cat > "${tmp}/bin/btrfs" <<EOF
#!/usr/bin/env bash
/usr/bin/btrfs "\$@" || exit
if [[ "\$1 \$2" == 'subvolume snapshot' && "\${@: -2:1}" == '${fs}/docker/layers/layer with spaces/nested' ]]; then exit 93; fi
EOF
chmod +x "${tmp}/bin/btrfs"
if PATH="${tmp}/bin:${PATH}" bash "${tmp}/backup" > "${tmp}/after-create.log" 2>&1; then echo 'FAIL post-create error accepted'; exit 1; fi
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" ]]
[[ "$(sha256sum "${archive}")" == "${archive_hash}" && "$(sha256sum "${fs}/docker/layers/layer with spaces/nested/data")" == "${source_hash}" ]]
printf 'PASS real post-create error cleans the reserved owned target without losing source/archive\n'

cat > "${tmp}/bin/btrfs" <<EOF
#!/usr/bin/env bash
/usr/bin/btrfs "\$@" || exit
if [[ "\$1 \$2" == 'subvolume snapshot' && "\${@: -2:1}" == '${fs}/docker/layers/layer with spaces/nested' ]]; then /usr/bin/btrfs subvolume create '${fs}/docker/new-during-capture' >/dev/null; fi
EOF
chmod +x "${tmp}/bin/btrfs"
if PATH="${tmp}/bin:${PATH}" bash "${tmp}/backup" > "${tmp}/race.log" 2>&1; then echo 'FAIL source topology race accepted'; exit 1; fi
grep -q 'topology changed during capture' "${tmp}/race.log"
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" ]]
btrfs subvolume show "${fs}/docker/new-during-capture" >/dev/null
[[ "$(sha256sum "${archive}")" == "${archive_hash}" ]]
btrfs subvolume delete "${fs}/docker/new-during-capture" >/dev/null
printf 'PASS real concurrent topology change refuses archive and preserves new source subvolume\n'

cat > "${tmp}/bin/btrfs" <<EOF
#!/usr/bin/env bash
/usr/bin/btrfs "\$@" || exit
if [[ "\$1 \$2" == 'subvolume snapshot' && "\${@: -2:1}" == '${fs}/docker/layers/layer with spaces/nested' ]]; then
  /usr/bin/btrfs property set -ts '${fs}/docker/layers/layer with spaces/nested' ro false
  mv '${fs}/docker/layers/layer with spaces/nested' '${fs}/saved-original-subvolume'
  /usr/bin/btrfs subvolume create '${fs}/docker/layers/layer with spaces/nested' >/dev/null
  printf replacement > '${fs}/docker/layers/layer with spaces/nested/data'
fi
EOF
chmod +x "${tmp}/bin/btrfs"
if PATH="${tmp}/bin:${PATH}" bash "${tmp}/backup" > "${tmp}/identity.log" 2>&1; then echo 'FAIL same-path identity replacement accepted'; exit 1; fi
grep -q 'identity changed during capture' "${tmp}/identity.log" || { cat "${tmp}/identity.log"; exit 1; }
[[ "$(cat "${fs}/docker/layers/layer with spaces/nested/data")" == replacement ]]
[[ "$(cat "${fs}/saved-original-subvolume/data")" == nested-data ]]
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" && "$(sha256sum "${archive}")" == "${archive_hash}" ]]
btrfs subvolume delete "${fs}/docker/layers/layer with spaces/nested" >/dev/null
mv "${fs}/saved-original-subvolume" "${fs}/docker/layers/layer with spaces/nested"
printf 'PASS real same-path source replacement refused by subvolume identity fence\n'

mkdir "${fs}/docker/mounted" "${tmp}/foreign"
mount --bind "${fs}/docker/mounted" "${fs}/docker/mounted"
bash "${tmp}/backup" --check > "${tmp}/self-bind.log" 2>&1 || { cat "${tmp}/self-bind.log"; exit 1; }
umount "${fs}/docker/mounted"
printf 'PASS same-device same-path bind mount is accepted\n'

mount --bind "${tmp}/foreign" "${fs}/docker/mounted"
if bash "${tmp}/backup" > "${tmp}/mount.log" 2>&1; then echo 'FAIL nested mount accepted'; exit 1; fi
grep -q 'unsupported nested mounts' "${tmp}/mount.log"
umount "${fs}/docker/mounted"
printf 'PASS nested mount topology refused before capture\n'
php -r '$p=$argv[1];$c=json_decode(file_get_contents($p),true);$c["DOCKER_SOURCE"]=$argv[2];file_put_contents($p,json_encode($c));' "${tmp}/settings.json" "${fs}/.unbackup-docker-snapshots"
if bash "${tmp}/backup" > "${tmp}/overlap.log" 2>&1; then echo 'FAIL reserved management source accepted'; exit 1; fi
grep -q 'reserved snapshot management tree' "${tmp}/overlap.log"
[[ -z "$(find "${fs}/.unbackup-docker-snapshots" -mindepth 1 -print -quit)" ]]
printf 'PASS source overlapping snapshot management tree refused\n'
