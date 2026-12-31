# Herdr Desktop 离线安装包使用指南（{{PLATFORM}}）

本离线包由 `offline-devkit` 的 **Build Herdr Offline Installer** 工作流自动生成，供**无法访问外网的内网 PC**安装与升级 Herdr 桌面版使用。

- **Herdr App 版本**：`{{APP_VERSION}}`
- **herdr-core 版本**：`{{CORE_VERSION}}`（协议代次 `generation = {{CORE_GENERATION}}`）
- **目标平台**：`{{PLATFORM}}`（上游构建目标 `{{VENDOR_TARGET}}`）
- **打包时间（UTC）**：`{{BUILT_AT}}`
- **Artifact 名称**：`{{ARTIFACT_NAME}}`

> **关于“App 是否自带 herdr-core”的说明**
> 上游 Herdr App 官方压缩包**本身不包含 `herdr-core`**（官方构建流水线注释明确写明 `no core inside`，其官方在线安装器会在安装时额外下载 `herdr-core`）。如果内网机器只装 App，启动后会找不到核心而尝试联网下载并失败。
> 因此本离线包在保留官方原版 App 压缩包的同时，额外捆绑了与 App 协议代次匹配的官方 `herdr-core` 压缩包，确保**全新内网机器离线首次安装即可开箱使用**。

---

## 1. 压缩包内包含什么

解压后目录结构如下（所有安装资源均已随包提供，安装过程**不会访问网络**）：

| 文件 / 目录 | 作用 |
| --- | --- |
| `{{APP_ARCHIVE}}` | **离线安装资源包（App）**：上游官方原版 Herdr App 压缩包，未做二次修改 |
| `{{CORE_ARCHIVE}}` | **离线安装资源包（Core）**：上游官方原版 herdr-core 压缩包，与 App 协议兼容 |
| `install.sh` | Linux 安装 / 自动升级脚本（需 `bash` 运行） |
| `install.ps1` | Windows 安装 / 自动升级脚本（Windows PowerShell 5.1 及 PowerShell 7 均可） |
| `install.cmd` | Windows 双击友好的启动器（自动设置 `ExecutionPolicy Bypass` 调用 `install.ps1`） |
| `uninstall.sh` | Linux 卸载脚本（默认保留个人配置、herdr-core 与运行中的终端） |
| `uninstall.ps1`（位于 `packages/` 或安装目录） | Windows 卸载器；安装时会自动注册到“设置 → 应用 → 安装的应用” |
| `README.md` | 本说明文档 |
| `manifest.json` | 完整构建元数据：App/Core 版本、SHA-256、来源 URL、协议代次、App 所需 RPC 方法列表、glibc 最低要求 |
| `workflow-params.json` | 工作流触发参数与构建溯源信息（分支、commit、run ID 等） |
| `SHA256SUMS` | 包内所有文件的 SHA-256 校验清单 |

> **重要**：请先把下载到的 artifact `.zip` **完整解压到一个文件夹**，再运行里面的安装脚本。不要只在压缩软件预览窗口里单独双击 `install.sh` / `install.ps1`（那样脚本旁边没有 `packages/` 离线资源包）。

---

## 2. 目标 PC 环境要求

### 2.1 Linux（`linux-amd64` / `linux-arm64`）

| 项目 | 要求 |
| --- | --- |
| 系统类型 | 原生 Linux 桌面系统（如 Ubuntu 22.04+/24.04、Debian 12+、银河麒麟 / 统信 UOS 满足 glibc 要求的桌面版本等） |
| CPU 架构 | `linux-amd64` 包仅适用于 `x86_64`；`linux-arm64` 包仅适用于 `aarch64`（安装脚本会自动检查，不符会直接拒绝） |
| glibc 最低版本 | **`{{GLIBC_MIN}}`**（上游 Herdr App 基于 Ubuntu 22.04 构建；脚本安装前会自动预检） |
| 运行库 | `libxcb`、`libxkbcommon`、`libstdc++`、`libgcc`（桌面 Linux 通常已预装；安装时若检测到缺失会在结果末尾列出精确库名） |
| 图形与 Vulkan | 运行 Herdr 图形界面需要桌面会话和 Vulkan 支持（`libvulkan1` 与显卡驱动 ICD，如 Mesa `mesa-vulkan-drivers` 或显卡厂商驱动）。无头服务器可仅使用 `herdr-core` / `hc` 命令行 |
| 基础工具 | `bash`、`tar`、`awk`、`sed`、`grep`、`sha256sum`（coreutils 默认自带） |

**特别注意**：
- **musl libc 发行版**（如 Alpine Linux）默认不受官方 glibc 二进制支持，预检会拦截并提示。
- **RHEL / CentOS / Rocky / Alma 9 默认 glibc 为 `2.34`**，低于本包要求（当前 `2.35`），预检会给出明确提示并拒绝安装（避免装完无法启动）。
- 为什么不把系统级 `.deb` / `.rpm` 库文件硬塞进包里？因为系统动态库和 Vulkan 驱动必须与目标 PC 的**具体发行版版本、内核和显卡型号严格匹配**，跨系统捆绑库文件容易导致进程无法启动甚至污染系统库。脚本改用“精确预检 + 明确告知缺哪个包”，您可在内网用对应系统的离线软件源补齐。

### 2.2 Windows（`windows-amd64`）

| 项目 | 要求 |
| --- | --- |
| 系统版本 | Windows 10 1803+ 或 Windows 11（x64），自带 `System32\tar.exe` 与 Windows PowerShell 5.1 |
| 权限要求 | **不需要管理员权限**。全部安装到当前用户目录（`%LOCALAPPDATA%`），PATH 和卸载注册表项均写入 `HKCU`（当前用户） |
| 解压工具 | 必须使用 Windows 自带 `C:\Windows\System32\tar.exe` 解压，脚本内部已强制指定该绝对路径，不受 Git Bash `tar` 干扰 |

---

## 3. 安装步骤（全新离线 PC）

### 3.1 Linux

打开终端，进入解压后的目录：

```bash
cd /路径/到/解压后的目录

# 推荐方式（不依赖文件可执行权限位，从 GitHub 网页下载 zip 解压后也适用）
bash ./install.sh
```

如果希望以 `./install.sh` 直接运行（部分解压工具会保留可执行权限位）：

```bash
chmod +x ./install.sh
./install.sh
```

安装完成后：
- 在桌面系统的应用菜单中找到 **Herdr** 点击启动；或
- 在终端运行 `~/.local/bin/herdr-app`。
- 如果脚本提示 `~/.local/bin` 不在 `PATH` 中，可执行：
  ```bash
  export PATH="$HOME/.local/bin:$PATH"
  ```
  需要长期生效可把该行加入 `~/.profile` 或 `~/.bashrc`（修改后重新登录桌面会话或重开终端）。

默认安装位置（与官方安装器一致）：
- App 目录：`~/.local/share/herdr-app`（受 `XDG_DATA_HOME` 影响）
- App 启动软链接：`~/.local/bin/herdr-app`
- herdr-core：`~/.local/bin/herdr-core`（若系统没有其他 `hc` 同名命令，还会创建 `~/.local/bin/hc` 软链接）
- 桌面启动项：`~/.local/share/applications/herdr-app.desktop`；图标安装到 hicolor 图标目录
- 个人配置目录：`~/.config/herdr-app`（或 `$HERDR_APP_HOME` / `$XDG_CONFIG_HOME/herdr-app`）

### 3.2 Windows

任选一种方式（均无需管理员权限）：

1. **双击运行（最简单）**：在资源管理器中进入解压目录，双击 `install.cmd`。脚本结束时会停留显示结果，按任意键关闭窗口；脚本执行失败时也会自动暂停以便查看错误原因。
2. **PowerShell 运行**：

   ```powershell
   cd C:\路径\到\解压后的目录
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   ```

安装完成后：
- 从开始菜单点击 **Herdr** 启动；
- 或在**新打开的**终端（PowerShell / CMD）中运行 `herdr-app`、`herdr-core` / `hc`（修改了用户 PATH，已打开的终端需要重开才能读到新 PATH）。

默认安装位置（与官方安装器一致）：
- App：`%LOCALAPPDATA%\Programs\herdr-app`（含 `herdr-app.exe`、`herdr-app.svg`、`LICENSE`、`THIRD-PARTY-NOTICES`、`uninstall.ps1`）
- herdr-core：`%LOCALAPPDATA%\Programs\herdr-core`（含 `herdr-core.exe`、`conpty\conpty.dll`、`conpty\x64\OpenConsole.exe`、`THIRD-PARTY-NOTICES`；若系统没有其他 `hc` 命令则创建硬链接 `hc.exe`）
- 开始菜单快捷方式：`开始菜单\Programs\Herdr.lnk`
- “设置 → 应用 → 安装的应用”卸载条目：`Herdr`，版本号为 `{{APP_VERSION}}`
- 用户 PATH：同时追加 `%LOCALAPPDATA%\Programs\herdr-app` 与 `%LOCALAPPDATA%\Programs\herdr-core`（保留原 `REG_EXPAND_SZ` 类型与环境变量写法，并广播环境变更通知）
- 个人配置：`%USERPROFILE%\.config\herdr-app\settings.json`（受 `HERDR_APP_HOME` / `XDG_CONFIG_HOME` 影响）

---

## 4. 后续升级：以前装过旧版本怎么办？

**核心结论：直接下载新版离线包、解压、再次运行同一个安装命令即可自动升级。不需要先卸载旧版。**

### 4.1 升级实战步骤

1. 在内网 PC 上解压新下载的离线包（可解压到一个新目录，不必覆盖旧解压目录）。
2. 运行新目录里的 `install.sh`（Linux）或 `install.cmd` / `install.ps1`（Windows）。
3. 脚本会自动识别本机已安装版本并执行升级：
   - 保留 `settings.json`、自定义 mods、窗口布局等个人数据；
   - 正在运行的 Herdr 终端和 coding agent 由 `herdr-core` 的 holder 进程托管，**升级过程终端不会中断**。
4. **升级完成后，如果 Herdr 窗口当前处于打开状态，请手动关闭并重新打开 Herdr 窗口**以运行新版界面：
   - Linux 直接替换目录后，旧窗口仍运行内存中的旧版程序映像；重开窗口即运行新版。
   - Windows 上正在运行的 exe 会锁定其所在文件夹，脚本按官方方式通过重命名目录（`.old`）安全放入新版本，旧窗口继续运行到关闭为止；残留的 `.old` 目录脚本会在后续安装/卸载时自动尽力清理。
5. 升级日志末尾会打印升级前后的 App 与 herdr-core 版本号，也可自行验证：
   - Linux：
     ```bash
     ~/.local/bin/herdr-app --version
     ~/.local/bin/herdr-core --version
     ```
   - Windows（PowerShell）：
     ```powershell
     herdr-app --version
     herdr-core --version
     ```

### 4.2 详细的版本决策与兼容保护规则

| 场景 | 默认处理行为 |
| --- | --- |
| 本机未安装 Herdr | 全新安装 App 和匹配版本的 herdr-core |
| 本机 App / herdr-core **低于**离线包版本 | **自动升级** App；herdr-core 调用官方 `herdr-core update --from <新二进制>` 无损切换 |
| 本机版本与离线包版本**相同** | **跳过二进制替换**（幂等）：不重启 herdr-core 后台服务、不覆盖运行中的 App 目录，但会检查并补齐软链接/桌面项/图标/开始菜单/PATH/卸载注册 |
| 本机版本**高于**离线包版本（例如误拿了旧离线包重复安装） | **默认不降级**，打印警告并保留较新版本，退出码为 `0`；只有显式加 `--force` / `-Force` 才会强制用包内版本覆盖 |
| 机器上有其他位置的 `herdr-core`（如 `/usr/local/bin`、Homebrew/Nix/mise/cargo、WinGet 等） | 若外部已有版本满足 App 要求（版本 `>= core_min` 且不低于离线包版本），保留使用不重复安装；若外部版本过旧，优先尝试对非包管理器且可写的外部二进制原地 `update --from`，失败则装到本包默认目录并在 `settings.json` 中设置 `"core"` 指向以确保 App 找到正确核心 |
| 系统已存在名为 `hc` 的命令（例如窗口管理器 herbstclient 的 `hc`） | **绝不覆盖同名 `hc`**：Linux 不建 `hc` 软链接，Windows 不建 `hc.exe` 硬链接；Herdr App 会优先按文件名 `herdr-core` 找到核心 |

### 4.3 本离线包内置的 herdr-core 是如何保证与 App 兼容的？

1. App 压缩包不含 core，本工作流从官方 `app/latest.json` 读取最新 App 版本与 `core_min`（`{{CORE_MIN}}`）。
2. 从上游对应 tag `{{APP_VERSION}}` 的源码 `src/hc.rs` 解析出 App 强制要求的协议代次 `GENERATION`（本包为 `{{APP_GENERATION}}`）和 App 必需调用的 RPC 方法列表（`USES`）。
3. 优先从官方 `core/latest.json` 选择 herdr-core，但要求同时满足：
   - herdr-core 的 `generation` 与 App 的 `generation` **完全相等**（Herdr 源码对跨 generation 的 core 会直接拒绝连接）；
   - herdr-core 版本 **>= `core_min`**（本包为 `{{CORE_MIN}}`）；
   - 官方发布了当前目标平台的压缩包及 SHA-256。
4. 如果未来上游发布了新一代协议（如 generation 2）的 `herdr-core`，而最新 App 仍停留在旧代次，本工作流**不会**误装不兼容的最新 core，而会**自动回退到与该 App 匹配的 `core_min` 版本**（manifest 内的版本化元数据仍保留发布时哈希）。
5. 构建阶段（Linux amd64 构建机上直接运行二进制）以及各目标平台的原生 E2E 测试机上，都会实际运行 `herdr-core schema` 并校验 App 的全部必需 RPC 方法均存在。

本包 core 实际选取记录：{{CORE_SELECTION_REASON}}

### 4.4 内网环境下关闭联网自动更新（默认开启保护）

Herdr App 默认每小时会检查官方更新服务器。离线内网中这没有意义且会反复产生失败重试。本包安装脚本默认：

- 在 `settings.json` 中把 `"updates"` 合并写入 `"off"`（只精确替换该字段字符串，不重新序列化文件，保留您所有其他设置；首次修改前会把原文件备份为 `settings.json.offline-bak`；若文件不是合法 JSON 对象则拒绝修改并给出提示）；
- Linux 的桌面启动项同时使用 `HERDR_APP_NO_UPDATE=1` 前缀启动，双重确保 GUI 启动也不会联网更新；
- 安装时 herdr-core 的升级走的是本地 `update --from <离线包内二进制>`，不会下载任何远程 core。

如果您在内网环境以外的机器上运行本包并希望保留 App 原来的自动更新策略，加参数 `--keep-updates`（Linux）或 `-KeepUpdates`（Windows）即可。

---

## 5. 安装脚本参数速查

### Linux `install.sh`（用 `bash ./install.sh ...` 运行）

| 参数 | 说明 |
| --- | --- |
| `--force` | 强制用本包版本覆盖：允许降级与同版本重装（core 走 `update --from ... --force`） |
| `--keep-updates` | 不修改 `settings.json` 的 `updates` 设置（`core` 防遮蔽固定仍按需生效） |
| `--no-core` | 只安装/升级 Herdr App，不安装或升级 herdr-core（适合单独用包管理器维护 core 的用户） |
| `--skip-preflight` | 跳过 glibc / musl 预检（仅在您明确知道自己在做什么时使用） |
| `--app-dir DIR` | 自定义 App 安装目录（绝对路径；默认 `~/.local/share/herdr-app`） |
| `--core-dir DIR` | 自定义 herdr-core 所在目录（默认 `$HC_INSTALL_DIR` 或 `~/.local/bin`；自定义非默认目录时自动在 `settings.json` 写入 `"core"` 路径让 App 找到它） |
| `-h`, `--help` | 查看帮助 |

### Windows `install.ps1` / `install.cmd`

- 运行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 <参数>` 可传以下参数：
  - `-Force`：强制覆盖（含降级与同版本重装）
  - `-KeepUpdates`：不修改 `settings.json` 的 `updates` 设置
  - `-NoCore`：跳过 herdr-core
  - `-SkipPreflight`：跳过预检
  - `-AppDir <路径>` / `-CoreDir <路径>`：自定义安装目录
- 使用 `install.cmd` 时参数会原样透传给 `install.ps1`；若第一个参数为 `-NoPause`，结束后不暂停等待按键（适合批处理或远程脚本调用），例如 `install.cmd -NoPause -Force`。

---

## 6. 安装前后的完整性自检（推荐）

安装脚本在动手修改任何文件之前，都会先校验 App 与 herdr-core 压缩包的 SHA-256 是否与构建时记录的值一致，并试跑包内的 `herdr-core --version` 确认二进制能在本机执行；任一校验失败都会**直接中止，不破坏现有安装**。

您也可以手动校验整个离线包所有文件的完整性：

- Linux：
  ```bash
  cd /路径/到/解压目录
  sha256sum -c SHA256SUMS
  ```
- Windows PowerShell（对 App 和 Core 资源包校验，哈希值见 `manifest.json`）：
  ```powershell
  Get-FileHash .\packages\*.tar.gz, .\packages\*.zip -Algorithm SHA256
  ```
  将输出的 `Hash` 与 `manifest.json` 中 `app.sha256`、`core.sha256` 对照即可。

---

## 7. 卸载与回滚

### 7.1 卸载 Herdr App

- **Linux**：
  ```bash
  bash ./uninstall.sh
  ```
  默认只移除 App 目录、`~/.local/bin/herdr-app` 软链接、桌面 `.desktop` 启动项与图标，**保留** `settings.json`/mods 个人配置、herdr-core 以及正在运行的终端进程。
  - 同时删除默认位置的 herdr-core：加 `--remove-core`（不会强杀已在内存运行的核心进程）。
  - 同时删除 `settings.json` 及离线备份：加 `--purge-settings`。
- **Windows**（任选其一）：
  - 图形界面：**设置 → 应用 → 安装的应用 → Herdr → 卸载**。
  - 命令行（PowerShell）：
    ```powershell
    powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\herdr-app\uninstall.ps1"
    ```
    卸载器同样默认保留 `herdr-core`、个人配置以及正在运行的终端（若卸载的是自定义 `-AppDir` 目录，卸载脚本会从注册表 `InstallLocation` 或脚本自身位置自动定位正确目录）。

### 7.2 回滚到上一个可用版本

建议内网管理员保留最近 **1–2 个可用版本的离线包 `.zip`**。

- **回滚 App + Core 组合**：用旧版本离线包重新运行安装脚本并显式加 `--force` / `-Force`（因为旧包版本低于当前已装版本，默认防降级机制会拦截）。
- **注意核心状态文件**：上游 `herdr-core update` 官方提示 *saved state only moves forward*（部分会话持久化状态格式可能只向前兼容）。跨多个版本强制回滚 herdr-core 后，个别旧会话的恢复信息可能不适用于旧版核心，但正在运行的终端进程和配置不会被删除。若只需回滚界面不动核心，可在回滚安装时同时加 `--no-core` / `-NoCore`。

---

## 8. 常见问题排查（FAQ）

1. **启动时报 `error while loading shared libraries: libxxx.so...`**
   - 安装末尾若已列出缺失库，请对照注释中的发行版包名补齐。内网无在线 apt/dnf 源时，可在与内网 PC **完全相同系统版本**的联网机器上下载 `.deb`（`apt download libxcb1 libxkbcommon0 libstdc++6 libvulkan1 ...`）或 `.rpm` 后拷入内网安装。

2. **启动后提示 Vulkan / GPU 初始化失败（或无画面）**
   - Herdr 桌面端使用 GPU 渲染，需要可用的 Vulkan 驱动。确认已安装 `libvulkan1` 和显卡驱动（Intel/AMD 开源驱动通常装 `mesa-vulkan-drivers`，NVIDIA 安装官方驱动附带的 Vulkan ICD，或确认 `vulkaninfo --summary` 有可用设备）。
   - 若在无显示器/纯命令行服务器上使用，不需要桌面 App，直接用 `herdr-core`（命令 `hc`）即可：`herdr-core run ...` 或查看 `herdr-core --skill`。

3. **终端输入 `herdr-app` 提示 `command not found`，但桌面菜单能打开**
   - 原因：`~/.local/bin` 不在当前 shell 的 `PATH`。按第 3.1 节执行 `export PATH="$HOME/.local/bin:$PATH"` 或加入 shell 配置文件后重开终端。GUI 桌面菜单不受影响。

4. **Windows 双击 `.ps1` 没反应或提示“禁止运行脚本 / execution policy”**
   - 请不要直接双击 `install.ps1`，改用双击 **`install.cmd`**，或在 PowerShell 中执行第 3.2 节带 `-ExecutionPolicy Bypass` 的命令。该参数只对本次进程生效，不会修改系统全局执行策略。

5. **Windows 升级后打开 Herdr 看到的还是旧界面**
   - 说明升级时有旧 Herdr 窗口仍在运行（Windows 不允许覆盖正在运行的 exe，脚本通过重命名 `.old` 放入新版）。请彻底关闭所有 Herdr 窗口后，再从开始菜单重新打开 Herdr。正在运行的终端不会丢失。

6. **在 WSL（Windows 子系统 Linux）里运行**
   - 本包的 `linux-*` 离线包面向**原生 Linux 桌面 PC**安装。若目标环境是 WSL 图形/互操作场景，上游要求设置 `HERDR_WSL=1` 且 Windows 侧已安装 `herdr-core`；请优先按上游官方 WSL 说明配置，本脚本检测到非 Linux 内核会直接拒绝执行。

7. **如何确认当前运行的是哪个 core、终端是否由后台保持**
   - 使用本包安装后确认过的核心路径执行（Linux 示例）：
     ```bash
     ~/.local/bin/herdr-core server status
     ~/.local/bin/herdr-core ls
     ```
   - 想在内网机器上让 herdr-core 长期驻留不随用户退出注销，可参考官方 systemd user service / linger 方案（本脚本默认不擅自修改系统 systemd 配置）。
