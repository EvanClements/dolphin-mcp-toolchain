---
name: dolphin-mcp
description: Build, run and drive Felk's Python-scripting Dolphin fork from an MCP client (pi, Claude Code, MCP Inspector) on a native x86_64 Linux host. Use when asked to build Dolphin with scripting, set up the mcp-dolphin bridge, boot a GameCube/Wii title as an automated oracle, read PowerPC memory, inject controller input, savestate, or frame-advance — or when a dolphin_* MCP tool times out or the emulator dies with "Illegal instruction".
---

# Dolphin + mcp-dolphin

Two processes, one loopback socket:

```
MCP client (pi)  ──stdio──▶  mcp-dolphin (node dist/index.js)
                                    │  127.0.0.1:55355  newline-delimited JSON
                                    ▼
                             mcp_bridge.py  (runs INSIDE Dolphin)
                                    │  Felk fork Python modules: memory, controller,
                                    ▼  savestate, event.frameadvance()
                             dolphin-emu (Felk fork, --script)
```

The bridge script is not a plugin: it is a Python file Dolphin executes on its
emulation thread, ticked once per emulated frame. Nothing happens in it while
the emulator is paused.

## One-command setup

If the toolchain is not checked out yet:

```sh
git clone https://github.com/EvanClements/dolphin-mcp-toolchain
cd dolphin-mcp-toolchain
```

```sh
./setup.sh build     # doctor → clone → submodules → cmake → install → npm → register
./setup.sh run       # headless oracle + bridge
./setup.sh verify    # MCP handshake, disc-ID read, frame advance, input
./setup.sh stop
```

Run it from anywhere (it locates itself). `DOLPHIN_PREFIX`
defaults to `~/.local/opt/dolphin-scripting`; the MCP entry is written to
`~/.pi/agent/mcp.json` as `mcpServers.dolphin`.

## It will not build on a rolling distro without these

The fork is a mid-2025 tree; CMake 4 / glibc 2.39+ / Qt 6.9+ / fmt 12 /
pipewire 1.4 + gcc 16 each break it in a different place. The five switches in
`setup.sh` (and `packaging/PKGBUILD`) are the fix:

| switch | symptom without it |
|---|---|
| `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` | `Compatibility with CMake < 3.5 has been removed` in `Externals/mbedtls` |
| `-DUSE_SYSTEM_LIBS=OFF` | `'is_compile_string' is not a member of 'fmt::v12::detail'` |
| `-DUSE_SYSTEM_ICONV=ON` | `conflicting types for 'mbrtowc'` in bundled libiconv 1.14 |
| `-DUSE_SYSTEM_SDL2=ON` | `pw_node_enum_params ... incompatible pointer type` in bundled SDL 2.30.9 |
| `-DQt6Gui_PRIVATE_INCLUDE_DIRS=<qt>/QtGui/<ver>/QtGui` | `qpa/qplatformnativeinterface.h: No such file` |

`-DUSE_SYSTEM_LIBS=OFF` means most libs are statically bundled, so runtime deps
are just Qt6, Python, SDL2, ALSA/Pulse, FFmpeg, X11/EGL.

## `datadir` is not optional

`DATA_DIR` is compiled in as `<prefix>/share/dolphin-emu/`. Build with a custom
prefix and forget `-Ddatadir`, and the binary looks in the *old* prefix for
`sys/`, fails to load `Data/Sys`, raises a Qt resource alert, and — in batch
mode, with no one to click "Ignore" — aborts with **`Illegal instruction (core
dumped)`**. That message means "missing Sys data", not "CPU too old". For a
`/usr` install the defaults are already right; the PKGBUILD passes them
explicitly anyway.

## Running it

```sh
# headless: no window, no GPU, full speed — this is what an agent wants
dolphin-emu --script <bridge.py> -b -v Null -e game.rvz

# interactive: real renderer, still scriptable
DISPLAY=:0 dolphin-emu --script <bridge.py> -e game.rvz
```

- `-b` hides the UI and needs `-e`. Without `-b` you get the normal window and
  can still watch the Scripting panel (View → Scripting) live.
- `--script` is the whole automation story — no clicking "Add New Script".
- `-v Null` is a real video backend: emulation, memory and input all work, and
  the frame loop (which drives the bridge) runs at full speed. Use it for any
  headless/CI/agent run; use `OGL`/`Vulkan` only to see pixels.
- Only **one** dolphin-emu may run: the bridge binds a fixed port and its poll
  loop wedges on a half-closed client. `setup-dolphin-mcp.sh run` refuses to
  start a second instance; `stop` cleans up strays.

## Using the tools

21 tools: `dolphin_ping`, `dolphin_get_info`, `dolphin_read{8,16,32,64}`,
`dolphin_read_range`, `dolphin_write{8,16,32,64}`,
`dolphin_press_gc_buttons`, `dolphin_press_wiimote_buttons`,
`dolphin_set_wiimote_{pointer,acceleration,angular_velocity}`, `dolphin_reset`,
`dolphin_frame_advance`, `dolphin_save_state`, `dolphin_load_state`.

Gotchas that cost time:

- **Addresses are integers, not strings.** `address: 0x80000000` (number) works;
  `"0x80000000"` returns `'str' object cannot be interpreted as an integer`.
- `read16/32/64` require natural alignment; misaligned reads are rounded *down*
  and return the containing word.
- Values are big-endian and are the value the game sees — the bridge swaps.
- `read_range` returns a hex dump; parse bytes out of it (`"R3ME01"` =
  `52 33 4D 45 30 31` at `0x80000000`).
- Calls take effect on the next frame; `frame_advance` is the sync point.
- A ~10 s timeout is `Dolphin bridge call "…" timed out`. Almost always a stale
  dolphin-emu holding the port, or a paused emulator — not a code bug.

## Verifying a boot

```sh
./setup.sh verify
#   ok  disc id @ 0x80000000: R3ME01 (52 33 4D 45 30 31)
#   ok  frame advance: Advanced to frame 774 (waited 3 frames).
```

Disc ID at `0x80000000` is the cheapest possible "did it boot the right image"
check. For Metroid Prime Trilogy (USA) it is `R3ME01`; the front end (`rs5fe`)
loads `rs5mp1/2/3` as separate DOLs, so a single ID only proves the disc, not
which sub-game is live.

## Troubleshooting

| symptom | cause / fix |
|---|---|
| exit 132 / `Illegal instruction`, right after an icon/resource alert | Sys dir missing → rebuild with the right `-Ddatadir`, or run from an install tree |
| port 55355 open but every call times out | two dolphin-emu processes; the listener belongs to the dead one. `pkill -x dolphin-emu`, restart |
| no listener at all | script not loaded (`--script` path wrong), or emulation never started. The bridge prints to Dolphin's **Log window**, not stdout — the shell log stays empty even on success |
| `no system SDL2` / configure fails on `USE_SYSTEM_*` | install the dev package, or drop that switch and patch the bundled lib |
| Vulkan backend unavailable | `Could NOT find WrapVulkanHeaders` — install `vulkan-headers`; OpenGL/Null still work |
| `could not find Qt6Gui_PRIVATE_INCLUDE_DIRS` | Qt ≥ 6.9; pass the path explicitly (see table above) |
| scripting panel greyed out / `Python.h` not found | `python3-dev`-equivalent + a Python whose ABI Dolphin linked (check `ldd … \| grep python`) |

## Where the rest lives

- `setup.sh` — canonical build recipe (also the source of the
  PKGBUILD flags). Read its comment block before changing any switch.
- `smoke.mjs` — the stdio MCP client used by `verify`; run it against
  any build.
- `packaging/` — PKGBUILD(s) + the multi-distro strategy (AppImage > per-distro
  recipes; Flatpak only for end-user installs).
- `.devcontainer/` — reproducible build + headless test environment.
- Upstreams: [Felk/dolphin](https://github.com/Felk/dolphin) (scripting fork),
  [dmang-dev/mcp-dolphin](https://github.com/dmang-dev/mcp-dolphin) (MCP server).
  Neither is vendored here — `setup.sh` clones them into `vendor/`.
