# UnBackup

UnBackup creates compressed Unraid backups while Docker remains running. It can include:

- appdata through a read-only Btrfs snapshot;
- `/boot/config` or another configured boot source;
- Docker image-file storage through a live reflink or ZFS snapshot;
- Docker directory storage through a Btrfs or ZFS snapshot.

Unsupported storage layouts fail closed instead of falling back to a live file copy. Each subvolume snapshot has its own point in time; a recursive Docker capture is not globally atomic across subvolumes. Applications that need transaction-aware dumps or a coordinated checkpoint must arrange that separately before UnBackup runs. Docker is not stopped or paused by this change.

## Storage support

| Source | Supported online capture |
| --- | --- |
| Appdata | Btrfs |
| Docker image file | Filesystem reflink or ZFS snapshot |
| Docker directory | Btrfs or ZFS snapshot |
| Boot configuration | Direct archive read |

## Build and test

```bash
bash tests/test-backup.sh
bash tests/test-page.sh
bash build.sh
# Linux root only: isolated 256 MiB loopback filesystem, no production Docker/data.
sudo bash tests/test-btrfs-live.sh
```

The package and its SHA-256 checksum are written to `dist/`.

## Installation

In Unraid, open **Plugins → Install Plugin** and enter:

```text
https://raw.githubusercontent.com/rendar-nl/unbackup/main/unbackup.plg
```

The manifest downloads the versioned package from the corresponding GitHub release and verifies its SHA-256 checksum.

## Updating

Open the **Plugins** tab in the Unraid WebGUI, click **Check for Updates**, then click **Update** for UnBackup. Existing settings, schedules, status, and excludes under `/boot/config/plugins/unbackup/` are preserved.

If UnBackup was installed manually and does not appear in the update list, reinstall the current manifest URL through **Plugins → Install Plugin**:

```text
https://raw.githubusercontent.com/rendar-nl/unbackup/main/unbackup.plg
```

## Manual installation fallback

To install without remote access, copy both files to the Unraid server:

```text
/boot/config/plugins/unbackup.plg
/boot/config/plugins/unbackup/unbackup-<version>-x86_64-1.txz
```

Then install it from an Unraid shell:

```bash
plugin install /boot/config/plugins/unbackup.plg
```

Open **Utilities → UnBackup** and save the server-specific paths. Operator diagnostics remain available from the shell with `backup --validate`, `backup --plan`, and `backup --check`.

## Command line

The installed backup command is:

```text
/usr/local/emhttp/plugins/unbackup/scripts/backup
```

It accepts `--validate`, `--plan`, `--check`, and `--sync-cron`. Running it without an option starts a backup.

## Nested Btrfs Docker storage

Directory capture snapshots the filesystem into a unique private operation directory,
then replaces only empty Btrfs snapshot placeholders with separately captured nested
subvolumes, including a Docker source that is itself a subvolume. Paths with spaces
and deeper nesting are supported. Symlinks are not followed. Existing captured data,
symlink ancestors, management-path collisions and nested mounts are refused. A second
topology and Btrfs identity scan rejects observed path or same-path identity changes during capture. This does
not turn sequential snapshots into an application-wide transaction or prevent ordinary
files from changing between individual snapshots.

All owned snapshots become read-only before archiving. Cleanup unlocks and removes
only snapshots recorded by this operation, deepest first; it never recursively deletes
the source or another operation's snapshot tree. Failures do not publish a partial
archive. The archive contains `docker-btrfs-subvolumes.json`, recording the Docker
archive path, nested paths and their original read-only flags. Old incomplete archives
without the missing layer data cannot be repaired by this change.
An abrupt process kill or power loss can leave the private capture tree for an operator;
later backups never sweep or adopt another operation's leftovers.

### Explicit restore into a fresh Btrfs destination

The helper creates subvolume identities before normal archive extraction, then restores
their original read-only flags afterwards. It refuses an existing destination, duplicate
or escaping manifest paths, symlinks and mismatched restore state. It never deletes a
destination on failure; retain it and the adjacent private restore-state file for inspection.

Use a trusted archive you created and verified. The helper does not extract or sanitize
an untrusted tar archive. Restore into a separate Btrfs filesystem/directory first, not
the active Docker directory. For a manifest whose `archive_path` is exactly
`mnt/cache/system/docker`, the sequence is:

```bash
zstd -dc "$archive" | tar -xOf - docker-btrfs-subvolumes.json > manifest.json
mkdir -p /mnt/restore-root/mnt/cache/system
php /usr/local/emhttp/plugins/unbackup/scripts/restore-docker-btrfs.php \
  --prepare manifest.json /mnt/restore-root/mnt/cache/system/docker
zstd -dc "$archive" | tar --xattrs --acls --numeric-owner -xf - \
  -C /mnt/restore-root -- mnt/cache/system/docker
php /usr/local/emhttp/plugins/unbackup/scripts/restore-docker-btrfs.php \
  --seal manifest.json /mnt/restore-root/mnt/cache/system/docker
```

Substitute the exact archive path from your manifest consistently. Verify restored data
before any separate operator-controlled Docker recovery/cutover. The disposable test
proves filesystem bytes, nested subvolume identity and original read-only flags; it
does not prove that a running Docker engine can recover a cross-subvolume application
checkpoint without quiescing its writes.

## Source

The canonical repository is <https://github.com/rendar-nl/unbackup>.

## License

UnBackup is licensed under the [MIT License](LICENSE). Copyright (c) 2026 Rob Gökemeijer.

### Archive memory and size diagnostics

For recursive Btrfs Docker captures, UnBackup writes appdata, boot and manifests
first, then the independent Docker snapshot as a single GNU tar operand.
Both sections form one ordinary tar stream inside one zstd frame. Existing
restore commands still work. GNU tar can skip tracking single-link files in
the Docker section. Real hard links still consume memory, and the first section
can still grow with appdata file count.

The log reports GNU tar byte totals for each section. Subtract 1,024 bytes from
the first total before adding the Docker total. These are uncompressed tar
bytes including headers and padding. Shared Btrfs extents can appear in many
layer paths, so the total can exceed physical space used on disk.
