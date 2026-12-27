# Generate Software Installer（Linux 软件安装器套件生成）

`Generate Software Installer`（`.github/workflows/generate_software_installer.yml`）为 **Zed**（`zed-industries/zed`）或 **WindTerm**（`kingToolbox/WindTerm`）生成 Linux 安装器套件：包含软件包、一键安装脚本、桌面菜单模板、图标与 MIME 关联模板，在内网离线机器上执行一个脚本即可完成安装并出现在应用菜单中。

## 使用方法

1. 进入 **Actions** → **Generate Software Installer** → **Run workflow**，选择参数后运行。
2. 运行完成后在 **Summary** 底部的 **Artifacts** 区域下载 `<app>-installer-<platform>-<semver>`（zip）。
3. 解压得到一个同名文件夹，上传到目标 Linux 机器后执行：

```bash
./install.sh ~/software/<app>
```

`<app>` 为 `zed` 或 `windterm`；安装路径仅允许字母、数字和 `_ . / + -`（会写入桌面文件的 `Exec` 行）。安装完成后应用菜单会出现对应应用，若未出现请注销并重新登录。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `software` | 是 | `zed` / `windterm` | `zed` | 目标软件 |
| `version` | 否 | 文本 | 空 | 版本号，留空自动使用最新 GA release；可带或不带 `v` 前缀（如 `1.30.2` / `v1.30.2`）。注意：WindTerm 官方暂无 Linux aarch64 包 |
| `platform` | 是 | `amd64` / `aarch64` | `amd64` | 目标架构 |
| `need_downloading` | 否 | 布尔 | `false` | 是否把软件包本体打进 artifact；不勾选可大幅减小体积，安装时 `install.sh` 会自动从 release 页下载（需要网络，可用 `HTTPS_PROXY` 指定代理） |

## 产物内容

解压后会得到一个 `<app>-installer-<platform>-<semver>/` 目录：

| 文件 | 说明 |
|---|---|
| `install.sh` | 一键安装脚本：解压软件包到 `<install_path>`，为关键二进制补可执行位；安装图标到 `~/.local/share/icons/hicolor/512x512/apps/`，生成桌面菜单 `~/.local/share/applications/<app>.desktop`，注册 MIME 关联 `~/.local/share/mime/packages/<app>.xml` 并尽力刷新桌面数据库 |
| `<app>.desktop` | 桌面菜单模板（安装时替换 `Exec` / `Icon` 为真实路径；WindTerm 额外补充 `ssh://`、`sftp://`、`telnet://` 协议关联） |
| `<app>.mime.xml` | MIME 关联模板（Zed 声明 `zed://`；WindTerm 声明 `ssh://` / `sftp://` / `telnet://`） |
| `<app>.png` | 应用图标 |
| `<软件包本体>` | 仅当 `need_downloading=true` 时包含 |
| `README.md` | 该套件的安装、行为、卸载说明 |

安装脚本优先使用同目录已捆绑的软件包；未捆绑时（默认）自动从对应 release 地址下载。

## 卸载

```bash
rm -rf ~/software/<app>
rm -f ~/.local/share/applications/<app>.desktop \
      ~/.local/share/mime/packages/<app>.xml \
      ~/.local/share/icons/hicolor/512x512/apps/<app>.png
update-desktop-database ~/.local/share/applications 2>/dev/null || true
update-mime-database ~/.local/share/mime 2>/dev/null || true
```

## 备注

- 运行 Summary 中会列出解析到的 release tag、实际下载 URL、软件包文件名、是否捆绑本体以及产物名称。
- 对应软件包发布页不提供签名校验，请自行确认来源可信。
- 运行时依赖（图形库等）与官方包一致，遇到缺库报错请按提示安装对应系统库。