# IDE Remote Server Download（IDE 远程开发 Server 离线下载）

`IDE Remote Server Download`（`.github/workflows/ide_remote_server_download.yml`）在外网下载 **Zed**、**VS Code**、**Winc** 或 **OpenIDEA** 的远程开发 Server，并按客户端识别规则重命名或整理为可直接摆放的目录结构，解决内网开发机无法访问外网下载 Server 的问题。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `ide` | 是 | `zed` / `vscode` / `winc` / `openidea` | `zed` | 目标 IDE |
| `version` | 否 | 文本 | 空 | 版本号，留空自动使用最新 GA（Zed / Winc / OpenIDEA）/ stable（VS Code）。Zed、Winc、OpenIDEA 填 GitHub Release 的 GA 版本（可带或不带 `v`，如 `1.30.2` / `v1.30.2`、`0.4.0` / `v0.4.0`、`0.1.64` / `v0.1.64`）；VS Code 填官方 stable 更新源中的 GA 版本（如 `1.106.3`） |
| `platform` | 是 | `aarch64` / `x86_64` | `aarch64` | 远程服务器二进制目标架构（VS Code 内部映射：`aarch64`→`arm64`、`x86_64`→`x64`；Winc 映射：`aarch64`→`Linux-aarch64`、`x86_64`→`Linux-x86_64`；OpenIDEA 映射：`aarch64`→`linux-aarch64`、`x86_64`→`linux-x86_64`） |

## Zed

- **产物**：`zed-remote-server-<platform>-<semver>`，解压后是已按客户端规则重命名的二进制文件 `zed-remote-server-stable-<semver>+stable.<build_number>.<commit_sha>`（完整版本串从 release tag、构建 run 号与 commit 解析得到，文件名必须与客户端查找的一致）。
- **部署**：上传到远程主机 `~/.zed_server/` 下并赋予可执行权限：

```bash
scp <artifact 解压出的二进制> <user>@<host>:~/.zed_server/zed-remote-server-stable-<完整版本串>
ssh <user>@<host> 'chmod +x ~/.zed_server/zed-remote-server-stable-<完整版本串>'
```

## VS Code

- **产物**：`vscode-remote-server-<platform>-<version>`（zip），解压后得到 `vscode-server/` 目录，结构已对齐远程主机 `~/.vscode-server/`：

```text
vscode-server/
├── <commit 命名的 CLI 可执行文件>
└── cli/
    └── servers/
        └── Stable-<commit>/
            └── server/
                ├── node
                ├── product.json
                └── bin/code-server
```

- **部署**：把解压出的 `vscode-server/` 目录下的**内容**（CLI 文件和 `cli/`）同步到远程主机 `~/.vscode-server/`：

```bash
rsync -av <解压出的 vscode-server 目录>/ <user>@<host>:~/.vscode-server/
```

上传后可在远程主机检查三样文件存在且可执行：`~/.vscode-server/<CLI>`、`~/.vscode-server/cli/servers/Stable-<commit>/server/node`、`~/.vscode-server/cli/servers/Stable-<commit>/server/bin/code-server`，也可运行 `~/.vscode-server/<CLI> --version` 验证。

- **注意事项**：
  - 版本必须精确匹配：`<commit>` 需与本地 VS Code「帮助 → 关于」里的 Commit（40 位小写十六进制）完全一致，否则客户端仍会联网下载；升级本地 VS Code 后需重新下载部署。
  - 拷贝必须完整（缺 `node` 或 `bin/code-server` 会被当成已安装但启动失败），推荐 `rsync -av` 而非 `scp -r`。
  - 若远程主机 glibc < 2.28（如 CentOS 7），本产物无法运行，需改用 legacy 版 server 并放置于旧版布局 `~/.vscode-server/bin/<commit>/`。
  - 适用于新版 Remote-SSH（扩展 0.107+，CLI 引导方式）；若关闭了 `remote.SSH.useExecServer` 会走旧版布局 `~/.vscode-server/bin/<commit>/`。
  - 不需要手动创建任何 `.done` 标志文件，只要目录结构摆对即可。

## Winc

- **产物**：`winc-remote-server-<platform>-<version>`（zip），解压后得到 `winc-server/` 目录，结构已对齐远程主机 `~/.winc-server/`：

```text
winc-server/
└── <sha256前16位>/
    └── winc-server        # 文件名固定为 winc-server，权限 700
```

- **远端路径与规则**：
  - 默认路径：`~/.winc-server/<sha256前16位>/winc-server`；若 `$HOME` 不可写则回退到 `/tmp/.winc-server-<uid>`。
  - `<sha256前16位>` 是 release 资产 `winc-server-<版本>-Linux-<arch>` 完整文件的 SHA-256 前 16 位十六进制（小写），由 Action 自动计算并写入目录名。
  - 目录里的二进制文件名必须去掉版本号与平台，统一改名为 `winc-server`，并且必须可执行（`chmod 700`）。
  - 支持通过全局 `remote.serverDir` 或单主机 `remote.hosts.<host>.serverDir` 覆盖根目录；`~/` 前缀会相对远端用户主目录解析，不支持反斜杠和控制字符。
- **客户端判定与版本绑定**：
  - 连接时引导脚本只检查 `~/.winc-server/<digest>/winc-server` 存在且可执行，且字节数与客户端内置清单 `WINC_REMOTE_SERVERS` 中该系统的 size 相等；远端不校验哈希。
  - 清单与 Winc 客户端版本绑定（digest 也随二进制内容变化），升级 Winc 后需要按新版本重新下载部署。
  - 每次连接会清理其他纯十六进制命名的旧摘要目录（只删除其中的 `winc-server` 并移除空目录）。
- **部署**：

```bash
ssh <user>@<host> 'mkdir -p ~/.winc-server'
rsync -av winc-server/ <user>@<host>:~/.winc-server/
ssh <user>@<host> 'chmod 700 ~/.winc-server/<sha256前16位>/winc-server'
```

上传后可在远程主机验证 `test -x ~/.winc-server/<digest>/winc-server` 且 `wc -c` 等于 Action Summary 中给出的 asset 字节数。若本机（客户端所在机器）也需要离线提供 server 原文件，可放到 Winc 安装目录，或用 `WINC_SERVER_DIR` 指向放置 `winc-server-<版本>-<system>` 的目录。

## OpenIDEA

- **产物**：`openidea-remote-server-<platform>-<version>`（zip），解压后得到 `openidea-server/` 目录，结构已对齐远程主机 `~/.openidea/server/`：

```text
openidea-server/
└── <version>/
    └── <blake3前16位>/
        └── openidea-server    # 文件名固定为 openidea-server，权限 755
```

- **远端路径与规则**：
  - 默认路径：`~/.openidea/server/<version>/<blake3前16位>/openidea-server`（Windows 远程主机为 `%USERPROFILE%\.openidea\server\<version>\<build>\openidea-server.exe`）。
  - `<version>` 是桌面端版本号（不带 `v`，如 `0.1.64`），必须与本地 OpenIDEA 客户端版本一致。
  - `<blake3前16位>` 是对**解压后的** `openidea-server` 二进制做 BLAKE3 取十六进制前 16 位（小写）；release 压缩包旁的 `.sha256` 只用于校验 `.gz` 下载，与目录名无关（Action 会先用它校验压缩包，再解压并计算 BLAKE3）。
  - 二进制文件名固定为 `openidea-server`，权限 `755`。
- **客户端判定与版本绑定**：
  - 连接时桌面端在主机执行 `ls -d ~/.openidea/server/<version>/*/openidea-server` 判断是否已安装。
  - 本机有同版本 server 二进制时会计算其 BLAKE3 前 16 位作为 `<build>`，命中 `.../<version>/<build>/openidea-server` 则跳过上传；不命中经 SFTP 上传并清理同 version 下其他 build 目录。
  - 远端不校验文件大小/哈希，但启动后 `--version`/协议握手会校验版本与协议，版本不匹配或没有执行权限都会失败。
  - 若桌面端完全离线且本机没有任何 server 二进制，下载失败后会回退使用主机上 `~/.openidea/server/<version>/` 下已存在的第一个 build（不要求目录名与 BLAKE3 一致）；推荐仍按真实 BLAKE3 命名，避免本机存在二进制时因 `<build>` 不匹配而重新上传。
  - 本机侧也支持离线：把该二进制放到 `OPENIDEA_SERVER_BINARY` 指向的位置、应用可执行文件同目录（要求与远端平台相同），或本机数据目录的 `server/<version>/<os>-<arch>/openidea-server`。
- **部署**：

```bash
ssh <user>@<host> 'mkdir -p ~/.openidea/server'
rsync -av openidea-server/ <user>@<host>:~/.openidea/server/
ssh <user>@<host> 'chmod 755 ~/.openidea/server/<version>/<blake3前16位>/openidea-server'
ssh <user>@<host> '~/.openidea/server/<version>/<blake3前16位>/openidea-server --version'
```

## 运行 Summary

运行结束后 Summary 会列出解析到的版本/commit、下载 URL、最终文件名/目标目录、产物名称，以及各 IDE 对应的部署教程或命令。