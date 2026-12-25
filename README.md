# pdfium-bundle

A build recipe that produces a fully static [PDFium](https://pdfium.googlesource.com/)
library, so a program can render and manipulate PDFs without requiring PDFium to
be installed — or shipped as a loose shared object beside the executable.

**This project is packaging, not authorship.** PDFium is the PDF library
developed by Google for the Chromium project, and everything this repository
distributes was written by those authors. What is original here is a build
script. Credit belongs upstream; bug reports about PDF rendering belong at
[the PDFium project](https://pdfium.googlesource.com/pdfium/), not here.

## Why this exists

PDFium is excellent and awkward to consume. It is built with Chromium's
toolchain — `depot_tools`, `gclient`, `gn`, `ninja` — which is a large,
opinionated apparatus to stand up if all you want is a `.a` file. The usual
alternatives each have a cost:

- **Ship `pdfium.dll` / `libpdfium.so` beside the binary.** Now you have a
  loose file to sign, notarise, install, and keep in step with the executable —
  and a program that fails at runtime rather than at build time when it goes
  missing.
- **Use a prebuilt from a third party.** Now you are trusting a binary whose
  build configuration you cannot see, at a revision you do not control.
- **Build it yourself, in every project.** Now every project carries the
  Chromium toolchain and a long compile.

This repository does that build once, with the recipe committed and readable,
and emits a plain static library plus headers and a `pkg-config` file. Consumers
link it like any other C library and get a single self-contained executable.

Nothing here is specific to any particular application.

## Released libraries

Each [release](https://github.com/jowharshamshiri/pdfium_bundle/releases) has the
built library for Linux and Windows on x86_64 and macOS on Apple silicon, as an
archive of what [building](#building) leaves in `dist/`, with a `build.txt` that
says what it was built from, by what, and the oldest system it links on.
`SHA256SUMS` has their digests.

An archive is named for the version of this recipe that built it. The PDFium
revision that version builds is in its `pdfium-revision.txt`:

```bash
git show <version>:pdfium-revision.txt
```

[pdfium-render-bundled](https://github.com/jowharshamshiri/pdfium-render-bundled)
downloads and checks them by itself.

### Making the archives of a new version

The archives of a release are built on a clean machine of each platform, from a
fresh clone at the tag, and go into a draft release:

```bash
scripts/release.sh pdfium v1.2.3 /path/to/archives \
    --linux 'ssh linux-builder' 'Ubuntu 24.04, new machine' --sysroot /path/to/sysroot \
    --windows 'ssh windows-builder' 'Windows Server 2025, new machine' \
    --macos env 'macOS 27, Apple silicon'
```

The command is in
[ffmpeg-bundle](https://github.com/jowharshamshiri/ffmpeg-bundle), and the tag it
takes is pdfium-render-bundled's, whose `pdfium-bundle.txt` pins the tag of this
repository to build and release. Each platform's option takes what runs a command on that machine (`ssh` and a
host, or `env` for this one) and how the release describes it. A platform left
out must have its archive in the folder from an earlier run. The command refuses
an archive that names a home folder, was built from another commit, or is not
what its checksum says, and prints the entries for `archives.txt`. Commit those as
pdfium-render-bundled's next version, and tag it: that is the version to depend
on. The same
command with `--publish` in place of the platforms makes the draft public.

## Building

```bash
./build.sh          # Linux, macOS
./build.ps1         # Windows
```

The script clones `depot_tools`, fetches the PDFium source, configures a release
build with no dynamic dependencies, and builds it. The scratch tree is large —
depot_tools, the full PDFium source, and the ninja objects come to roughly
14 GiB — so it is kept outside this repository. Most of a first run is that
download: on a 12-core Linux machine, with the compile held to 4 jobs, fetching
took 13 minutes and compiling under 3. Later runs fetch nothing. Set `PDFIUM_BUILD_DIR` to choose
where it goes; otherwise it lands under `$BUILD_DIR/pdfium`.

### Building for an older Linux

A static library refers to what the headers it was compiled against declare.
Compiled on a distribution with glibc 2.38 or newer, PDFium refers to
`__isoc23_strtol`, which an older glibc does not have, so a program linking it
cannot be built for one. Name a sysroot, a directory with an older
distribution's C and C++ headers in it, and PDFium is compiled against that:

```bash
PDFIUM_SYSROOT=/path/to/sysroot ./build.sh          # Linux only
```

The path is absolute, and one with no `usr/include/features.h` stops the build
before anything is fetched. With none named, PDFium is compiled against the
machine that builds it. Set `PDFIUM_BUNDLE_DIST_DIR` as well to keep the
library a build without a sysroot made: both publish to the same directory
otherwise.

Debug information is left out on every platform, so a debugger shows the names of
PDFium's functions and not their line numbers. The output is in `dist/`:

```
dist/include/    PDFium's public headers
dist/lib/        the static library
dist/pdfium.pc   pkg-config metadata, so consumers can find both
dist/link_flags.txt  what a program links, for a build without pkg-config
dist/licences/   the licences of PDFium and of each component compiled in
```

## Using it

Point `pkg-config` at `dist/` and link normally:

```bash
PKG_CONFIG_PATH=/path/to/pdfium-bundle/dist pkg-config --cflags --libs pdfium
```

From Rust, a `build.rs` that reads the same `.pc` file gets the include path and
link flags without hardcoding anything. PDFium is C++, so a consumer links a C++
standard library too — `pdfium.pc` records which one the build expects.

## Licensing — please read this before distributing anything

PDFium is BSD 3-Clause, which is permissive but not free of obligations: a
binary redistribution must reproduce the copyright notice, the conditions, and
the disclaimer in your documentation or other materials.

More importantly, **PDFium is not a single-licence work.** Its tree pulls in
third-party libraries — FreeType, libjpeg-turbo, libopenjpeg, libpng, zlib,
Skia, Abseil and others — each under its own terms, several with their own
attribution requirements. A static library built from PDFium contains all of
them.

`LICENSE` in this repository carries PDFium's own notice and explains the rest.
What went into a library is in its `licences/`: PDFium's licence and that of
every third-party component a file of which was compiled into it, taken from the
checkout it was built from. Make a product's notice file from that, not from
here.

This is a pointer, not legal advice.
