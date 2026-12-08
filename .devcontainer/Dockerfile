# Reproducible build environment for the Dolphin/MCP oracle toolchain.
#
# Deliberately Arch-based: this is the exact distro family the recipe in
# tools/setup-dolphin-mcp.sh was validated on (cmake 4, glibc 2.42, Qt 6.12,
# fmt 12, pipewire 1.4, gcc 16). Debian/Ubuntu bases need a *different* switch
# set — see packaging/README.md before swapping this base.
#
# Note the portability tradeoff: binaries built here link glibc from this image,
# so they are not redistribution artifacts. For a portable build, rebuild the
# same recipe on an old base (Ubuntu 22.04 / glibc 2.35) and wrap it as an
# AppImage. Development speed and binary portability pull in opposite directions.
FROM archlinux:latest

ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000

RUN pacman -Syu --noconfirm --needed \
      base-devel git cmake ninja pkgconf python \
      qt6-base qt6-tools \
      sdl2-compat libusb libevdev bluez-libs \
      alsa-lib libpulse ffmpeg miniupnpc curl \
      libx11 libxrandr libxi libxext libegl mesa libdrm libdecor \
      pipewire zstd xz enet hidapi vulkan-headers \
      nodejs npm jq sudo gdb strace tcpdump \
 && pacman -Scc --noconfirm

# Non-root user so workspace files are not root-owned on the host.
RUN if ! getent group "${USER_GID}" >/dev/null; then groupadd -g "${USER_GID}" "${USERNAME}"; fi \
 && useradd -m -u "${USER_UID}" -g "${USER_GID}" -G wheel -s /bin/bash "${USERNAME}" \
 && echo '%wheel ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/wheel \
 && chmod 0440 /etc/sudoers.d/wheel

USER ${USERNAME}
WORKDIR /workspace

# Warm nothing here on purpose: the repos are cloned by the setup script, and
# baking them into the image would freeze a fork that is meant to track upstream.
CMD ["/bin/bash"]
