# PX4 离线开发环境 · 从 clone 到仿真 / 实机烧录

本仓库是「自包含」的 PX4 分支：**子模块源码、Xtensa 工具链、Python 包全部在仓库里**。
只要 `git clone` 一次，之后装环境、编译、跑仿真、烧实体飞控都**不需要外网**。

英文参考（清单、校验、刷新方法）：[`Tools/setup/OFFLINE.md`](OFFLINE.md)。

只想知道「环境怎么配、配到什么程度算配好」的同学，直接看
[`环境配置-Ubuntu24.04.md`](环境配置-Ubuntu24.04.md)——那份文档把「刚装好的 Ubuntu 24.04
→ 能直接编译」拆成了可以逐条核对的步骤；本文则覆盖编译、仿真、烧录。

---

## 0. 适用范围

| 项目 | 说明 |
| --- | --- |
| 主机系统 | Ubuntu 22.04 / 24.04，x86_64（`uname -m` 必须是 `x86_64`） |
| 支持的目标 | SITL 仿真、Gazebo Harmonic 仿真、NuttX/STM32 飞控固件（含烧录）、ESP32 交叉编译 |
| 不支持 | macOS、Windows 原生（可用 WSL2，烧录建议用 Windows 侧 python.exe）、Qurt/Hexagon（ModalAI VOXL2 等） |
| 磁盘 | clone 约 2.4 GB，每个 build 目录再加 1–3 GB |
| 需要 root | 装系统包、装 Xtensa 到 `/opt`、装 udev 规则 |

仓库里自带了什么：

| 路径 | 内容 | 大小 |
| --- | --- | --- |
| `src/`、`platforms/`、`Tools/` … | PX4 源码 | - |
| 各子模块目录 | NuttX、mavlink + pymavlink、uavcan、Micro-XRCE-DDS（含 Micro-CDR）、gz/classic 仿真资源等，**`.gitmodules` 已删除** | - |
| `Tools/setup/vendor/toolchains/` | Xtensa ESP32 编译器 13.2.0（2 个分卷） | 107 MB |
| `Tools/setup/vendor/wheels/` | `requirements.txt` 全部 Python 包 | 140 MB |
| `Tools/setup/vendor/MANIFEST.sha256` | 校验和，安装时自动验证 | - |

---

## 1. clone（唯一需要联网的一步）

```bash
git clone git@github.com:Hamiltonking/px4-dev.git ~/px4-dev
cd ~/px4-dev
du -sh .        # ≈ 2.4 GB
```

> ⚠️ 不要再执行 `git submodule update --init`：子模块内容已经是普通文件，仓库里没有 `.gitmodules`。

---

## 2. 安装系统依赖（每台机器一次，走 apt 镜像）

```bash
sudo apt update
sudo apt install -y $(grep -hv '^#' \
    Tools/setup/apt-general.txt \
    Tools/setup/apt-nuttx.txt \
    Tools/setup/apt-sim.txt \
    Tools/setup/apt-gazebo.txt | tr -d ' ')
```

四份清单的作用：

| 清单 | 覆盖内容 | 只有做仿真可以省掉吗 |
| --- | --- | --- |
| `apt-general.txt` | gcc/g++、cmake、ninja、python3-dev/pip、git、ccache… | 不行，必须装 |
| `apt-nuttx.txt` | `gcc-arm-none-eabi`、`gcc-multilib`、`kconfig-frontends`、`genromfs`、`esptool`、`dfu-util`… | 只跑 SITL 可省 |
| `apt-sim.txt` | `libeigen3-dev`、`protobuf-compiler`、`libopencv-dev`、gstreamer… | 不做 SITL 可省 |
| `apt-gazebo.txt` | `gz-harmonic`、`libgz-sim8-dev`、`libsdformat14-dev`…（**OSRF 源，不是 Ubuntu 官方源**） | 不用 Gazebo 可省 |

另外 `apt-hardware.txt` 是可选项（`dfu-util`，只用于 bootloader 救砖），
不装也不影响编译和正常烧录，`--check` 会单独提示而不会报错。

等价的一键方式（会顺便装第 3 步的工具链和 wheels）：

```bash
bash Tools/setup/ubuntu.sh --offline --apt
```

---

## 3. 安装本地工具链 + Python 包（零联网）

```bash
bash Tools/setup/offline_install.sh --hardware
```

做三件事：

1. 把 `vendor/toolchains/` 里的两个分卷拼成 `xtensa-esp-elf-13.2.0-*.tar.xz`，
   校验 sha256，解压到 `/opt/xtensa-esp-elf`，并把 `PATH` 写进 `~/.bashrc`；
2. 用 `pip install --no-index --find-links Tools/setup/vendor/wheels` 装全部 Python 包（不访问 PyPI）；
3. `--hardware`：安装 `Tools/setup/99-px4.rules` 到 `/etc/udev/rules.d/`，并把当前用户加入
   `dialout` 组 —— **之后要重新登录（或重启）才生效**。

校验：

```bash
bash Tools/setup/offline_install.sh --check
```

期望最后一行是：

```
Everything needed for an offline build is present.
```

它会逐项检查：本机 arch/发行版、Xtensa 是否在 PATH、wheels 是否匹配当前 Python 版本
（3.11/3.12）、udev 规则与 `dialout`、四份 apt 清单里缺哪些包。

---

## 4. 构建

### 4.1 SITL 可执行文件

```bash
make px4_sitl_default
# 产物：build/px4_sitl_default/bin/px4
```

### 4.2 飞控固件（NuttX / STM32）

```bash
make px4_fmu-v5_default
# 产物：build/px4_fmu-v5_default/px4_fmu-v5_default.{elf,bin,px4}
```

- 查板子名：`make list_config_targets | grep -i fmu`，
  目录 `boards/<厂商>/<型号>/default.px4board` 对应目标 `make <厂商>_<型号>_default`
- 编译结束会打印 FLASH/RAM 占用
- 加 `-j$(nproc)` 可并行；切换目标不用 `make clean`（不同 build 目录互不影响）

### 4.3 ESP32

```bash
make espressif_esp32_default
```

> 已知问题：该板的上游 `default.px4board` 在 CMake 配置阶段报
> `Cannot specify link libraries for target "nuttx_net"`（`platforms/nuttx/CMakeLists.txt`
> 在 `CONFIG_NET` 未开时也会引用它）。这是**上游板级配置 bug，与离线无关**；
> 工具链本身是好的：`xtensa-esp32-elf-gcc -c any.c` 已验证可用。

---

## 5. 仿真

```bash
make px4_sitl gz_x500             # Gazebo Harmonic + GUI
HEADLESS=1 make px4_sitl gz_x500  # 无 GUI（服务器 / SSH）
make px4_sitl none                # 纯 SITL，不启动 Gazebo
```

启动后进入 `pxh>` 命令行，可用 `commander takeoff`、`listener sensor_gps` 等。
配置文件在 `build/px4_sitl_default/etc/`，日志在 `build/px4_sitl_default/rootfs/log/`。

**离线注意**：只有 `x500` 系列的 world/模型是全本地的。
`baylands`、`forest`、`underwater`、`kth_marinarium`（world）和 `atmos_dual`（模型）
的 SDF 里引用了 Fuel 在线资源，首次加载会联网。离线场景请用 `gz_x500` 系。

---

## 6. 实体飞控（STM32 / NuttX）

### 6.1 烧录固件

```bash
make px4_fmu-v5_default upload
```

- 上传器按 USB VID/PID 自动找板子，不用指定 `/dev/ttyACM*`；
  需要固件里 bootloader 在位（出厂板子都有）
- 卡住 / 板子已在 PX4 里但没进 bootloader 时，用强制模式：

```bash
python3 Tools/px4_uploader.py --force \
    build/px4_fmu-v5_default/px4_fmu-v5_default.px4
```

- `Permission denied: /dev/ttyACM0` → 做第 3 步 `--hardware` 并重新登录，
  或临时 `sudo make ... upload`
- 全流程只用 pyserial + USB，**不访问网络**

### 6.2 串口控制台 / MAVLink shell

```bash
python3 Tools/mavlink_shell.py /dev/ttyACM0      # 交互式 nsh
python3 Tools/px4_uploader.py --help             # 上传器参数
```

### 6.3 bootloader / 救砖

只有**部分**板子在树内提供 bootloader 目标（例如 `ark_fmu-v6x_bootloader`）：

```bash
make list_config_targets | grep bootloader     # 看你的板子有没有
make ark_fmu-v6x_bootloader                    # 有的话可以完全离线重建
```

`px4_fmu-v5` 这类老板的 bootloader 由单独仓库发布，**本仓库不含预编译 bootloader 镜像**；
一旦 bootloader 损坏（变砖），离线机器上只能：

1. 用 ST-Link / J-Link 直接烧写（需要硬件调试器，与仓库无关）；
2. 或用 `dfu-util` 烧一个**已有的** bootloader `.bin`（STM32 DFU 模式，一般按住 BOOT 键上电）：

```bash
dfu-util -a 0 -s 0x08000000 -D <bootloader>.bin
```

`dfu-util` 在可选的 `apt-hardware.txt` 里（`--check` 会提示，缺了不影响编译和正常烧录）。

> 如果需要在离线环境里救砖，我可以把你们用的那几款板子的 bootloader 二进制也放进
> `Tools/setup/vendor/bootloaders/`（需要你指定板子型号，我在有网时拉一次）。

### 6.4 实机这一套需要什么

| 需要 | 说明 | 离线包覆盖 |
| --- | --- | --- |
| `gcc-arm-none-eabi` 等 | 编译固件 | apt（`apt-nuttx.txt`） |
| `python3` + pyserial | 烧录器 `px4_uploader.py` | 仓库 wheels ✅ |
| USB 线 + 数据口 | 直连飞控的 USB | - |
| `dialout` / udev 规则 | 普通用户访问串口 | `--hardware` ✅ |
| bootloader | 出厂即有；部分板子可用 `make <board>_bootloader` 重建，其余为发布产物 | 部分 ✅，见 6.3 |
| QGroundControl | 地面站（可另装 AppImage，**不影响烧录**） | 不在本仓库 |

### 6.5 板子类型差异

| 板子 | `upload` 依赖 | 离线可用 |
| --- | --- | --- |
| PX4 FMU / Pixhawk 系（STM32，NuttX） | USB CDC + pyserial | ✅ |
| CUAV / Auterion 等 FMU 变体 | 同上 | ✅ |
| Skynode | `upload_skynode_usb`（USB）/ `--wifi`（网络） | USB ✅，WiFi 需网络 |
| Raspberry Pi / Navio / BeagleBone / Navigator（Linux 板） | `rsync` + `ssh` 到板子 | 需要板子在局域网（设计如此） |
| ModalAI VOXL2（Qurt/Hexagon） | 高通 Hexagon SDK 工具链 | ❌ 未包含 |

---

## 7. 常见问题

| 现象 | 原因 / 处理 |
| --- | --- |
| `checksum mismatch` | clone 不完整或分卷损坏；重跑 `bash Tools/setup/fetch_vendor.sh --check` |
| `xtensa-esp-elf-gcc: command not found` | 重开 shell，或 `export PATH=$PATH:/opt/xtensa-esp-elf/bin` |
| `pip` 提示要联网 | 用 `offline_install.sh --check` 看 wheels 是否匹配当前 Python；不要手动 `pip install -r` |
| `gz: command not found` | 没装 `apt-gazebo.txt`；纯 SITL 用 `make px4_sitl none` |
| Gazebo 崩溃/黑屏 | 无显卡环境用 `HEADLESS=1`；虚拟机需 3D 加速 |
| `make tests` 想联网 | 单元测试依赖 fuzztest 在 CMake 阶段拉 abseil/re2/googletest/protobuf，离线不做测试 |
| 需要 Python 3.11 的 wheels（Ubuntu 22.04） | 在有网机器执行 `bash Tools/setup/fetch_vendor.sh --no-toolchain --pythons "3.11"`，再 `--manifest-only`，提交后其他人即可用 |
| `espressif_esp32_default` 配置失败 | 上游板级 `nuttx_net` bug，与离线无关 |

---

## 8. 维护者：刷新离线包

```bash
bash Tools/setup/fetch_vendor.sh                   # 工具链 + wheels（3.11/3.12）
bash Tools/setup/fetch_vendor.sh --check           # 校验和 + 嵌套子模块完整性
bash Tools/setup/fetch_vendor.sh --manifest-only   # 只重写 MANIFEST.sha256
bash Tools/setup/fetch_vendor.sh --apt-debs        # 可选：把 Gazebo/SITL 的 .deb 也带上
```

工具链按 SHA-256 固定（`fcef03d8…`），下载被截断会直接报错。
单个文件超过 100 MB 会被 GitHub 拒收，所以工具链用 `split` 切成 60 MB 分卷，安装脚本自动拼接。
