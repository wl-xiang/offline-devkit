# Build Herdr Offline Installer：Herdr 桌面端离线安装包

通过 GitHub Actions 在外网自动拉取 **最新 Herdr App 桌面端**（`herdrdev/herdr-app`）及与其协议兼容的 **herdr-core**（`herdr-core` / `hc`），打成面向离线/内网 PC 的免编译安装包。Artifact 内含离线资源包、安装/卸载脚本、中文安装说明和校验清单。

实现代码集中在 `scripts/herdr-offline-builder/`，工作流文件 `.github/workflows/build-herdr-offline.yml` 只做薄调用；内部原理与本地开发说明见 [scripts/herdr-offline-builder/README.md](../scripts/herdr-offline-builder/README.md)。

## 1. 触发方式与参数

在 GitHub 页面进入 **Actions → Build Herdr Offline Installer → Run workflow**，或使用 `gh` CLI：

```bash
# 默认 linux-amd64（省略 -f 参数即使用默认值 linux-amd64）
gh workflow run build-herdr-offline.yml --ref master

# 显式指定目标平台：linux-amd64 | linux-arm64 | windows-amd64
gh workflow run build-herdr-offline.yml --ref master -f platform=linux-amd64
gh workflow run build-herdr-offline.yml --ref master -f platform=linux-arm64
gh workflow run build-herdr-offline.yml --ref master -f platform=windows-amd64
```

本工作流**只有 1 个输入参数**：

| 参数 | 可选值 | 默认值 | 说明 |
|---|---|---|---|
| `platform` | `linux-amd64`、`linux-arm64`、`windows-amd64` | `linux-amd64` | 目标离线 PC 的 CPU 架构与操作系统。一次构建打一个平台，需要多个平台分别运行即可（互不取消） |

> 每次构建只打一个平台、不打包多平台合一的胖包，避免内网用户下载无关架构的二进制，并让每个包都能在对应原生 CPU Runner 上做真实安装测试。

## 2. 产物名称与内容

每次运行会在**对应平台原生 Runner 端到端测试通过后**才上传正式 Artifact：

- 命名格式：`herdr-offline-<platform>-<app_version>`，例如 `herdr-offline-linux-amd64-0.1.21`。
- 保留天数：14 天。
- Artifact 下载解压后，**根目录直接就是安装入口**（外层不再多套同名子目录）：

| 文件 / 目录 | 平台 | 作用 |
|---|---|---|
| `install.sh` | Linux | 安装与自动升级脚本（bash） |
| `uninstall.sh` | Linux | 卸载脚本（默认只卸载 App，保留核心、配置与运行终端） |
| `install.cmd` | Windows | 双击友好的安装入口（自动调用 PowerShell 执行策略绕过，结束时暂停方便看结果） |
| `install.ps1` | Windows | PowerShell 5.1 安装与自动升级脚本 |
| `packages/uninstall.ps1` | Windows | 卸载脚本（安装时若官方包未带卸载器会自动放入安装目录，用于“设置 → 应用”卸载） |
| `packages/herdr-app-<ver>-<target>.tar.gz` | 全部 | **官方原版 Herdr App 压缩包**（字节与官方一致，SHA-256 已核对） |
| `packages/herdr-core-<ver>-<target>.<tar.gz\|zip>` | 全部 | **官方原版 herdr-core 压缩包**（Windows zip 含运行必需的 `conpty` 文件） |
| `README.md` | 全部 | 中文安装/升级/卸载/排障指南（已填入本次打包的具体版本与路径） |
| `SHA256SUMS` | 全部 | 全包逐文件 SHA-256 校验清单（Linux 可直接 `sha256sum -c SHA256SUMS`） |
| `manifest.json`、`workflow-params.json` | 全部 | 版本、SHA-256、协议代次、Core 选取原因及构建参数溯源（`workflow-params.json` 记录本次所有触发输入与解析结果） |

### 为什么包里同时有 App 和 herdr-core？

Herdr 官方 App 压缩包**本身不包含 `herdr-core`**（上游发布配置明确写 `no core inside`），官方联网安装时会另外下载 core。内网机器不能联网，只拷 App 包装完会因为找不到核心而跑不起来。

本工作流自动从对应版本 App 源码 `src/hc.rs` 读取协议代次 `GENERATION` 和必需 RPC 方法列表 `USES`，同时参考 `core_min` 选择代次完全相等、版本不低于 `core_min` 的最新兼容 herdr-core（若未来 Core 代次超过 App，自动回退到 `core_min` 对应的安全版本），并实跑 `herdr-core --version` 和 `herdr-core schema` 校验 RPC 方法齐全。

## 3. 内网 PC 环境要求

- **Linux `linux-amd64` / `linux-arm64`**：
  - 64 位 x86_64 或 ARM64 CPU，发行版 **glibc ≥ 2.35**（如 Ubuntu 22.04+/24.04、Debian 12+；以 `ldd --version` 第一行和包内 `README.md` 标注为准。RHEL/CentOS 9 默认 glibc 2.34 不满足官方 App 二进制要求；musl 发行版如 Alpine 不适用）。
  - 常用解压工具 `tar`、`bash`（标准 Linux 自带）。
  - GUI 窗口运行需要正常桌面会话（Wayland/X11、Vulkan 图形栈）；`ldd` 需能找到 `libxcb.so.1`、`libxkbcommon.so.0` 等基础动态库（Ubuntu/Debian 桌面版自带；若缺失安装器会列出对应 apt/dnf 包名）。安装本身不需要联网装依赖，如需补图形库请用内网 apt/yum 源。
- **Windows `windows-amd64`**：
  - 64 位 Windows 10 / 11（或 Windows Server 2016+ 带桌面体验）。
  - 系统自带 Windows PowerShell 5.1（无需安装 PowerShell 7，脚本按 PS 5.1 兼容编写）。
  - 默认按**当前用户**安装（不需要管理员权限，不碰 `C:\Program Files`）。

## 4. 在内网安装

把下载的 Artifact zip 拷入内网机器，**完整解压到一个普通目录**（路径可以带空格，但不要只单独抠出 `install.sh` 或 `install.ps1`，脚本依赖同目录的 `packages/` 和 `manifest.json`/`bundle.conf`）。

### Linux

打开终端进入解压目录：

```bash
# 方式一（推荐，避免 zip 解压丢失可执行位）
bash install.sh

# 或者赋予可执行权限后直接运行
chmod +x install.sh
./install.sh
```

安装完成后：

- 桌面环境应用菜单会出现 **Herdr** 启动项；也可在终端执行 `~/.local/bin/herdr-app` 启动（若 `~/.local/bin` 已在 PATH 中直接运行 `herdr-app`）。
- 后台核心由 App 自动拉起（本包默认把 herdr-core 装在 `~/.local/bin/herdr-core`，无需手动提前 `serve`）。
- 默认只安装到当前用户 `$HOME` 下，不需要 `sudo`。

### Windows

任选一种方式：

1. **双击 `install.cmd`**：自动完成安装并停留在窗口末尾展示结果，按任意键关闭。
2. **在 PowerShell 窗口执行**（避免执行策略拦截）：

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   ```

安装完成后：

- 开始菜单出现 **Herdr** 快捷方式；“设置 → 应用 → 安装的应用”中出现 **Herdr**（可正常查看版本与卸载）。
- 开始菜单重新打开 **Herdr** 即可使用（无需重启电脑或注销；新开的终端/PowerShell 窗口能直接执行 `herdr-core` / `hc` / `herdr-app`）。
- 默认安装位置：
  - App：`%LOCALAPPDATA%\Programs\herdr-app`
  - Core：`%LOCALAPPDATA%\Programs\herdr-core`

## 5. 后续升级：直接再跑一遍新离线包即可

内网已经装过任意旧版本 Herdr（无论是用本离线包还是官方安装脚本装的）时，只需在**外网重新跑一次本工作流**拿到新版离线包，带入内网解压后**像首次安装一样再次运行 `install.sh` / `install.ps1` / `install.cmd`**，即可自动升级：

| 情况 | 默认行为 |
|---|---|
| 已安装版本 **低于** 离线包版本 | 自动升级到新版本 |
| 已安装版本 **等于** 离线包版本 | 幂等跳过替换，仅补齐桌面快捷方式/软链接等缺失项；**不重启**正在运行的后台 core 服务 |
| 已安装版本 **高于** 离线包版本（例如误拿了旧离线包） | **默认不降级**，保留现有新版本并打印提示，退出码仍为 0 |
| herdr-core 需要升级 | 通过官方 `herdr-core update --from <新core>` 原地升级，正在运行的终端进程保持存活、不中断 |

升级时请特别注意：

1. **正在运行的终端会不会断？**
   - Core 原地升级利用 Herdr 的 holder 架构，只切换后台 server，**终端会话跨升级保留**（这一点已在真实旧版 core 上实测验证）。
   - App 的窗口程序（UI）在磁盘上被替换后，**已经打开的 Herdr 窗口仍是旧 UI**，关闭并重新打开 Herdr 窗口即可看到新版界面；**重新打开窗口也不会关掉你终端里跑着的任务**（任务跑在 core 的终端会话里）。
2. **个人配置会不会丢？**
   - `settings.json`、工作区文档等配置全部保留。
   - 为适配无外网环境，安装器默认在 `settings.json` 中把自动更新设为 `"updates": "off"`（避免内网每次启动都尝试连接外网更新服务器超时），并在 Linux 桌面启动项加 `HERDR_APP_NO_UPDATE=1`。首次修改前会自动备份原文件为 `settings.json.offline-bak`。若你希望保留上游设置不做此改动，可加参数 `--keep-updates`（Windows `-KeepUpdates`）。

### 常用可选参数

| 场景 | Linux (`bash install.sh ...`) | Windows (`install.ps1` 或 `install.cmd -NoPause ...`) |
|---|---|---|
| 强制覆盖（包括回退到更旧版本） | `--force` | `-Force` |
| 保留上游自动更新设置，不写 `"updates":"off"` | `--keep-updates` | `-KeepUpdates` |
| 只装/升级 App，不动 herdr-core（例如 core 由专人统一维护） | `--no-core` | `-NoCore` |
| 自定义安装目录 | `--app-dir <路径>` `--core-dir <路径>` | `-AppDir <路径>` `-CoreDir <路径>` |
| 跳过 glibc / 依赖预检 | `--skip-preflight` | `-SkipPreflight` |

非默认 `--core-dir` / `-CoreDir` 会自动在 `settings.json` 的 `"core"` 字段写入路径，保证 App 准确找到你指定的核心二进制，而不被 PATH 里的旧版本抢占。

## 6. 校验离线包完整性（可选但推荐）

从外网把 Artifact 拷入内网后，可先验证文件在拷贝过程中没有损坏：

```bash
# Linux（在解压后的包根目录执行）
sha256sum -c SHA256SUMS
```

Windows PowerShell 可对照 `SHA256SUMS` 用 `Get-FileHash -Algorithm SHA256 <文件>` 抽查或全量核对（安装脚本每次运行前也会先强制校验 `packages/` 内压缩包的 SHA-256，不一致会立即中止，绝不会改坏已安装环境）。

## 7. 卸载与回滚

卸载默认**只移除 Herdr App（桌面窗口程序）**，保留 herdr-core 运行时、`settings.json` 等个人配置以及后台正在运行的终端任务——因为 Herdr 的后台任务属于 core，删掉 App 窗口不影响任务继续运行。

- **Linux**：
  - 仅卸载 App（保留 core 和配置）：`bash uninstall.sh`
  - 连 herdr-core 一起移除（注意：若此时仍有正在运行的终端，请先保存工作）：`bash uninstall.sh --remove-core`
  - 连 `settings.json` 也删除：`bash uninstall.sh --remove-core --purge-settings`
- **Windows**：
  - 打开 **设置 → 应用 → 安装的应用 → Herdr → 卸载**；或运行 `%LOCALAPPDATA%\Programs\herdr-app\uninstall.ps1`：
    `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\herdr-app\uninstall.ps1" -Quiet`

**回滚到旧版本**：如果新版不符合预期，用之前保留的旧版本离线包加显式强制参数执行即可回退 App（Core 是否回退取决于是否加 `--no-core`）：

```bash
# Linux 回滚到旧离线包内的版本（会连同 Core 一起回退；若只回退 App 另加 --no-core）
bash install.sh --force
```

```powershell
# Windows 回滚到旧离线包内的版本
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Force
```

> Core 回退提示：新版 herdr-core 若写过新的服务端状态格式，跨大版本回退 core 前建议先确认终端内无未保存状态。默认不降级策略正是为了避免误操作引发这类问题。

## 8. 常见问题（FAQ）

- **Q：Actions 列表里找不到 `Build Herdr Offline Installer`？**
  - GitHub 只有在默认分支（`master`）存在 `.github/workflows/build-herdr-offline.yml` 后才会在 Actions 页面注册该工作流。合并到 `master` 后即可手动触发；后续指定分支测试可用 `gh workflow run build-herdr-offline.yml --ref <分支> -f platform=...`。
- **Q：为什么构建产物必须是 `herdr-offline-...` 而不是 `herdr-stage-...`？**
  - `herdr-stage-<run_id>-<attempt>` 是工作流内部传给原生 E2E Runner 的 1 天短期暂存包，仅供测试下载；E2E 通过并上传正式产物后会自动删除，因此成功运行通常只会看到以 `herdr-offline-` 开头的正式产物——它保证已在对应平台原生机器上完成真实安装与升级测试。
- **Q：为什么 Linux 包不用 `.deb` / `.rpm`？**
  - 上游官方直接发布免安装 `tar.gz`，不绑定特定发行版打包格式。`tar.gz` + `install.sh` 可在 Ubuntu / Debian 等满足 glibc 要求的发行版通用安装，也能在用户目录免 `sudo` 原地升级。
- **Q：内网机器有 `hc` 命令（比如安装了 herbstclient 窗口管理器）会冲突吗？**
  - 不会。安装器只在系统中还没有任何 `hc` 命令时才创建 `herdr-core` 的 `hc` 快捷别名；发现同名命令会主动跳过并保留你原来的命令。App 自身按固定核心路径查找 `herdr-core`（必要时通过 `settings.json` 的 `"core"` 指定），不依赖 `hc` 别名。
- **Q：能否构建时指定固定旧版本而不是最新版？**
  - 按需求设计工作流只暴露 `platform` 一个参数，始终自动打包上游当前最新 App 及其兼容最新 Core。若临时需要特定历史版本，可在本地外网机器运行 `scripts/herdr-offline-builder/` 内部函数指定版本清单，或参考 `scripts/herdr-offline-builder/README.md` 调整。日常升级直接使用最新构建即可。
