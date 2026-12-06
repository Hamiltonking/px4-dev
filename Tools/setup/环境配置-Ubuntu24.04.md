# PX4 环境配置步骤（Ubuntu 24.04）

本文把「一台刚装好的 Ubuntu 24.04 机器 → 能直接 `make` 编译」的步骤写全，
只讲**环境配置**；编译、飞仿真、烧录实机的操作细节见 [`QUICKSTART.zh.md`](QUICKSTART.zh.md)，
离线包的内容清单与校验方法见 [`OFFLINE.md`](OFFLINE.md)。

> **为什么这套流程不需要从外网下载工具链**
>
> 本仓库是「自包含」的 PX4 分支：子模块源码、Xtensa（Tensilica 公司为 ESP32 提供的交叉编译器）工具链、
> 全部 Python 包都已经提交在 `Tools/setup/vendor/` 里。所以整个流程只有**取代码**这一步需要联网，
> 系统软件包走你们自己的 apt 镜像，其余全部从仓库内安装。

---

## 0. 三条命令先看结论

在仓库根目录依次执行下面三组命令，最后一条输出
`Everything needed for an offline build is present.` 就说明环境好了：

```bash
# ① 系统依赖（需要 apt 镜像可达；Gazebo 那组见第 3 节）
sudo apt update
sudo apt install -y $(grep -hv '^#' \
    Tools/setup/apt-general.txt Tools/setup/apt-nuttx.txt Tools/setup/apt-sim.txt | tr -d ' ')

# ② 仓库自带的工具链 + Python 包（零联网）
bash Tools/setup/offline_install.sh --hardware

# ③ 校验（只读，不改任何东西）
bash Tools/setup/offline_install.sh --check
```

校验通过后**重新登录一次**（或至少新开一个终端），让 `PATH` 和 `dialout` 组生效，然后就能编译：

```bash
make px4_fmu-v5_default     # STM32 飞控固件（运行在 Apache NuttX 实时操作系统上）
make px4_sitl_default       # 软件在环仿真（SITL，Software In The Loop）的可执行文件
```

---

## 1. 前提条件

| 项目 | 要求 | 说明 |
| --- | --- | --- |
| 操作系统 | Ubuntu 24.04 LTS（Noble Numbat） | 22.04 同样适用；26.04 暂不支持 |
| 处理器架构 | `x86_64` | 用 `uname -m` 确认；仓库里的 Python wheel 只覆盖 x86_64 |
| Python | 系统自带 3.12（或 3.11） | 离线 wheel 只覆盖 3.11 / 3.12 两个 CPython 版本 |
| 磁盘 | 空闲 ≥ 10 GB | clone（克隆）约 2.4 GB，每个 `build/` 目录再加 1–3 GB |
| 权限 | 能使用 `sudo` | 装系统包、装 Xtensa 到 `/opt`、装 udev（Linux 设备管理守护进程）规则 |
| 网络 | 只有第 2 节 clone 需要 | 之后只有 apt 镜像和（可选的）开源机器人基金会（OSRF，Open Source Robotics Foundation）的 Gazebo 软件源需要可达 |

先确认三件事：

```bash
uname -m                     # 期望输出：x86_64
python3 --version            # 期望输出：Python 3.12.x 或 3.11.x
df -h .                      # 看 Avail 列，建议 ≥ 10G
```

> **用 conda 的同学注意**：如果 shell 里的 `python3` 被 conda 的 base 环境改成了别的版本
> （例如 3.13），第 4 节脚本里的 `pip` 就找不到匹配的 wheel，`--check` 会报
> `no complete wheel set for python 3.x`。先 `conda deactivate`，或者直接用系统解释器
> `/usr/bin/python3` 执行 `offline_install.sh`。

---

## 2. 取代码（唯一需要联网的一步）

```bash
git clone git@github.com:Hamiltonking/px4-dev.git ~/px4-dev
cd ~/px4-dev
du -sh .                     # 期望约 2.4 GB
```

两个「不要」：

- **不要**执行 `git submodule update --init --recursive`：本仓库已经删掉 `.gitmodules`，
  子模块内容（NuttX、mavlink、uavcan、Micro-XRCE-DDS 等）都是普通文件。
- **不要**用「下载 zip 压缩包」的方式取代码：`.git` 目录是编译脚本的一部分，
  `Makefile` 在开头就检查它，缺了会直接报
  `YOU HAVE TO USE GIT TO DOWNLOAD THIS REPOSITORY. ABORTING.`

---

## 3. 安装系统依赖包（走 apt 镜像）

`Tools/setup/apt-*.txt` 是「一行一个包名」的清单（四份主清单，另有一份可选的 `apt-hardware.txt`），
注释和空行会被 `grep` 过滤掉。
先确保 apt 启用了 `universe` 组件（`kconfig-frontends`、`genromfs`、`esptool`、`clang-format`
这些都在 `universe` 里）：

```bash
sudo apt update
```

> 如果后面的 `sudo apt install` 报「无法定位软件包」，说明 apt 没有启用 `universe` 组件，
> 先执行 `sudo add-apt-repository universe && sudo apt update` 再装。

### 3.1 编译必需：`apt-general.txt` + `apt-nuttx.txt`

```bash
sudo apt install -y $(grep -hv '^#' \
    Tools/setup/apt-general.txt Tools/setup/apt-nuttx.txt | tr -d ' ')
```

- `apt-general.txt`：`build-essential`、`cmake`、`ninja-build`、`python3-dev`、`git`、`ccache` 等，
  **任何目标都要装**。
- `apt-nuttx.txt`：`gcc-arm-none-eabi`、`gcc-multilib`、`kconfig-frontends`、`genromfs`、`esptool` 等，
  **只编固件必须装**；只跑 SITL 仿真可以不装。

### 3.2 仿真：`apt-sim.txt`

```bash
sudo apt install -y $(grep -hv '^#' Tools/setup/apt-sim.txt | tr -d ' ')
```

`libeigen3-dev`、`protobuf-compiler`、`libopencv-dev`、gstreamer、`libgeotiff-dev` 等，
纯 SITL（不带 Gazebo 图形界面）也要用。

### 3.3 Gazebo 图形仿真：`apt-gazebo.txt`（可选）

这一组包 **不在 Ubuntu 官方源里**，来自 OSRF 的 Gazebo 软件源，
所以要先加源再加包（下面几行和 `Tools/setup/ubuntu.sh` 里的操作完全一致）：

```bash
sudo wget https://packages.osrfoundation.org/gazebo.gpg \
    -O /usr/share/keyrings/pkgs-osrf-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/pkgs-osrf-archive-keyring.gpg] \
http://packages.osrfoundation.org/gazebo/ubuntu-stable $(lsb_release -cs) main" \
    | sudo tee /etc/apt/sources.list.d/gazebo-stable.list > /dev/null
sudo apt update
sudo apt install -y $(grep -hv '^#' Tools/setup/apt-gazebo.txt | tr -d ' ')
```

如果这台机器只用来编固件、不跑 Gazebo，**整节跳过**：不影响编译；
但 `--check` 会把 `apt-gazebo.txt` 标成 `MISSING`，最后一行也就不会是「一切就绪」，
这是**预期行为**（见第 9 节）。

### 3.4 可选：`apt-hardware.txt`

只有 `dfu-util` 一个包，用于飞控 bootloader（引导程序）损坏后，通过 STM32 DFU
（Device Firmware Update，设备固件更新）模式恢复板子。
不影响编译和正常烧录：`--check` 会把它标成 `optional`，缺了不算失败。

### 3.5 装完的期望版本（Ubuntu 24.04）

```bash
gcc --version | head -1              # gcc (Ubuntu 13.3.0-6ubuntu2~24.04.1) 13.3.0
arm-none-eabi-gcc --version | head -1  # arm-none-eabi-gcc (15:13.2.rel1-2) 13.2.1 20231009
cmake --version | head -1            # cmake version 3.28.3
ninja --version                      # 1.11.1
```

`arm-none-eabi-gcc` 必须是 13.2.1（Ubuntu 24.04 官方包），这是 PX4 持续集成（CI）使用的版本；
更老或更新的交叉编译器可能因为固件接近 Flash 容量上限而链接失败。

---

## 4. 安装仓库自带的工具链和 Python 包（零联网）

```bash
bash Tools/setup/offline_install.sh --hardware
```

脚本做三件事：

| 步骤 | 具体动作 | 是否需要 sudo |
| --- | --- | --- |
| 1 | 把 `vendor/toolchains/` 里 Xtensa 工具链的两个分卷拼成一个 `tar.xz`，校验 SHA-256，解压到 `/opt/xtensa-esp-elf`，并把 `PATH` 追加进 `~/.bashrc` | 是 |
| 2 | 用 `pip install --no-index --find-links Tools/setup/vendor/wheels` 安装 `requirements.txt` 与 `optional-requirements.txt` 里的全部 Python 包（不访问 Python 包索引（PyPI，Python Package Index）） | 否（装到当前用户/系统站点目录） |
| 3 | `--hardware`：把 `Tools/setup/99-px4.rules` 装成 `/etc/udev/rules.d/99-px4-dev.rules`，并把当前用户加入 `dialout` 组，之后不用 `sudo` 也能访问飞控串口 | 是 |

常用参数（`bash Tools/setup/offline_install.sh --help` 可看全）：

| 参数 | 作用 |
| --- | --- |
| `--check` | 只报告，不改任何东西 |
| `--hardware` | 额外安装 udev 规则 + 加入 `dialout` 组 |
| `--no-toolchain` | 跳过 Xtensa（不编 ESP32 时可以用） |
| `--no-python` | 跳过 Python 包 |
| `--prefix DIR` | 把 Xtensa 装到别的目录（默认 `/opt`） |
| `--apt-debs` | 装 `vendor/apt-debs/` 里预先准备好的 `.deb`（全离线机器用） |

> Ubuntu 24.04 的 Python 受「Python 增强提案（PEP，Python Enhancement Proposal）第 668 号」约束，
> 默认禁止 `pip` 写入系统目录；脚本会自己判断并加上 `--break-system-packages`，
> **不要**手动执行 `pip install -r Tools/setup/requirements.txt`，那样会去访问 PyPI 并被拒绝。

---

## 5. 校验

```bash
bash Tools/setup/offline_install.sh --check
```

这条命令是**只读**的。全部就绪时输出形如：

```
Host: Linux x86_64, Ubuntu 24.04.4 LTS
Python: Python 3.12.3

Vendored assets (/home/<你>/px4-dev/Tools/setup/vendor):
  ok       Xtensa toolchain (2 parts)
  ok       Python wheels (69 files, 140M)
  ok       python 3.12 packages resolve from the vendored wheels

Toolchain on PATH:
  ok       /opt/xtensa-esp-elf/bin/xtensa-esp-elf-gcc

Flight-controller USB access:
  ok       /etc/udev/rules.d/99-px4-dev.rules
  ok       <你> is in the dialout group

Distribution packages (Tools/setup/apt-*.txt):
  ok       apt-general.txt
  ok       apt-nuttx.txt
  ok       apt-sim.txt
  ok       apt-gazebo.txt
  optional dfu-util (only for board recovery / extras)

Everything needed for an offline build is present.
```

> 上面这段是本文写作时在 Ubuntu 24.04.4 LTS + Python 3.12.3 上实际执行 `--check` 的输出，
> `<你>` 的位置会显示你的用户名。

怎么读这段输出：

- 出现 `warn` 的只有「udev 规则」和「`dialout` 组」两项，**只影响非 root 烧录**，不影响编译；
  要消掉它就重跑一次 `bash Tools/setup/offline_install.sh --hardware`。
- `optional dfu-util` 不是错误。
- `MISSING apt-*.txt: ...` 会把缺的包名列出来，直接
  `sudo apt install -y <列出的包>` 即可。
- 最后一行不是 `Everything needed for an offline build is present.` 就说明还差东西，
  先按上面几条逐项补齐，再往下走。

---

## 6. 让环境生效

```bash
# 新开一个终端，或者在当前终端执行：
source ~/.bashrc
```

- `PATH`：`xtensa-esp-elf-gcc` 需要能在新终端里找到，验证 `command -v xtensa-esp-elf-gcc`。
- `dialout` 组：**必须重新登录（或重启）才生效**，验证 `id -nG | tr ' ' '\n' | grep dialout`。

---

## 7. 编译验证

```bash
cd ~/px4-dev

make px4_fmu-v5_default      # NuttX / STM32 飞控固件
make px4_sitl_default        # SITL 可执行文件
make px4_sitl gz_x500        # Gazebo Harmonic 图形仿真
HEADLESS=1 make px4_sitl gz_x500   # 无图形界面（服务器 / SSH）
make px4_sitl none           # 纯 SITL，不启动 Gazebo
```

| 目标 | 产物 |
| --- | --- |
| `px4_fmu-v5_default` | `build/px4_fmu-v5_default/px4_fmu-v5_default.px4`（同目录还有 `.elf`、`.bin`） |
| `px4_sitl_default` | `build/px4_sitl_default/bin/px4` |

几点经验：

- 首次编译约 20–30 分钟，之后有 `ccache` 会快很多；可以在命令行加并发数，例如
  `make -j$(nproc) px4_fmu-v5_default`。
- 不同目标各自一个 `build/<目标名>` 目录，**切换目标不需要 `make clean`**。
- 查自己板子的目标名：`make list_config_targets | grep -i fmu`
  （输出里的 `px4_fmu-v5[_default]` 表示 `_default` 后缀可写可不写）。
- 改过 `default.px4board` 或 Kconfig 选项、或换了交叉编译器之后，先删掉该目标的 build 目录再编：
  `rm -rf build/<目标名>`，否则会链接到新旧混杂的目标文件。
- 编译成功时结尾会打印 `FLASH` 与 `RAM` 占用。

---

## 8. 一键等价命令

不想手动分步，可以用环境脚本一次做完第 3 节和第 4 节：

```bash
# 完整环境：系统包（含 Gazebo 源）+ 工具链 + Python 包
bash Tools/setup/ubuntu.sh --offline --apt

# 只编固件，不装仿真相关
bash Tools/setup/ubuntu.sh --offline --apt --no-sim-tools

# 只跑仿真，不装 NuttX 交叉编译器
bash Tools/setup/ubuntu.sh --offline --apt --no-nuttx
```

`--offline` 表示「不下载工具链和 Python 包，只用 `vendor/` 里的」；
`--apt` 表示「系统包仍然走 apt」。两个都不加，就是老的联网路径，**会去 GitHub / PyPI 下载**。

注意：不加 `--no-sim-tools` 时，脚本会为 Gazebo 自动添加 OSRF 软件源（需要 `wget` 取一次密钥），
所以那一步仍然需要能访问 `packages.osrfoundation.org`。

---

## 9. 按用途裁剪：最小安装组合

| 用途 | 需要的 apt 清单 | 需要的第 4 节步骤 |
| --- | --- | --- |
| 只编飞控固件（`make px4_fmu-*`） | `apt-general` + `apt-nuttx` | 全套 |
| 只跑纯 SITL（`make px4_sitl none`） | `apt-general` + `apt-sim` | 全套（Xtensa 可 `--no-toolchain`） |
| SITL + Gazebo 图形仿真 | 上面两组 + `apt-gazebo`（含 OSRF 源） | 全套 |
| 还要编 ESP32 板子 | 同「只编固件」 | 全套（Xtensa 必须装） |
| 还要烧实体飞控 | 同「只编固件」 | 全套 + `--hardware` |

> **裁剪安装后 `--check` 会「报缺」**：它按四份清单**全量**核对，所以只装了「固件 + 编译」这套的机器，
> 会把 `apt-sim.txt` / `apt-gazebo.txt` 标成 `MISSING`，最后一行也不是「一切就绪」。
> 这不影响编译——只要你要用的目标对应的那一行是 `ok` 就够了。想看到全绿，就把四份清单都装上。

---

## 10. 常见问题

| 现象 | 原因 / 处理 |
| --- | --- |
| `--check` 报 `no complete wheel set for python 3.x` | 当前 `python3` 不是 3.11 / 3.12（多半是 conda 环境）：`conda deactivate` 后用 `/usr/bin/python3` |
| `xtensa-esp-elf-gcc: command not found` | 工具链装了但 `PATH` 没刷新：新开终端，或 `export PATH=$PATH:/opt/xtensa-esp-elf/bin` |
| `pip` 提示要联网 | 不要手动 `pip install -r`，用 `bash Tools/setup/offline_install.sh`（自带 `--no-index --find-links`） |
| `checksum mismatch` 或 `vendored files do not match MANIFEST.sha256` | clone 不完整（传输被截断）：重新 clone，或 `bash Tools/setup/fetch_vendor.sh --check` 看具体是哪个文件 |
| `gz: command not found` | 没装 `apt-gazebo.txt`：纯 SITL 用 `make px4_sitl none`，要图形界面就按 3.3 节装 |
| Gazebo 启动黑屏 / 崩溃 | 虚拟机或无独立显卡：用 `HEADLESS=1`；Gazebo 图形界面需要可用的 OpenGL 驱动 |
| `Permission denied: /dev/ttyACM0` | 没做 `--hardware` 或没重新登录；临时可以用 `sudo make ... upload` |
| 编译报某个 Python 模块缺失 | 重跑 `bash Tools/setup/offline_install.sh`；`--check` 会告诉你 wheel 是否匹配 |
| 编译报奇怪的链接/头文件错误 | 先 `rm -rf build/<目标名>` 重新配置，再重编 |
| `make tests` 想联网 | 单元测试的 fuzztest 会在配置阶段拉 abseil / re2 / googletest / protobuf，离线环境不做单元测试 |
| `espressif_esp32_default` 配置失败，报 `Cannot specify link libraries for target "nuttx_net"` | 上游板级 `default.px4board` 的 bug，与离线环境无关；工具链本身可用 |

---

## 11. 相关文档

| 文档 | 内容 |
| --- | --- |
| [`QUICKSTART.zh.md`](QUICKSTART.zh.md) | 中文全流程：环境 → 编译 → 仿真 → 实机烧录 |
| [`OFFLINE.md`](OFFLINE.md) | 英文参考：仓库里打包了什么、每台机器还需要什么、如何刷新离线包 |
| [`docs/en/dev_setup/dev_env_linux_ubuntu.md`](../../docs/en/dev_setup/dev_env_linux_ubuntu.md) | PX4 上游的 Ubuntu 开发环境说明（联网路径） |
| [`docs/en/dev_setup/building_px4.md`](../../docs/en/dev_setup/building_px4.md) | PX4 上游的编译说明（目标名、产物、子模块行为） |
