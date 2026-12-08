# Packaging — one build recipe, several managers

The build is defined **once**, in `setup.sh`. Everything in
this directory is a thin adapter that calls the same CMake switches. If you find
yourself editing compiler flags in a PKGBUILD, an AppImage recipe and a CI job
separately, the recipe has drifted and something is about to rot.

```
setup.sh          canonical: deps, flags, install layout, verification
   ├── packaging/PKGBUILD           Arch / CachyOS / Manjaro (+ AUR)
   ├── packaging/PKGBUILD.mcp-dolphin
   ├── .devcontainer/               any distro, reproducible build + headless test
   └── (future) packaging/appimage  portable binary for non-Arch x86_64
```

## What a PKGBUILD is actually good for here

A PKGBUILD is **Arch-only**. It is not a route to multi-distro support. What it
is, is the cheapest *executable specification* of this package:

| PKGBUILD field | what it pins down for us |
|---|---|
| `depends` / `makedepends` | the real system-library set, instead of letting CMake auto-detect (which is exactly how we ended up on system `fmt` 12 and bundled SDL 2.30.9) |
| `-DCMAKE_INSTALL_PREFIX=/usr` + `-Ddatadir=/usr/share/dolphin-emu` | Dolphin bakes `DATA_DIR` at configure time; get this wrong and the binary panics on `Data/Sys` and dies with `Illegal instruction` |
| `pkgver()` from `git rev-list --count` | a monotonic version for a fork with no releases |
| `conflicts`/`provides` | keeps `dolphin-emu` installable side by side without file clashes |
| `options=(!lto)` | the scripting fork is not LTO-clean |

Plus: Arch is where the emulator-adjacent audience actually lives, and AUR is a
zero-friction publish path (`dolphin-scripting-git`). Ship that first.

## Matrix, ranked by cost → benefit

| target | cost | benefit | when |
|---|---|---|---|
| `PKGBUILD` (this repo) | hours | Arch users, and it *is* the dependency spec | do it first |
| `.devcontainer` | hours | reproducible builds for contributors/CI; catches missing deps | now |
| **AppImage** | ~1 day | one file, any x86_64 distro, no root | the actual multi-distro answer — build it inside an **old** base (Ubuntu 22.04 / glibc 2.35), never on CachyOS |
| Debian/Fedora recipes | ~1 day each, permanent maintenance | distro package managers | only after the fork's compat switches are upstream, otherwise they rot |
| Flatpak | ~2 days | sandboxed, updatable, distro-neutral | only for an end-user "install and play" story; fights automation (script + disc paths inside the sandbox, libpython in the runtime) |
| Nix flake | ~1 day, expert | bit-reproducible, macOS too | if a Nix user shows up and wants to own it |

Rule of thumb: **one recipe, one portable artifact.** `PKGBUILD` for distro
integration, AppImage for "runs anywhere", devcontainer for "builds anywhere".
Don't maintain three source packages for a fork that changes weekly.

## The durable fix

The five switches in the PKGBUILD exist because this tree is from mid-2025 and
the world moved: CMake 4, glibc 2.39, pipewire 1.4, Qt 6.9, fmt 12. Every
downstream packager will rediscover them independently until they land upstream:

1. `cmake_minimum_required` in `Externals/*` → 3.5+
2. `fmt::detail::is_compile_string` → `fmt::detail::compile_string`
   (`Source/Core/Common/MsgHandler.h`, `Common/Logging/Log.h`)
3. `Externals/libiconv-1.14/lib/loop_wchar.h` → guard the `extern size_t mbrtowc()`
4. `Externals/SDL` → bump to 2.32.x (pipewire `pw_node_enum_params` signature)
5. `Qt6Gui_PRIVATE_INCLUDE_DIRS` → fall back to `Qt6::GuiPrivate`

Send those as PRs to `Felk/dolphin`. Two of them are one-liners. Until then,
keep carrying the flags — they are the entire reason this repo builds on a
2026 rolling distro at all.

## AUR notes

- `pkgname` **must** end in `-git` for a VCS source package; don't call it
  `dolphin`, and don't `provides=('dolphin')`.
- Generate `.SRCINFO` with `makepkg --printsrcinfo > .SRCINFO` before pushing.
- Build in a clean chroot (`makechrootpkg -c`) — `depends` are only honest if
  your host's extra packages can't leak into the build.
- `namcap PKGBUILD *.pkg.tar.zst` catches missing deps; expect it to complain
  about the bundled (statically linked) libraries, which is intended.
