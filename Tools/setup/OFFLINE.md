# Offline build environment

This fork is meant to be cloned and built **without network access**. Every
repository the build used to fetch (git submodules) and every large download
the setup step used to perform (Xtensa compiler, Python packages) is checked
in under `Tools/setup/vendor`.

A complete Chinese walk-through (clone → environment → firmware → simulation →
flashing a real flight controller) is in [`QUICKSTART.zh.md`](QUICKSTART.zh.md).
The environment setup on its own, step by step for Ubuntu 24.04, is in
[`环境配置-Ubuntu24.04.md`](环境配置-Ubuntu24.04.md) (Chinese).
This file is the reference: what is vendored, what each machine still needs,
and what is intentionally not covered.

```bash
git clone <this repo> px4-dev
cd px4-dev

# one-time environment setup, no internet needed
bash Tools/setup/ubuntu.sh --offline --apt     # --apt: use your apt mirror
# ...or, when the distribution packages are already installed:
bash Tools/setup/offline_install.sh --hardware # --hardware: USB access for real boards

# build as usual
make px4_sitl gz_x500        # SITL + Gazebo (Harmonic)
make px4_fmu-v5_default      # NuttX / STM32 firmware
make px4_fmu-v5_default upload  # flash a real flight controller over USB
```

`--offline` never downloads anything: the Xtensa toolchain and the Python
packages come from `Tools/setup/vendor`, and nothing is fetched from PyPI,
GitHub or the OSRF repository.

Check the state of a machine at any time:

```bash
bash Tools/setup/offline_install.sh --check
```

It reports the host, the vendored assets, whether the wheels match the local
Python version and which distribution packages are missing.
`bash Tools/setup/fetch_vendor.sh --check` additionally verifies the
checksums and that every nested submodule of a vendored tree is present.

## What is in the repository (no download)

| Path | Contents | Size |
| --- | --- | --- |
| `src/`, `platforms/`, `Tools/`, ... | upstream sources | - |
| submodule directories | NuttX, mavlink + pymavlink, uavcan/libuavcan, Micro-XRCE-DDS (+ vendored Micro-CDR 2.0.1), gz/gazebo-classic models + plugins, jsbsim, flightgear bridge, modalai mpa, ... — vendored, `.gitmodules` removed | - |
| `Tools/setup/vendor/toolchains/` | Xtensa ESP32 GCC 13.2.0 (espressif crosstool-NG), split into 2 parts because GitHub rejects single files > 100 MB | 112 MB |
| `Tools/setup/vendor/wheels/` | every package from `requirements.txt` + `optional-requirements.txt` | 140 MB |
| `Tools/setup/vendor/MANIFEST.sha256` | checksums, verified by `offline_install.sh` | - |

Because the submodules and the simulation assets are real files, a clone is
around 2 GB; that is the price of not fetching anything at build time.

## What still has to be installed on each machine

These depend on the OS/architecture and are expected to come from the
distribution (they are *not* vendored). The authoritative lists are the
`Tools/setup/apt-*.txt` files; `offline_install.sh --check` prints exactly
which ones are missing.

| List | Needed for | Source |
| --- | --- | --- |
| `apt-general.txt` | every build: compiler, cmake, ninja, python, git, lcov, ... | Ubuntu archive |
| `apt-nuttx.txt` | `make px4_fmu-*` / ESP32 firmware: `gcc-arm-none-eabi`, `gcc-multilib`, `esptool`, `kconfig-frontends`, `genromfs`, `libnewlib-arm-none-eabi`, ... | Ubuntu archive |
| `apt-sim.txt` | SITL: `libeigen3-dev`, `protobuf-compiler`, `libopencv-dev`, gstreamer, geotiff, ... | Ubuntu archive |
| `apt-gazebo.txt` | `make px4_sitl gz_x500`: Gazebo Harmonic (`gz-harmonic`, `libgz-sim8-dev`, `libsdformat14-dev`, ...) | **OSRF repository**, not the Ubuntu archive |

On a machine whose apt mirror is reachable (or a local/offline mirror):

```bash
sudo apt install -y $(grep -hv '^#' Tools/setup/apt-general.txt Tools/setup/apt-nuttx.txt \
                                 Tools/setup/apt-sim.txt Tools/setup/apt-gazebo.txt | tr -d ' ')
```

`Tools/setup/ubuntu.sh --offline --apt` does the same thing for you, including
adding the OSRF repository when apt is allowed.

Other machine-specific requirements:

* **Python 3.11 or 3.12 (x86_64)** with `venv`/`pip`. The vendored wheels are
  built for a specific CPython ABI; `--check` tells you whether your
  interpreter is covered. To add another version (with network, once):

  ```bash
  bash Tools/setup/fetch_vendor.sh --no-toolchain --pythons "3.10"
  bash Tools/setup/fetch_vendor.sh --manifest-only
  ```

* **Root/sudo** for installing the Xtensa toolchain into `/opt` (use
  `--prefix` to install elsewhere) and for apt.
* **Disk space**: ~6 GB for a cloned tree plus a build directory per target.
* **NVIDIA/OpenGL driver** for the Gazebo GUI. Use your normal
  distribution/GPU-vendor procedure; nothing can be vendored for that.

Everything else — compilers for both MCU families, Python modules, all the
source code of the dependencies — is in the tree.

## Truly air-gapped machines (no apt at all)

`apt-gazebo.txt` packages come from the OSRF repository, so they need to be
carried over explicitly. On a machine of the *same* Ubuntu release and
architecture with network access:

```bash
bash Tools/setup/fetch_vendor.sh --no-toolchain --no-wheels --apt-debs
# or, for every list: --apt-debs-all
```

That stores the matching `.deb` files (with their dependencies) in
`Tools/setup/vendor/apt-debs/`. Copy them over and install offline:

```bash
bash Tools/setup/offline_install.sh --apt-debs
```

## Real flight controllers (hardware)

Firmware builds and USB flashing need no network at all:

| Step | Command | Needs |
| --- | --- | --- |
| build firmware | `make px4_fmu-v5_default` | `gcc-arm-none-eabi` from `apt-nuttx.txt` |
| flash | `make px4_fmu-v5_default upload` | pyserial (vendored wheel), USB access |
| force flash / recovery | `python3 Tools/px4_uploader.py --force build/px4_fmu-v5_default/px4_fmu-v5_default.px4` | same |
| serial console | `python3 Tools/mavlink_shell.py /dev/ttyACM0` | same |
| rebuild bootloader | `make <board>_bootloader` (only for boards that ship one, see `make list_config_targets | grep bootloader`) | same |
| STM32 DFU recovery | `dfu-util -a 0 -s 0x08000000 -D <bootloader>.bin` | `dfu-util` (`apt-hardware.txt`, optional) + a bootloader image |

USB access for a non-root user:

```bash
bash Tools/setup/offline_install.sh --hardware   # udev rules + dialout group
```

It installs `Tools/setup/99-px4.rules` into `/etc/udev/rules.d/99-px4-dev.rules`
(PX4/STM32/ESP32/CP210x/CH34x USB IDs) and adds the current user to `dialout`;
log out and back in (or reboot) afterwards. Without it, flashing still works
as root.

Board families that differ:

| Board | `upload` implementation | Offline |
| --- | --- | --- |
| PX4 FMU / Pixhawk (STM32, NuttX) | `Tools/px4_uploader.py` over USB CDC | yes |
| CUAV / Auterion FMU variants | same | yes |
| Skynode | `Tools/auterion/upload_skynode.sh` (USB, `--wifi` for network) | USB yes, WiFi needs network |
| Raspberry Pi / Navio / BeagleBone / Navigator | `rsync` + `ssh` to the board | needs the board on the LAN, by design |
| ModalAI VOXL2 (Qurt / Hexagon) | Qualcomm Hexagon SDK toolchain | **not covered** |

## Remaining network access in this tree

These are the only places left that may reach the network, and none of them
is needed for a normal firmware/SITL build:

| What | When | How to avoid |
| --- | --- | --- |
| `CONFIG_UXRCE_DDS_CLIENT_USE_DDS_V3` | the v3 client builds Micro-CDR 2.0.2 from git; only the v2 client (default) has the vendored Micro-CDR 2.0.1 | keep the default v2 client |
| Gazebo worlds `baylands`, `forest`, `underwater`, `kth_marinarium`, model `atmos_dual` | their SDF references Fuel (`fuel.gazebosim.org`), so gz downloads models when the world is first loaded | use the `x500` family worlds, whose models are vendored |
| `make tests` / `BUILD_TESTING` | unit tests only: fuzztest's CMake fetches abseil, re2, googletest, protobuf, nlohmann-json | do not build tests offline |
| `make bloaty_compare_master` | opt-in now (`-DPX4_BLOATY_COMPARE_MASTER=1`), downloads a reference ELF from S3 | leave it off |
| `Tools/setup/ubuntu.sh` without `--offline` | legacy online setup path | use `--offline` |
| `Tools/setup/macos.sh`, `Tools/setup/arch.sh` | non-Ubuntu hosts (Homebrew/pacman) | not covered by the vendored bundle |
| `make <linux_board>_upload` (`raspberrypi`, `navio2`, `beaglebone`, `navigator`) | copies the binary to the board over SSH | the board must be reachable on the LAN by design |
| `upload_skynode_wifi` | flashes a Skynode over the air | use `upload_skynode_usb` instead |
| Qurt / Hexagon builds (VOXL2), macOS builds | vendor toolchains that are not vendored here | out of scope for this bundle |
| pre-built bootloader images for boards without an in-tree `*_bootloader` target | released separately by PX4 (e.g. FMUv5); only needed to rescue a bricked board | supply them in `Tools/setup/vendor/bootloaders/` if you need offline recovery |
| Gazebo packages, distribution packages | machine setup | see the tables above |

`Tools/setup/Dockerfile` still builds a normal networked image; when building
it offline, install the apt packages first and run `ubuntu.sh --offline`.

## Refreshing the bundle

On a machine with network access, after changing `requirements.txt` or to
pick up a new toolchain:

```bash
bash Tools/setup/fetch_vendor.sh                  # toolchain + wheels (3.11, 3.12)
bash Tools/setup/fetch_vendor.sh --check          # verify checksums
bash Tools/setup/fetch_vendor.sh --manifest-only  # only update MANIFEST.sha256
```

The toolchain is pinned by SHA-256 in `fetch_vendor.sh`
(`fcef03d8...`); a truncated download is detected and rejected, which is what
produced the unusable `xtensa-esp-elf-*.tar.xz` files in earlier attempts.

## Troubleshooting

* **`checksum mismatch`** — the clone is incomplete (e.g. a partial checkout
  or a Git LFS-less transfer). Re-clone or re-run `fetch_vendor.sh --check`.
* **`xtensa-esp-elf-gcc: command not found`** — the toolchain was installed
  but `PATH` is stale: open a new shell, or
  `export PATH=$PATH:/opt/xtensa-esp-elf/bin`.
* **pip wants to reach the network** — it should have been called with
  `--no-index --find-links .../vendor/wheels`; verify with
  `bash Tools/setup/offline_install.sh --check`, which also checks that the
  wheels match your Python version.
* **`gz: command not found`** — the Gazebo packages are not installed; see
  `apt-gazebo.txt` above. SITL itself (`make px4_sitl none`) works without
  them.
