# Herdr 离线安装包构建工具（`scripts/herdr-offline-builder`）

为 GitHub Actions `Build Herdr Offline Installer`（`.github/workflows/build-herdr-offline.yml`）提供全部构建、Core 协议匹配、安装/卸载脚本模板与原生端到端测试逻辑。工作流 YML 只做薄编排。

> 面向最终内网用户的安装、升级与卸载操作手册见 [docs/build-herdr-offline.md](../../docs/build-herdr-offline.md)（构建产物的 `README.md` 也会内嵌对应版本与平台的专属说明）。

## 目录结构

```text
scripts/herdr-offline-builder/
├── main.py                        # 构建 / 测试入口（build / test 子命令），写 GITHUB_OUTPUT 与 Step Summary
├── e2e.py                         # 三平台原生 Runner 共用的真实二进制 E2E 脚本
├── herdr_builder/
│   ├── common.py                  # 平台映射、semver 比较、HTTP 下载/哈希校验、安全 token、输出工具
│   ├── upstream.py                # 上游 latest/versioned manifest、src/hc.rs 协议解析、Core 选取、压缩包安全与 glibc 检测
│   ├── package.py                 # 离线包组装、README 模板渲染、bundle.conf 生成、原生 linux-amd64 core schema 预检
│   └── summary.py                 # GitHub Actions Step Summary 中文报告
├── templates/
│   ├── install.sh                 # Linux 安装/自动升级脚本（bash，ShellCheck 零告警）
│   ├── uninstall.sh               # Linux 卸载脚本（默认保留 herdr-core、配置与运行终端）
│   ├── install.ps1                # Windows 安装/自动升级脚本（UTF-8 BOM，兼容 Windows PowerShell 5.1）
│   ├── install.cmd                # Windows 双击/命令行入口（纯 ASCII + CRLF，包装 powershell.exe）
│   ├── uninstall.ps1              # Windows 卸载与“设置 → 应用”注册脚本（UTF-8 BOM + CRLF）
│   └── README.template.md         # 包内中文安装文档模板（{{TOKEN}} 严格替换，禁止残留占位符）
└── tests/
    ├── test_builder.py            # 纯离线单元测试（协议/semver/归档安全/glibc/编码/模板注入）
    └── test_install_sh.py         # 使用 stub 二进制在隔离 HOME 下真实执行 install.sh/uninstall.sh 的行为测试
```

所有 Python 代码**零第三方 pip 依赖**（仅 Python 标准库，Python 3.9+ 可运行）。

## 为什么必须额外捆绑 herdr-core？

用户常会以为 Herdr App 桌面压缩包“自带了 herdr core”。实际上游 `herdrdev/herdr-app` 官方 `.github/workflows/release.yml` 明确标注 `no core inside, people get the core's own release`：

- App 官方压缩包（`herdr-app-<target>.tar.gz`）里只有 `herdr-app/` 目录（可执行文件、`herdr-app.svg`、LICENSE、THIRD-PARTY-NOTICES）。
- 官方安装脚本是在安装时从 `https://releases.herdr.dev/core/latest.json` 联网下载 herdr-core。若只把 App 压缩包拷到内网，**全新内网机器首次安装会没有核心运行时**。

因此本工具保留官方原版 App 压缩包原封不动放入 `packages/`，同时下载并捆绑协议代次兼容的官方 herdr-core 压缩包（同样原封不动、按官方清单 `sha256` 校验）。这样包内既满足“离线安装资源包”，又保证内网首次安装完整可用，且后续升级时与官方发布物字节一致。

## Core 兼容选取依据（后续上游演进时务必遵守）

App 与 Core 独立发版（如 App `0.1.21`、Core `0.1.23`），App 运行时通过 `src/hc.rs` 中的两条规则决定接受哪个 `herdr-core`：

1. **协议代次 `GENERATION` 必须完全相等**：`src/hc.rs::check()` 中 Core 的 `generation` 大于 App 判为不兼容（代际过新），小于 App 也判为不兼容（代际过旧）。因此本工具解析对应 App tag `v<version>` 下 `src/hc.rs` 的 `pub const GENERATION: u64 = ...`（优先走 `api.github.com` contents API 带 token 拉取，回退 `raw.githubusercontent.com`），再与 Core 清单的 `generation` 字段比较。
2. **版本下限 `core_min`**：Core 版本必须 `>= app/latest.json` 的 `core_min`（字段在 app manifest 中，当前为 `0.1.11`）。
3. **RPC 方法覆盖（`USES`）**：`src/hc.rs` 的 `pub const USES: &[&str] = &[...]` 列出 App 调用的全部 RPC 方法名。同一代次内 Core 只增不删方法；本工具在构建阶段对 `linux-amd64` 直接运行包内 `herdr-core --version` 与 `herdr-core schema`，断言 `--version` 输出精确为 `hc <core_version>` 且 `USES` 全部包含在 `schema.methods` 中。另外两种平台在各自原生 Runner 安装完成后实跑已安装的 `herdr-core schema` 做同样断言。
4. **选取顺序**：先取 `https://releases.herdr.dev/core/latest.json`，满足上述 1+2+目标平台条目存在即采用（这样同一版本内未来的 bugfix core 能自然跟随最新）；若不满足（例如未来 Core 升到 generation 2 而 App 仍为 generation 1），回退拉取 `https://releases.herdr.dev/core/<core_min>/manifest.json` 并再次校验代次与方法覆盖。`src/hc.rs` 解析失败时直接报错退出，绝不瞎猜协议代次。

### App 查找 herdr-core 的顺序

依据上游源码，App 按如下顺序查找 core 可执行文件：

1. `settings.json` 中 `"core"` 字段指定的路径；
2. `PATH` 中的 `herdr-core`；
3. 常见默认目录（Linux `~/.local/bin`，Windows `%LOCALAPPDATA%\Programs\herdr-core`）。

安装脚本据此处理外部 core（例如包管理器装在 `/usr/local/bin` 的 core）：

- PATH 上的外部 core 已存在但版本低于捆绑版本时：若其所在目录可写（普通用户级安装）优先原地用 `update --from` 升级它；若目录只读（系统包管理器目录）或升级失败，回退安装到默认 `CORE_DIR` 并在 `settings.json` 中精准写入 `"core"` 指向新二进制路径，避免旧 PATH core 遮蔽新 core。
- 若 `--core-dir` 指定的不是默认目录，或检测到默认目录之外有会遮蔽的旧 core，同样写入 `"core"` pin。

## 后续升级兼容设计（内网重复 install 自动 upgrade）

### App 原地升级

- **版本决策**：读取已安装 `herdr-app --version` 与包内版本比对：旧版 → 自动升级；相同版本 → 幂等跳过替换并补齐软链接/桌面文件/图标；更高版本已安装 → 默认保留不降级并打印说明（显式 `--force` / `-Force` 才覆盖回退）。
- **Linux**：解压到临时目录并预检通过后才替换。先把新目录放到 `$APP_DIR.new.$$`，将旧目录挪到 `$APP_DIR.old.$$` 备份，再原子 `mv` 新目录就位（失败自动回滚）；随后重建 `~/.local/bin/herdr-app` 软链接（若该位置原先是普通文件先备份为 `.bak`）、`~/.local/share/applications/herdr-app.desktop`（`Exec=env HERDR_APP_NO_UPDATE=1 ...`）和 `hicolor/scalable/apps/herdr-app.svg`。
- **Windows**：官方 `install.ps1` 采用目录改名法——运行中的 Windows 可执行文件**所在目录可以重命名、但不能删除**。脚本把现有 `$dir` 改名为 `$dir.old`（残留 `.old` 下次安装尽力清理），移入新目录，因此即使用户当前开着 Herdr 窗口也不会卡住；提示重新打开 Herdr 窗口加载新版 UI，**无需关闭或中断任何终端**。
- **Windows 集成**：注册 Start Menu `Herdr.lnk` 快捷方式与 `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\Herdr`（写入 `DisplayVersion`、`UninstallString` 等，支持从“设置 → 应用”卸载）；把 App 目录和 Core 目录加入用户 PATH（直接读/写 `HKCU\Environment` 原始注册表 `REG_EXPAND_SZ`/`REG_SZ`，保留 `%USERPROFILE%` 等未展开变量，调用 `user32.dll SendMessageTimeout` 广播 `WM_SETTINGCHANGE`，同时更新当前进程 `$env:Path`）。

### herdr-core 原地无损升级（保留运行中的终端）

核心命令（**严禁同时传 `--from` 和 `--version`**，上游 clap 定义为互斥参数）：

```bash
<已安装路径的 herdr-core> update --from <解压目录内的 herdr-core[.exe]>
```

- `--from` 指向解压目录中的新二进制（**不要事先从解压目录移动/删除它**）：Windows `update` 内部的 `swap_in` 会从 `from.parent()` 一并复制 `conpty/conpty.dll` 与 `conpty/x64/OpenConsole.exe`。所以 Windows 包内严格检查 Core zip 包含 `herdr-core.exe`、`conpty/conpty.dll`、`conpty/x64/OpenConsole.exe`。
- `update --from` 先替换磁盘二进制，再对已运行的后台 core 执行 `server.restart`。上游 holder 进程独立于 server 进程持有终端 PTY/ConPTY，因此 server 重启而 **holder PID 与运行中的终端保持存活**（本地与 GitHub Runner 均实测验证 `keepme` 终端 `state=live` 且终端 address 不变）。若 core 后台服务原本未运行，`update` 末尾的 `server.status` 会将其拉起（与官方安装器行为一致）。
- 版本判断：已存在可执行 core 时先比版本——旧版本执行 `update --from`；相同版本直接跳过（不调用 `update`，后台 server PID 保持不变）；更高版本默认保留不降级。即使 `update` 因非关键步骤返回非零，只要磁盘二进制 `--version` 已变为目标版本也降级为警告而不是误报失败。
- **官方更新源写死为何安全**：`herdr-core update --from` 只在本地交换二进制；但 Herdr App/Core 日常后台自动检查更新（`core/latest.json`）在内网会失败重试，因此安装器默认在 `settings.json` 合并 `"updates": "off"`（上游官方关闭自动更新配置）并为 Linux desktop `Exec` 加上 `HERDR_APP_NO_UPDATE=1`。
  - `settings.json` 合并**不用 Python、也不用 PowerShell `ConvertFrom-Json | ConvertTo-Json` 往返序列化**（PS 5.1 会把 ISO 时间字符串强转成 `DateTime` 破坏原格式）：用字符串级正则替换/插入精确改 `"updates"` 字段，保留其余所有字节和排版；首次改动备份为 `settings.json.offline-bak`；以 UTF-8 **无 BOM** 写入（Rust `serde_json` 不接受 BOM）；Linux 有 `python3` 时额外做一次 `json.load` 临时副本合法性校验，不合法绝不覆盖原文件。
- **herbstclient `hc` 同名冲突**：窗口管理器 herbstclient 的命令也叫 `hc`。官方只在 `! command -v hc`（Windows `Get-Command hc` 找不到）且目标目录 `hc`/`hc.exe` 不存在时才建立链接/硬链接，本工具沿用同样保护，绝不覆盖用户已有的 `hc` 命令。

## 平台与系统依赖基线

| `platform` | 上游 target 键 | E2E Runner | 运行库基线 | 说明 |
| --- | --- | --- | --- | --- |
| `linux-amd64`（默认） | `linux-x86_64` | `ubuntu-22.04` | glibc ≥ `2.35` | 与上游 Ubuntu 22.04 构建基线一致（包内自动扫描 ELF `GLIBC_x.y` 取最大值作为下限） |
| `linux-arm64` | `linux-aarch64` | `ubuntu-24.04-arm` | glibc ≥ 包内 ELF 实测值（通常 `2.35`） | ARM64 原生 Runner 构建后实机 E2E |
| `windows-amd64` | `windows-x86_64` | `windows-2022` | Windows 10/11 64 位 / Server 2016+ | 自带 ConPTY 文件；GUI 子系统 exe 的 `--version` 在 gpui 初始化前打印返回 |

Linux glibc 版本通过纯 Python 正则扫描 ELF 字节中的 `GLIBC_(\d+\.\d+)` 得出（无需目标架构的 `readelf`，跨架构打包也能准确计算）。安装脚本默认执行 `ldd` 动态库缺失检查（`libxcb.so.1`、`libxkbcommon.so.0` 等缺失时给出醒目的 apt/dnf 包名提示；默认仅警告不阻断文件安装，`--skip-preflight` 可跳过 glibc/依赖预检）。若目标机 `/tmp` 挂载了 `noexec`，`install.sh` 会自动把预检用的临时 core 落到 `$CORE_DIR` 下执行后再删除，不会在 `noexec` `/tmp` 上误报 core 损坏。

### 为什么使用 tar.gz 安装器而不是 `.deb` / `.rpm`？

上游官方直接分发免安装 `tar.gz`（Windows 同为 `tar.gz`）与对应 `install.sh` / `install.ps1`，同一个压缩包覆盖所有 Linux 发行版。打成 `.deb` 或 `.rpm` 会把 glibc / 发行版 ABI 约束进一步绑死（如 Ubuntu 22.04 的 deb 不能装到 Debian 12 以外的混搭版本，rpm 对 RHEL/openSUSE 各自要求不同），反而降低离线内网兼容性。

## GitHub Actions 工作流验证策略

`.github/workflows/build-herdr-offline.yml` 只有两个 job：

1. `build`（`ubuntu-24.04`）：
   - 先跑 `python3 scripts/herdr-offline-builder/main.py test`（单元测试 + Linux stub 真实脚本行为测试）；
   - 执行 `main.py build --platform "${{ inputs.platform }}" --out dist`；
   - 把 `dist/bundle` 上传为**短期内部暂存 Artifact**（名称 `herdr-stage-<run_id>-<attempt>`，`retention-days: 1`），暂存包不作为正式交付产物；E2E 通过并上传正式产物后会被自动删除，Actions 页面不会出现重复的 Artifact。
2. `e2e`（`needs: build`，`runs-on` 来自构建输出的 `runner_label`）：
   - 下载暂存 Artifact 到 **`e2e bundle`（故意带空格的路径）**，覆盖空格路径下的引号转义；
   - 运行 `python scripts/herdr-offline-builder/e2e.py --artifact-dir "e2e bundle"`；
   - **只有 E2E 通过后才上传正式命名的 Artifact** `herdr-offline-<platform>-<app_version>`（`retention-days: 14`），随后调用 GitHub API 删除暂存 Artifact，确保 Actions 页面最终只保留一份正式产物。因此下载到的正式产物必然是在对应 CPU 架构/操作系统上完整跑通安装与升级的包。

`e2e.py` 验证内容（全程安装器子进程网络毒化：`HERDR_RELEASES_URL=http://127.0.0.1:9` 且代理指向 `127.0.0.1:9`，只有预下载旧版前置包用普通网络）：

- 校验 `SHA256SUMS` 与 `manifest.json` 哈希；Windows 用 PowerShell 5.1 `Parser::ParseFile` 检查 AST 与 UTF-8 BOM；
- **真实离线升级**：先从版本化 manifest 下载旧版 App/Core（校验官方 sha256），布置到默认安装目录，写入带自定义字段的 `settings.json`，启动旧 core server 并后台运行长驻终端 `keepme`；再离线运行新安装器，验证：
  - App/Core `--version` 升级到目标版本，`herdr-core schema` 覆盖 App `USES`；
  - 后台 server 已切换到新 core 版本，**`keepme` 终端仍为 `live` 且 `address` 不变**；
  - `settings.json` 自定义键原样保留、`updates` 变为 `"off"`、有 `.offline-bak`；
  - Linux 软链接/desktop/icon、Windows Start Menu `Herdr.lnk` TargetPath、`HKCU` 卸载注册表 `DisplayVersion` 与用户 PATH、ConPTY 文件全部正确。
- **幂等重跑**：换另一种脚本调用方式（Linux 直接 `./install.sh`，Windows 直接 `powershell -File install.ps1`），断言后台 core server PID 不变（未无谓重启）。
- **防降级**：构造旧版本参数的离线包副本执行安装，断言已安装新版本不被降级且退出码为 0。
- **篡改拦截**：在 Core 压缩包尾部追加字节破坏 SHA-256，断言安装器非零退出、报错含 SHA-256/哈希且未触碰已装环境。
- **参数覆盖**：验证 `--keep-updates`/`--no-core`（Windows `-KeepUpdates`/`-NoCore`）。
- **卸载保留核心**：运行卸载脚本，验证 App 目录/软链接/快捷方式/桌面文件/卸载注册表项/PATH 已移除，而 **herdr-core 仍在、`keepme` 终端仍在运行**。
- **`hc` 冲突与自定义目录**：PATH 放入同名 dummy `hc`（脚本或 `hc.cmd`），加自定义 App/Core 目录安装，验证不覆盖 dummy、不生成冲突 `hc`/`hc.exe`、非默认 Core 目录写入 `settings.json` `"core"`，卸载自定义 App 目录成功。
- `finally` 清理：只停测试专用 `HC_SESSION`（Linux 独立 `XDG_RUNTIME_DIR`、干净 PATH 不含真实用户 `~/.local/bin`）对应的后台服务与命令行含测试临时目录前缀的进程，**绝不按模糊 `herdr` 关键字杀进程**。

## 本地开发自检

```bash
cd scripts/herdr-offline-builder

# 1. 编译/语法自检 + 单元测试与 Linux 脚本行为测试
python3 -m py_compile main.py e2e.py herdr_builder/*.py tests/*.py
shellcheck templates/install.sh templates/uninstall.sh
python3 main.py test

# 2. 本地外网构建指定平台离线包
python3 main.py build --platform linux-amd64 --out /tmp/hb-dist

# 3. 在隔离环境中运行真实二进制 E2E（严禁直接指向真实用户的安装目录）
python3 e2e.py --artifact-dir /tmp/hb-dist/bundle
```

> 安全提醒：在本机（尤其是已安装并正在运行 Herdr 的开发机上）手工调试 `install.sh`/`install.ps1` 或 `e2e.py` 时，必须像 `e2e.py` 一样传入隔离的 `HOME`/`XDG_CONFIG_HOME`/`XDG_DATA_HOME`/`XDG_STATE_HOME`/`XDG_RUNTIME_DIR`（0700）、独立 `HC_SESSION` 以及**不包含真实 `~/.local/bin`** 的干净 `PATH`。否则 `install.sh` 可能找到你本机正在使用的 `herdr-core` 并对其执行 `update --from`。

也可通过 `--releases-base` 或环境变量 `HERDR_RELEASES_BASE` 指向私有镜像源（清单格式与 `releases.herdr.dev` 一致），用于离线镜像仓库测试；`HERDR_APP_REPO` 可覆盖默认的上游源码仓库名 `herdrdev/herdr-app`（`herdr-app` 仓库公开，若未来上游迁移仓库无需改代码）。
