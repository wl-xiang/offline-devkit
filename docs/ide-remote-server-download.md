# IDE Remote Server Download（IDE 远程开发 Server 离线下载）

`IDE Remote Server Download`（`.github/workflows/ide_remote_server_download.yml`）在外网下载 **Zed** 或 **VS Code** 的远程开发 Server，并按客户端识别规则重命名或整理为可直接摆放的目录结构，解决内网开发机无法访问外网下载 Server 的问题。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `ide` | 是 | `zed` / `vscode` | `zed` | 目标 IDE |
| `version` | 否 | 文本 | 空 | 版本号，留空自动使用最新 GA（Zed）/ stable（VS Code）。Zed 填 GitHub Release 的 GA 版本（可带或不带 `v`，如 `1.30.2` / `v1.30.2`）；VS Code 填官方 stable 更新源中的 GA 版本（如 `1.106.3`） |
| `platform` | 是 | `aarch64` / `x86_64` | `aarch64` | 远程服务器二进制目标架构（VS Code 内部自动映射：`aarch64`→`arm64`、`x86_64`→`x64`） |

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

## 运行 Summary

运行结束后 Summary 会列出解析到的版本/commit、下载 URL、最终文件名/目标目录、产物名称，以及 Zed 的部署命令或 VS Code 的部署教程。