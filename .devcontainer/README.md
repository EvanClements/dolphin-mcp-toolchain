# Devcontainer — Dolphin/MCP oracle toolchain

Scoped to the emulator + MCP bridge, **not** the Android port (that needs
`.NET 8`, the Android SDK/NDK and JDK 21, and belongs in its own image).

```sh
# VS Code: "Dev Containers: Reopen in Container"
# or, without VS Code:
docker build -t dolphin-mcp-dev .devcontainer
docker run --rm -it --shm-size=2g -v "$PWD:/workspace" dolphin-mcp-dev \
  bash -lc './setup.sh build && ./setup.sh run && ./setup.sh verify'
```

Why an Arch base: the five compatibility switches in
`setup.sh` are exactly what this tree needs against CMake 4 /
glibc 2.42 / Qt 6.12 / fmt 12 / pipewire 1.4 / gcc 16. Pinning the image to the
environment the recipe was validated on removes a whole class of "works on my
machine" failures. The cost is that the image drifts as Arch rolls — pin a
digest (`archlinux@sha256:…`) if you need byte-identical rebuilds.

**What this container is not:** a portability story. Binaries built here link
this image's glibc and Qt, so they won't run on older distros. For that, rebuild
the same recipe on an old base (Ubuntu 22.04, glibc 2.35) and emit an AppImage —
see `packaging/README.md`.

## Graphics inside the container

`-v Null` (the default in `setup-dolphin-mcp.sh run`) needs no GPU and no
display, and is what automated runs should use. For actual frames, uncomment the
X11 mount and `DISPLAY` in `devcontainer.json`; NVIDIA also requires the host
driver libs:

```jsonc
"runArgs": [
  "--shm-size=2g", "--init", "--gpus", "all",
  "--device", "/dev/dri"
],
```

PulseAudio for sound is usually not worth wiring up in a container — emulation,
memory access and input do not depend on it.
