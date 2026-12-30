# Muxora third-party notices

Muxora's own code is under the MIT license in `LICENSE`. Muxora launches
separate command-line programs in `Muxora.app/Contents/Helpers`. The programs
and their libraries in `Contents/Frameworks` retain their respective terms.
See `Contents/Resources/ThirdParty` for license texts, author credits, and
`vendor-lock.json` for upstream URLs, build inputs and binary hashes.
These programs are provided without warranty as described in their licenses.

## Installed components

| Component | Version | License |
| --- | --- | --- |
| FFmpeg, ffprobe and shared FFmpeg libraries | 9.1 (Homebrew revision 1) | GPL-3.0-or-later, configured with GPL and version 3 enabled |
| dav1d | 1.6.0 | BSD-2-Clause |
| [LAME](https://lame.sourceforge.io/) libmp3lame | 4.1 | LGPL-2.0-or-later |
| mpg123, copyright 1995–2020 Michael Hipp and others | 1.34.1 | LGPL-2.1-only |
| libvmaf | 3.2.1 | BSD-2-Clause-Patent |
| libvpx | 1.17.0 | BSD-3-Clause, see also PATENTS |
| OpenSSL libssl and libcrypto | 4.1.1 | Apache-2.0 |
| Opus | 1.6.1 | BSD-3-Clause, see COPYING for patent information |
| SVT-AV1 | 4.3.0 | BSD-3-Clause-Clear and BSD-2-Clause |
| x264 | r3222 | GPL-2.0-or-later |
| x265 | 4.4 | GPL-2.0-or-later |
| XZ Utils liblzma | 5.8.5 | 0BSD |
| [MKVToolNix](https://mkvtoolnix.download/) mkvpropedit, Moritz Bunkus and contributors | 104.0 | GPL v2 |
| [Qt Core](https://code.qt.io/cgit/qt/qtbase.git/?h=v6.11.2), The Qt Company and contributors | 6.11.2 | GPL-2.0-only option |

Homebrew core formulas are covered by the BSD-2-Clause text in
`Homebrew/LICENSE.txt`. SDL2-compat 2.32.76 and SDL3 3.4.22 (Zlib) are
build inputs with notices retained. Neither SDL library nor the 7-Zip
extraction tool is installed in the app.

## Additional upstream code

The MKVToolNix disk image supplies both mkvpropedit and Qt Core. See
`mkv/COPYING.txt` and section 6 of `mkv/README.txt` for project-wide credits.
The helper contains evidence of libEBML 1.4.7 and libMatroska 1.7.2
(LGPL-2.1-or-later), pugixml (MIT), fmt v12 (see `mkv/fmt-BSD.rst`),
Boost and zlib. Additional notices cover nlohmann JSON (MIT) and
UTF8-CPP (Boost Software License 1.0).

Upstream's `packaging/macos/specs.sh` lists Boost 1.88.0 (BSL-1.0),
GMP 6.3.0 (LGPLv3 or GPLv2), GNU gettext 0.23 (libintl, LGPLv2.1+),
libiconv 1.16 (LGPLv2+), libogg 1.3.4, libvorbis 1.3.7, FLAC 1.5.0
(Xiph BSD notices) and cmark 0.30.3 (see `mkv/cmark.txt`).
Build inputs do not prove that every component is linked into this helper.
The source archive includes supplemental zlib 1.4 sources matching the
version string in mkvpropedit. Rebuilding with the unmodified MKVToolNix
recipe selects zlib 1.3.2 instead. Exact static build provenance is
unverified. Verify source coverage before redistribution.

Qt Core includes third-party code such as PCRE2 and zlib 1.3.2.
`Qt/Attributions.txt` summarizes Qt Base 6.11.2 attribution metadata.
See the accompanying Qt texts and the Apache license in `openssl@4`.
The GPL v2 option appears in Qt Core source headers, including
`src/corelib/kernel/qobject.cpp`. GPL v3 and LGPL v2.1 and v3 texts are
also retained under `mkv` for components offering those terms.

## Sources and local replacement

Use the matching release's `Muxora-ThirdParty-Sources.tar.gz` alongside
the installer. Verify the download with `shasum -a 256 -c SHA256SUMS.txt`
in a directory containing all listed files. Extract the archive with
`tar -xzf Muxora-ThirdParty-Sources.tar.gz` in an empty working directory.
Consult `sources.json`, the archives in `sources/`, and the Homebrew build
commands and patches in `formulas/`. For mkvpropedit follow the MKVToolNix
README and its `packaging/macos/` scripts. For Qt Core, use the Qt Base
sources and matching shared, non-framework configuration. Build for arm64
with the same ABI and install names. A bit-identical rebuild is unverified.

Muxora's packaging script copies binaries, adjusts Mach-O library IDs and
dependency paths and applies local ad hoc signatures. It does not patch
upstream source. See `scripts/bundle.py` for the transformations. You may
modify and replace LGPL libraries and reverse engineer for debugging
those modifications. For a local test, work on a copy of the app, replace
the dylib under its existing filename and inspect it with `otool -L`.
Use `install_name_tool -id @rpath/FILENAME` on the library and
`install_name_tool -change OLD_PATH @loader_path/../Frameworks/FILENAME`
on each affected binary as needed, substituting actual paths and names.
For static code rebuild and replace the helper. Sign each changed binary
first, then the app, for example from the directory containing the copy:

```sh
codesign --force --sign - Muxora.app/Contents/Frameworks/libmp3lame.0.dylib
codesign --force --sign - Muxora.app
codesign --verify --deep --strict Muxora.app
Muxora.app/Contents/Helpers/ffmpeg -version
```

Local ad hoc signatures do not provide Developer ID or notarization.
