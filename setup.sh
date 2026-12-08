#!/usr/bin/env bash
# setup.sh — build Felk's Python-scripting Dolphin fork + the mcp-dolphin bridge
# on a native x86_64 Linux host, then drive the emulator over MCP.
#
#   ./setup.sh build     # default: deps -> clone -> configure -> compile -> install -> bridge -> register
#   ./setup.sh doctor    # report missing build/runtime packages
#   ./setup.sh run       # start the headless oracle with the bridge loaded
#   ./setup.sh stop
#   ./setup.sh status
#   ./setup.sh verify    # MCP handshake + disc-ID read + frame advance + input
#   ./setup.sh clean     # remove vendor/ and build trees (keeps the install)
#
# Everything is idempotent: re-running build re-uses the clones and the
# incremental build tree.
#
# Env: DOLPHIN_PREFIX, GAME, VIDEO_BACKEND, JOBS, DOLPHIN_USERDIR,
#      SKIP_MCP_REGISTRATION=1 (CI / don't touch the host's MCP config)
set -euo pipefail

# ---------------------------------------------------------------- configuration
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VENDOR_DIR="$REPO_ROOT/vendor"
RUN_DIR="$REPO_ROOT/.run"

DOLPHIN_URL="${DOLPHIN_URL:-https://github.com/Felk/dolphin}"
DOLPHIN_REF="${DOLPHIN_REF:-master}"          # scripting-preview4 for the tagged release
DOLPHIN_SRC="${DOLPHIN_SRC:-$VENDOR_DIR/dolphin}"
DOLPHIN_BUILD="${DOLPHIN_BUILD:-$DOLPHIN_SRC/build}"
DOLPHIN_PREFIX="${DOLPHIN_PREFIX:-$HOME/.local/opt/dolphin-scripting}"

MCP_URL="${MCP_URL:-https://github.com/dmang-dev/mcp-dolphin}"
MCP_SRC="${MCP_SRC:-$VENDOR_DIR/mcp-dolphin}"
MCP_BRIDGE="${MCP_BRIDGE:-$MCP_SRC/bridge/mcp_bridge.py}"
MCP_PORT="${MCP_PORT:-55355}"

DISC_DIR="${DISC_DIR:-$REPO_ROOT/disc}"     # extra place to look for a disc image
GAME="${GAME:-}"                               # override; else first .rvz/.iso in $DISC_DIR
VIDEO_BACKEND="${VIDEO_BACKEND:-Null}"         # Null = headless-safe; "OGL"/"Vulkan" needs a display
DOLPHIN_USERDIR="${DOLPHIN_USERDIR:-}"         # -u: isolate NAND/saves/config for the oracle
JOBS="${JOBS:-$(nproc)}"
PIDFILE="${PIDFILE:-$RUN_DIR/oracle.pid}"
LOG="${LOG:-$RUN_DIR/oracle.log}"
PI_MCP_JSON="${PI_MCP_JSON:-$HOME/.pi/agent/mcp.json}"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- dependencies
# Package names are Debian/Arch flavoured; doctor only warns, never installs.
REQUIRED_BUILD=(git cmake ninja gcc g++ pkg-config python3)
REQUIRED_LIBS=(
  "Qt6Gui Qt6Widgets Qt6Svg:qt6-base"
  "sdl2:sdl2-compat"
  "libusb-1.0:libusb"
  "libevdev:libevdev"
  "bluez:bluez-libs"
  "alsa:alsa-lib"
  "libpulse:pulseaudio"
  "libavcodec:ffmpeg"
  "miniupnpc:miniupnpc"
  "libcurl:curl"
  "x11:xorg-x11"
  "xrandr:xorg-x11"
  "libzstd:zstd"
  "liblzma:xz"
)

doctor() {
  local missing=() pkg
  for pkg in "${REQUIRED_BUILD[@]}"; do have "$pkg" || missing+=("$pkg"); done
  have python3 && ! python3 -c 'import sysconfig,os,sys; sys.exit(0 if os.path.exists(os.path.join(sysconfig.get_paths()["include"],"Python.h")) else 1)' \
    && missing+=("python3-headers")

  local lib
  for entry in "${REQUIRED_LIBS[@]}"; do
    lib="${entry%%:*}"
    pkg-config --exists "$lib" 2>/dev/null || warn "missing dev package: ${entry##*:}  (pkg-config '$lib')"
  done

  if ((${#missing[@]})); then
    warn "missing commands: ${missing[*]}"
    warn "Arch:   sudo pacman -S --needed base-devel git cmake ninja python qt6-base sdl2-compat \\"
    warn "          libusb libevdev bluez-libs alsa-lib libpulse ffmpeg miniupnpc curl \\"
    warn "          libx11 libxrandr libxi libxext mesa libdrm zstd xz vulkan-headers"
    warn "Debian: sudo apt install build-essential git cmake ninja-build python3-dev qt6-base-dev \\"
    warn "          libsdl2-dev libusb-1.0-0-dev libevdev-dev libbluetooth-dev libasound2-dev \\"
    warn "          libpulse-dev libavcodec-dev libminiupnpc-dev libcurl4-openssl-dev \\"
    warn "          libx11-dev libxrandr-dev libxi-dev libgl1-mesa-dev libdrm-dev zstd liblzma-dev"
  else
    say "build toolchain present"
  fi
  have node && node -e 'process.exit(+process.versions.node.split(".")[0] >= 22 ? 0 : 1)' \
    || warn "node >= 22 is required by mcp-dolphin (found: $(node --version 2>/dev/null || echo none))"
}

# ---------------------------------------------------------------- repos
ensure_clone() { # url dir ref
  if [[ -d "$2/.git" ]]; then
    say "repo present: $2"
    git -C "$2" fetch --quiet --tags origin || warn "fetch failed (offline?) — using local state"
  else
    say "cloning $1 -> $2"
    git clone --recurse-submodules --shallow-submodules "$1" "$2"
  fi
  if [[ -n "${3:-}" ]]; then
    git -C "$2" rev-parse --verify --quiet "$3" >/dev/null || git -C "$2" fetch origin "$3"
    git -C "$2" checkout --quiet "$3" 2>/dev/null || true
  fi
}

ensure_submodules() {
  say "submodules"
  git -C "$DOLPHIN_SRC" submodule update --init --recursive --depth 1
}

# ---------------------------------------------------------------- dolphin build
# The fork is a mid-2025 tree. On a rolling distro (cmake 4, glibc 2.42, fmt 12,
# pipewire 1.x, Qt 6.12, gcc 16) it needs these switches:
#   CMAKE_POLICY_VERSION_MINIMUM  bundled libs still say cmake_minimum_required(<3.5)
#   USE_SYSTEM_LIBS=OFF           pin every vendored dep; system fmt 12 removed
#                                 fmt::detail::is_compile_string
#   USE_SYSTEM_ICONV=ON           bundled libiconv 1.14 conflicts with glibc mbrtowc
#   USE_SYSTEM_SDL2=ON            bundled SDL 2.30.9 breaks on pipewire >= 1.4
#   Qt6Gui_PRIVATE_INCLUDE_DIRS   Qt >= 6.9 no longer exports qpa/ private headers
dolphin_cmake_args() {
  local args=(
    -G Ninja
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$DOLPHIN_PREFIX"
    -Ddatadir="$DOLPHIN_PREFIX/share/dolphin-emu"
    -DENABLE_TESTS=OFF
    -DENABLE_ANALYTICS=OFF
    -DUSE_DISCORD_PRESENCE=OFF
    -DUSE_SYSTEM_LIBS=OFF
  )
  # cmake >= 4 rejects <3.5 compatibility outright
  if [[ "$(cmake -E capabilities | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"]["major"])')" -ge 4 ]]; then
    args+=(-DCMAKE_POLICY_VERSION_MINIMUM=3.5)
  fi
  # glibc provides iconv; only use the system copy when there is no libiconv package
  if ! pkg-config --exists libiconv 2>/dev/null; then
    args+=(-DUSE_SYSTEM_ICONV=ON)
  fi
  if pkg-config --exists sdl2 2>/dev/null; then
    args+=(-DUSE_SYSTEM_SDL2=ON)
  fi
  local qtver qth private
  if have qtpaths6 && qtver="$(pkg-config --modversion Qt6Gui 2>/dev/null)"; then
    qth="$(qtpaths6 --query QT_INSTALL_HEADERS)"
    private="$qth/QtGui/$qtver/QtGui"
    [[ -d "$private" ]] && args+=(-DQt6Gui_PRIVATE_INCLUDE_DIRS="$private")
  fi
  printf '%s\n' "${args[@]}"
}

build_dolphin() {
  ensure_clone "$DOLPHIN_URL" "$DOLPHIN_SRC" "$DOLPHIN_REF"
  ensure_submodules
  local -a args=()
  mapfile -t args < <(dolphin_cmake_args)
  say "cmake configure -> $DOLPHIN_BUILD"
  cmake -S "$DOLPHIN_SRC" -B "$DOLPHIN_BUILD" "${args[@]}"
  say "compile (-j$JOBS)"
  cmake --build "$DOLPHIN_BUILD" -j "$JOBS"
  say "install -> $DOLPHIN_PREFIX"
  cmake --install "$DOLPHIN_BUILD"
}

build_mcp() {
  ensure_clone "$MCP_URL" "$MCP_SRC" ""
  say "npm install / build (mcp-dolphin)"
  ( cd "$MCP_SRC" && npm install --silent && npm run build --silent )
  if [[ ! -f "$MCP_BRIDGE" ]]; then
    say "exporting bridge script -> $MCP_BRIDGE"
    node "$MCP_SRC/dist/index.js" --print-bridge > "$MCP_BRIDGE"
  fi
}

# ---------------------------------------------------------------- MCP registration
register_mcp() {
  if [[ "${SKIP_MCP_REGISTRATION:-0}" == "1" ]]; then
    say "SKIP_MCP_REGISTRATION=1 — not touching $PI_MCP_JSON"; return
  fi
  [[ -f "$PI_MCP_JSON" ]] || { warn "no $PI_MCP_JSON — skipping pi registration"; return; }
  have jq || { warn "jq not installed — skipping pi registration"; return; }
  local entry
  entry="$(jq -n --arg node "$(command -v node)" --arg entry "$MCP_SRC/dist/index.js" --arg port "$MCP_PORT" '
    { command: $node,
      args: [$entry],
      env: { DOLPHIN_BRIDGE_PORT: $port, DOLPHIN_BRIDGE_HOST: "127.0.0.1" },
      exposure: "direct",
      description: "Dolphin (Felk scripting fork): PowerPC memory r/w, GCC+Wii Remote input, savestates, frame advance" }')"
  if jq -e '.mcpServers.dolphin' "$PI_MCP_JSON" >/dev/null 2>&1; then
    say "mcp.json already has mcpServers.dolphin"
  else
    jq --argjson e "$entry" '.mcpServers.dolphin = $e' "$PI_MCP_JSON" > "$PI_MCP_JSON.tmp" \
      && mv "$PI_MCP_JSON.tmp" "$PI_MCP_JSON"
    say "registered mcpServers.dolphin in $PI_MCP_JSON (restart pi to load it)"
  fi
}

# ---------------------------------------------------------------- run / stop
pick_game() {
  if [[ -n "$GAME" ]]; then printf '%s\n' "$GAME"; return; fi
  local dir f
  for dir in "$DISC_DIR" "$PWD" "$PWD/disc"; do
    [[ -d "$dir" ]] || continue
    f="$(find "$dir" -maxdepth 1 -type f \( -iname '*.rvz' -o -iname '*.iso' -o -iname '*.gcm' -o -iname '*.wbfs' \) 2>/dev/null | head -1)"
    [[ -n "$f" ]] && { printf '%s\n' "$f"; return; }
  done
  die "no disc image found (looked in $DISC_DIR, $PWD) — set GAME=/path/to/game.rvz"
}

oracle_running() {
  [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null
}

# Any dolphin-emu holds the single bridge port, and the bridge's poll loop wedges
# on a client that died mid-request — so never run two.
stray_oracles() { pgrep -x dolphin-emu 2>/dev/null || true; }

cmd_run() {
  oracle_running && die "already running (pid $(cat "$PIDFILE")) — run '$0 stop'"
  local stray; stray="$(stray_oracles)"
  [[ -z "$stray" ]] || die "dolphin-emu already running outside this pidfile (pids: $(echo $stray)) — run '$0 stop'"
  [[ -x "$DOLPHIN_PREFIX/bin/dolphin-emu" ]] || die "dolphin not installed — run '$0 build'"
  [[ -f "$MCP_BRIDGE" ]] || die "bridge missing — run '$0 build'"
  local game; game="$(pick_game)"
  local -a extra=()
  [[ -n "$DOLPHIN_USERDIR" ]] && extra+=(-u "$DOLPHIN_USERDIR")
  mkdir -p "$RUN_DIR"
  say "game:      $game"
  say "backend:   $VIDEO_BACKEND   bridge: 127.0.0.1:$MCP_PORT"
  setsid nohup "$DOLPHIN_PREFIX/bin/dolphin-emu" \
      --script "$MCP_BRIDGE" \
      -b -v "$VIDEO_BACKEND" "${extra[@]}" \
      -e "$game" >"$LOG" 2>&1 </dev/null &
  echo $! > "$PIDFILE"
  local i
  for i in $(seq 1 60); do
    if ss -ltn 2>/dev/null | grep -q ":$MCP_PORT "; then
      say "bridge listening (pid $(cat "$PIDFILE"), log $LOG)"
      return 0
    fi
    sleep 1
  done
  warn "bridge did not open port $MCP_PORT in 60s — see $LOG"
  cmd_status
  return 1
}

cmd_stop() {
  local stopped=0
  if oracle_running; then
    kill "$(cat "$PIDFILE")" 2>/dev/null && stopped=1
  fi
  rm -f "$PIDFILE"
  # mop up anything that escaped the pidfile
  if [[ -n "$(stray_oracles)" ]]; then
    pkill -x dolphin-emu 2>/dev/null && stopped=1
  fi
  [[ $stopped -eq 1 ]] || { say "not running"; return 0; }
  local i
  for i in $(seq 1 10); do [[ -z "$(stray_oracles)" ]] && break; sleep 1; done
  [[ -n "$(stray_oracles)" ]] && pkill -9 -x dolphin-emu 2>/dev/null
  say "stopped"
}

cmd_status() {
  if oracle_running; then
    echo "dolphin: running (pid $(cat "$PIDFILE"), $(ps -o pcpu=,etime= -p "$(cat "$PIDFILE")" | xargs))"
  else
    echo "dolphin: not running"
  fi
  if ss -ltn 2>/dev/null | grep -q ":$MCP_PORT "; then
    echo "bridge:  listening on 127.0.0.1:$MCP_PORT"
  else
    echo "bridge:  no listener on 127.0.0.1:$MCP_PORT"
  fi
  [[ -f "$LOG" ]] && { echo "--- tail $LOG ---"; tail -5 "$LOG"; }
}

# ---------------------------------------------------------------- verify
cmd_verify() {
  ss -ltn 2>/dev/null | grep -q ":$MCP_PORT " \
    || die "no bridge on 127.0.0.1:$MCP_PORT — run '$0 run' first"
  [[ -f "$REPO_ROOT/smoke.mjs" ]] || die "smoke.mjs missing"
  node "$REPO_ROOT/smoke.mjs" --server "$MCP_SRC/dist/index.js"
}

cmd_clean() {
  say "removing vendor/ and build trees"
  rm -rf "$DOLPHIN_SRC" "$MCP_SRC" "$RUN_DIR"
  say "kept: $DOLPHIN_PREFIX (pass DOLPHIN_PREFIX=... to change)"
}

cmd_build() {
  doctor
  build_dolphin
  build_mcp
  register_mcp
  say "done"
  cat <<EOF

Next:
  $0 run       # start headless oracle + bridge
  $0 verify    # MCP handshake, disc-ID read, frame advance
  $0 status
EOF
}

case "${1:-build}" in
  build|install)  cmd_build ;;
  doctor|deps)    doctor ;;
  clean)          cmd_clean ;;
  run|start)      cmd_run ;;
  stop)           cmd_stop ;;
  status)         cmd_status ;;
  verify|test)    cmd_verify ;;
  -h|--help|help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
  *) die "unknown command: $1 (build|doctor|run|stop|status|verify|clean)" ;;
esac
