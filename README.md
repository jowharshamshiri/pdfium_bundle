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

The output in `dist/` is around 25 MiB on Linux, and some 280 MiB on macOS, where
Chromium's configuration keeps full debug information in a release build:

```
dist/include/    PDFium's public headers
dist/lib/        the static library
dist/pdfium.pc   pkg-config metadata, so consumers can find both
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
Because this repository builds from an upstream checkout rather than vendoring
it, the authoritative list of what actually went into your binary is the
`LICENSE` file and `third_party/` directory of the checkout your build produced.
Generate any product notice file from that, not from here.

This is a pointer, not legal advice.
