# Restriping Tools for Lustre (Retools)

Modern parallel file systems achieve high performance by distributing
("striping") the contents of a single file across multiple physical
disks to overcome single disk I/O bandwidth limitations. The striping
characteristics of a file determine how many disks it will be striped
across and how large each stripe is. Because these characteristics can
only be set at the time a file is created, standard open source tools
(`bzip2`, `gzip`, `rsync`, `tar`) create files with the filesystem's small
default stripe count—penalizing I/O performance on large files.

**Retools** makes these utilities "stripe-aware" on Lustre so output
files are created with a stripe count matched to their size
(`min(160, floor(size / 1 GB) + 1)`):

* **`bzip2` / `bunzip2` / `gzip` / `gunzip`**: sets striping of the compressed/decompressed output file based on the input file's size.
* **`rsync`**: sets striping of each destination file based on the size of the corresponding source file.
* **`tar`**: sets striping of created archives (and, with the C patches, extracted files) based on source/archived file sizes.

Note that a stripe-aware version of `cp` is available in a separate
project at <https://pkolano.github.io/projects/mutil.html>.

For full details of the implementation and expected performance, see
<https://pkolano.github.io/papers/hpdic13.pdf>.

---

## Option A: Modern Perl Wrapper (`retools.pl`)

`retools.pl` wraps your current system `bzip2`, `gzip`, `rsync`, and
`tar` binaries using `lfs setstripe` on Lustre filesystems—no old source
tarballs or C recompilation required.

### A.1. Prerequisites

* **Perl 5.44+** (core modules only; no CPAN dependencies)
* **Lustre client utilities** (`lfs`) and GNU `stat`
* Standard system **`bzip2`**, **`gzip`**, **`rsync`**, and **`tar`**

### A.2. Installation

Install `retools.pl` and create symlinks for the tools you want wrapped
(for example with an `m` prefix in `/usr/local/bin`):

```sh
install -m 755 retools.pl /usr/local/bin/retools.pl

ln -s /usr/local/bin/retools.pl /usr/local/bin/mbzip2
ln -s /usr/local/bin/retools.pl /usr/local/bin/mbunzip2
ln -s /usr/local/bin/retools.pl /usr/local/bin/mgzip
ln -s /usr/local/bin/retools.pl /usr/local/bin/mgunzip
ln -s /usr/local/bin/retools.pl /usr/local/bin/mrsync
ln -s /usr/local/bin/retools.pl /usr/local/bin/mtar
```

> **Tip:** You can also symlink them as `bzip2`, `bunzip2`, `gzip`,
> `gunzip`, `rsync`, and `tar` in `/usr/local/bin` (ahead of `/usr/bin`
> in `PATH`); `retools.pl` resolves its own path to prevent recursive
> `exec` loops.

### A.3. Usage

```sh
# Direct invocation
retools.pl gzip large_dataset.bin
retools.pl tar -cf /lustre/archive.tar /path/to/data

# Symlink invocation
mgzip large_dataset.bin
mbzip2 large_dataset.bin
mtar -czf /lustre/backup.tar.gz /path/to/dir
mrsync /tmp/large_file.dat /lustre/dest/large_file.dat
```

*(Note: `retools.pl` handles `bzip2`/`bunzip2`/`gzip`/`gunzip`, `tar -c`,
and local single-file `rsync`; other modes pass through transparently to
the native system binary.)*

---

## Option B: Legacy C Source Patches (`patch/`)

*(Skip this section if you deleted `patch/` and are using `retools.pl` only.)*

### B.1. Prerequisites

* **bzip2 1.0.6** — patch only applicable against version 1.0.6
* **GNU gzip 1.6** — patch only applicable against version 1.6
* **rsync 3.1.0** — patch only applicable against version 3.1.0
* **GNU tar 1.27.1** — patch only applicable against version 1.27.1
* **Lustre API library** (`liblustreapi`)
* **Libgcrypt** *(optional, required for `tar` hashing support; tested with 1.4.5)*
* **Libgpg-error** *(optional, required for `tar` hashing support; tested with 1.7)*

### B.2. Preparation

Apply each patch to an unpacked standard distribution of the corresponding tool:

#### bzip2

```sh
cd bzip2-1.0.6
patch -p1 < /path/to/patch/bzip2-1.0.6.patch
```

Expected output:
```text
patching file LICENSE
patching file Makefile
patching file bzip2.c
```

#### gzip

```sh
cd gzip-1.6
patch -p1 < /path/to/patch/gzip-1.6.patch
```

Expected output:
```text
patching file COPYING
patching file gzip.c
```

#### rsync

```sh
cd rsync-3.1.0
patch -p1 < /path/to/patch/rsync-3.1.0.patch
```

Expected output:
```text
patching file COPYING
patching file flist.c
patching file generator.c
patching file options.c
patching file receiver.c
patching file rsync.h
patching file syscall.c
patching file util.c
```

#### tar

```sh
cd tar-1.27.1
patch -p1 < /path/to/patch/tar-1.27.1.patch
```

Expected output:
```text
patching file COPYING
patching file lib/rmt.h
patching file src/common.h
patching file src/create.c
patching file src/extract.c
patching file src/list.c
patching file src/names.c
patching file src/sparse.c
patching file src/system.c
patching file src/tar.c
```

### B.3. Build & Installation

Set `CFLAGS` and `LIBS` before `configure` and/or `make`:

```sh
export CFLAGS="-g -O2 -DHAVE_LIBLUSTREAPI"
export LIBS="-llustreapi"
```

To also enable hashing functionality within `tar` (`--print-hash`, `--hash-type`):

```sh
export CFLAGS="-g -O2 -DHAVE_LIBLUSTREAPI -DHAVE_LIBGCRYPT"
export LIBS="-llustreapi -lgpg-error -lgcrypt"
```

Install over the standard system executables (adjust paths as needed):

```sh
cp bzip2-1.0.6/bzip2 /usr/bin
cp bzip2-1.0.6/bzip2 /usr/bin/bunzip2
cp gzip-1.6/gzip /usr/bin
cp gzip-1.6/gzip /usr/bin/gunzip
cp rsync-3.1.0/rsync /usr/bin
cp tar-1.27.1/src/tar /bin
```

> **Note:** `bunzip2` is a renamed `bzip2` and `gunzip` is a renamed
> `gzip`. Do **not** use the `gunzip` shell wrapper created during the
> `gzip` build.

Or install alongside system tools with an `m` prefix:

```sh
cp bzip2-1.0.6/bzip2 /usr/local/bin/mbzip2
cp bzip2-1.0.6/bzip2 /usr/local/bin/mbunzip2
cp gzip-1.6/gzip /usr/local/bin/mgzip
cp gzip-1.6/gzip /usr/local/bin/mgunzip
cp rsync-3.1.0/rsync /usr/local/bin/mrsync
cp tar-1.27.1/src/tar /usr/local/bin/mtar
```

> **Note:** `gzip` will only uncompress when named `gunzip` or `mgunzip`.

---

## Changelog

* **Retools 1.4 (`retools.pl`)**
  * Added standalone Perl 5.44 Lustre-striping wrapper (`retools.pl`) for modern system `bzip2`, `gzip`, `rsync`, and `tar`.
* **Retools 1.3 (5/16/14)**
  * Fixed `gzip` behavior to uncompress when renamed to `gunzip`/`mgunzip`.
* **Retools 1.2 (1/31/14)**
  * Updated all tools to latest.
* **Retools 1.1 (6/24/13)**
  * Added `--print-hash` and `--hash-type` options to `tar` to print checksums of files within archive without extracting (use `-t`).
* **Retools 1.0 (5/10/12)**
  * First external release.

---

## Author & License

* Original Retools by Paul Kolano `<pkolano@gmail.com>`.
* See `COPYING` for license terms.