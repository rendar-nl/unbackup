# GNU tar archive memory tests

Run from the repository root on a local Docker engine with Linux containers.
The default test uses a 512 MiB limit. The full scale test is opt-in. Allow
12 GiB of available guest RAM and several minutes for it. No host paths
containing backup data are needed.

```sh
bash tests/archive-memory/run.sh regression
bash tests/archive-memory/check.sh          # production writer and restore, host zstd + tar
bash tests/archive-memory/run.sh scale 4    # smoke test
bash tests/archive-memory/run.sh scale      # 1,386 layers, Docker operand alone
bash tests/archive-memory/run.sh scale 1386 baseline  # multi-input positive control
```

The runner uses GNU tar 1.35 from the .NET SDK image and GCC from the Node
image. Docker may pull these images if absent. Runs have networking disabled.
The scale run limits CPU to two cores and disables container swap. Only use
the synthetic inode library inside this disposable test.

## What the regression checks

The comparison holds file content at 128 MiB for one image and 32 directories
of 4,096 files each. The quarter-size fixture checks growth. GNU tar writes
through a FIFO to a separate reader to avoid its /dev/null optimization.
The test expects the affected multi-input invocation to use substantially
more memory. It also checks ordinary cross-root hard links and a symlink on
extraction, and checks hard links under a common input root.

These are controls for the underlying tar behavior. They do not invoke the
plugin or certify a future fix. Keep the affected command as the positive
control when adding a candidate implementation. Do not ship the diagnostic
--hard-dereference flag. It changes restore semantics.

## Synthetic scale model

The fixture uses 1,386 directories with 40,000 regular files per layer,
giving 55,440,000 visits.

Each layer has a real directory. The test library redirects opens of its usr directory to one sparse fixture.
The test-only fstatat wrapper assigns distinct inode numbers to its regular
files to avoid collapsing repeated visits into hard links. GNU tar itself
performs the traversal, transformations, link tracking and header accounting.
Each layer has 5,219 files of 25,088 bytes and 34,781 of 24,576 bytes.
With tar headers and padding the logical stream rounds to 1.32 TiB.
The runner checks the visit count and tar's reported logical byte total.

This isolates creation memory. The scale case uses one recursive Docker root. The baseline adds empty appdata and boot directories and placeholder manifests. The candidate measures the Docker invocation alone and requires a sampled peak below 64 MiB. The separate check.sh test exercises the actual writer, including the join and ordinary extraction. GNU tar skips payload I/O with /dev/null.
No real Btrfs snapshots, compression, verification, service
load or overnight timing are simulated. The small FIFO test independently
checks that the effect persists with actual payload reads and writes.
Peaks are sampled Linux VmHWM values, so very short peaks can be missed.

## Matched full-scale comparison

Both GNU tar 1.35 runs exited successfully on the same recursive fixture
layout with 1,386 layers, 55,440,000 regular file visits and exactly
1,451,357,122,560 logical bytes reported after tar record padding.

| Invocation | Sampled peak VmHWM |
| --- | ---: |
| Multi-input baseline including empty appdata, boot and manifests | 8,661,548 KiB |
| Docker-only candidate | 2,848 KiB |

The baseline used about 3,041 times as much peak resident memory. Equal
padded totals do not imply identical archive contents. The candidate measures
only the Docker phase, excluding the separate prefix writer and compression.
