# dolphin-mcp-toolchain

Build [Felk's Python-scripting Dolphin fork](https://github.com/Felk/dolphin) on a
modern native Linux host, and drive the emulator from any MCP client — read
PowerPC memory, inject GameCube/Wii Remote input, savestate, frame-advance.

One script clones, configures, compiles, installs, wires up the
[mcp-dolphin](https://github.com/dmang-dev/mcp-dolphin) bridge and registers the
MCP server. One command starts a headless oracle. One command proves it works.

```sh
./setup.sh build     # deps → clone → configure → compile → install → bridge → register
./setup.sh run       # headless Dolphin (Null video backend) + bridge on 127.0.0.1:55355
./setup.sh verify    # MCP handshake → disc ID @ 0x80000000 → frame advance → input
```

```
MCP client  ──stdio──▶  mcp-dolphin (node)
                              │  127.0.0.1:55355, newline-delimited JSON
                              ▼
                       mcp_bridge.py  (runs inside Dolphin's emulation thread)
                              ▼
                       dolphin-emu --script
```

`verified` output on Metroid Prime Trilogy (USA), CachyOS, gcc 16, Qt 6.12:

```
  ok    handshake: mcp-dolphin 0.2.0
  ok    tools/list: 21 tools
  ok    dolphin_ping: OK — bridge v0.3.0 (Felk Python fork)
  ok    disc id @ 0x80000000: R3ME01 (52 33 4D 45 30 31)
  ok    frame advance: Advanced to frame 772 (waited 2 frames).
  ok    wiimote A: Set Wii Remote port 0: A
```

## Why this exists

Mainline Dolphin has no Python. Felk's fork is the only living scripting path
with memory/controller/savestate/frame-loop access, and mcp-dolphin is a good
bridge — but the fork is a mid-2025 tree, and every current distro moved under
it. `setup.sh` carries the five switches that make it build, each one pinning a
specific break:

| switch | failure without it |
|---|---|
| `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` | CMake 4: `Compatibility with CMake < 3.5 has been removed` (`Externals/mbedtls`) |
| `-DUSE_SYSTEM_LIBS=OFF` | system fmt 12 removed `fmt::detail::is_compile_string` |
| `-DUSE_SYSTEM_ICONV=ON` | bundled libiconv 1.14 redeclares `mbrtowc`; clashes with glibc ≥ 2.39 |
| `-DUSE_SYSTEM_SDL2=ON` | bundled SDL 2.30.9 breaks on pipewire ≥ 1.4 (`pw_node_enum_params`) |
| `-DQt6Gui_PRIVATE_INCLUDE_DIRS=…` | Qt ≥ 6.9 stopped exporting `qpa/` private headers |

And one that isn't a switch: `DATA_DIR` is compiled in as
`<prefix>/share/dolphin-emu/`. Install with a custom prefix, forget
`-Ddatadir`, and Dolphin can't find `Data/Sys` — in batch mode the "Ignore and
continue?" alert has nobody to click it, so it aborts with **`Illegal
instruction (core dumped)`**. That message means "missing Sys data", not "CPU
too old".

## Requirements

- x86_64 Linux, gcc/clang, CMake ≥ 3.13 (works on 4.x), Ninja, Python 3 **with
  development headers**, Node ≥ 22
- Qt6, SDL2, libusb, libevdev, BlueZ, ALSA, PulseAudio, FFmpeg, X11/EGL, zstd
- `./setup.sh doctor` prints the exact `pacman`/`apt` line for what's missing
- A disc image you dumped yourself (`.rvz`, `.iso`, `.wbfs`, `.gcm`)

Install prefix defaults to `~/.local/opt/dolphin-scripting`; nothing needs root.

## Running

```sh
./setup.sh run                      # headless: -v Null, no window, no GPU, full speed
GAME=/path/to/game.iso ./setup.sh run
VIDEO_BACKEND=Vulkan ./setup.sh run # real renderer (needs a display)
DOLPHIN_USERDIR=/tmp/oracle ./setup.sh run   # isolate NAND/saves from your real profile
./setup.sh status | stop
```

`-b -v Null --script … -e …` is the whole automation story: no clicking, no
window, and the frame loop that ticks the bridge still runs at full speed.

## Using the tools

`dolphin_ping`, `dolphin_get_info`, `dolphin_read{8,16,32,64}`,
`dolphin_read_range`, `dolphin_write{8,16,32,64}`,
`dolphin_press_gc_buttons`, `dolphin_press_wiimote_buttons`,
`dolphin_set_wiimote_{pointer,acceleration,angular_velocity}`, `dolphin_reset`,
`dolphin_frame_advance`, `dolphin_save_state`, `dolphin_load_state`.

Three things that cost everybody time:

- **Addresses are integers.** `address: 0x80000000` works; `"0x80000000"`
  returns `'str' object cannot be interpreted as an integer`.
- **One emulator at a time.** The bridge binds a fixed port and its poll loop
  wedges on a half-closed client. `run` refuses to start a second instance;
  `stop` cleans up strays.
- **The bridge logs into Dolphin's Log window, not stdout.** A shell log that
  stays empty after a successful start is expected.

## Packaging

`packaging/` has a `PKGBUILD` (`dolphin-scripting-git`) and one for the MCP
server, plus the reasoning for the distro matrix: **one recipe, one portable
artifact** — PKGBUILD for Arch, AppImage built on an *old* glibc for everyone
else, devcontainer for reproducible builds. Per-distro recipes and Flatpak are
explicitly ranked and deferred; see `packaging/README.md`.

## Devcontainer

`.devcontainer/` is Arch-based on purpose: it is the environment the recipe was
validated on. It is a *build and headless-test* environment, not a portability
story — binaries link the image's glibc.

## Skill

`skills/dolphin-mcp/SKILL.md` is an agent skill covering setup, usage, the
address map, and every failure mode above. Install it:

```sh
ln -s "$PWD/skills/dolphin-mcp" ~/.agents/skills/dolphin-mcp
```

## Legal

No game code or assets here. *Dolphin* is GPL-2.0-or-later, mcp-dolphin is MIT;
this repo only carries build glue, packaging and docs (MIT, see `LICENSE`). You
must dump your own discs — and nothing in this project bypasses disc protection.
