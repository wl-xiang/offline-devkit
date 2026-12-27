# Npm Download（npm 离线包下载）

`Npm Download`（`.github/workflows/npm_download.yml`）把指定 npm 包（含全部子依赖）下载并打包成可下载的 artifact，供内网离线安装或发布到私有 Verdaccio。无需克隆仓库或安装环境，直接在 GitHub 网站上操作即可。

## 通过 GitHub Actions 使用

1. **Fork** 本仓库到你自己的 GitHub 账号（工作流需要以你的身份在 Actions 中运行）。
2. 进入 Fork 后的仓库，点击顶部 **Actions** 标签。
3. 在左侧工作流列表中选择 **Npm Download**，点击 **Run workflow**。
4. 填写触发参数（见下表），点击 **Run workflow** 启动。
5. 运行完成后打开该次运行，在 **Summary** 底部的 **Artifacts** 区域下载 `npm_packages` 产物。
6. 解压产物后得到一个顶层 `packages/` 文件夹（所有内容都在其中，不会散落到当前目录）。在内网机器上进入该目录执行 `npm install --offline` 即可完全离线安装。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `packages` | 否 | 文本 | 空 | 包列表；一行一个包名，用 `$` 表示换行。留空则使用 `source` 选中的仓库文件 |
| `source` | 是 | `packages.txt` / `package.json` | `packages.txt` | 当 `packages` 留空时使用的仓库文件 |
| `registry` | 是 | `npmmirror (taobao)` / `Tencent` / `Huawei` / `THU (tuna)` / `USTC` / `Official (npmjs.org)` / `Other (custom URL)` | `npmmirror (taobao)` | npm 镜像源 |
| `custom_registry_url` | 否 | 任意 URL | 空 | 仅当 `registry` 为 `Other (custom URL)` 时必填 |
| `node_version` | 是 | `18` / `20` / `22` / `24` | `20` | 运行 npo 的 Node.js 版本 |

> **提示：`packages` 输入框无法直接换行**，请使用 `$` 表示换行。例如输入 `vue$axios$react` 会被解析为三行 `vue`、`axios`、`react`。当同时填写了 `packages` 与选择了 `source` 时，以 `packages` 为准。

## 产物内容

产物 `npm_packages` 解压后为顶层 `packages/` 文件夹，其中包含：

- 所有依赖的 `.tgz` 离线包（含全部子依赖）；
- `package.json`：把每个依赖都声明为本地 tarball（`file:./xxx.tgz`）的离线安装清单，在 `packages/` 内执行 `npm install --offline` 时 npm 只读取磁盘上的 tarball，不访问任何 registry；
- `README.md`：包含包列表、离线安装说明，以及发布到本地 Verdaccio 的命令。

## 内网安装

```bash
cd packages
npm install --offline
```

如需把依赖直接安装进自己的项目，在项目根目录执行：

```bash
npm install ./packages/*.tgz --offline
# Windows PowerShell：
npm install (Get-ChildItem ./packages/*.tgz).FullName --offline
```

> 若遇到 `npm error class extends value undefined is not a constructor or null`，通常说明离线机器上的 Node.js + npm 安装损坏或版本不匹配（npm 自身内置模块加载失败），此时任意 npm 命令都会报同样的错，与下载的包无关。请重装 Node.js 并清理残留的全局 npm 目录，确保 `node -v` 与 `npm -v` 版本匹配。

## 发布到本地 Verdaccio

`packages/package.json` 中 `private` 为 `false`，可直接发布到私有 registry：

```bash
cd packages
npm login --registry http://localhost:4873
npm publish --registry http://localhost:4873
```

内网机器随后配置 registry 即可安装：

```bash
npm config set registry http://<verdaccio-host>:4873
npm install npm-offline-packages
```

## 校验机制

工作流内置以下检查，任一失败都会以错误退出：

- 解析镜像源：`Other (custom URL)` 但 `custom_registry_url` 为空，或未知镜像值时报错。
- `packages` 输入仅为空白时报错。
- 扫描 `npo_fetch.py` 的下载日志，发现 `ERROR` / `Error:` / `下载失败` 即判定失败。
- 校验 `packages/` 下存在 `.tgz` 文件，且存在 `packages/package.json`。
- 基于下载到的全部 `.tgz` 生成 `packages/package.json` 离线安装清单和 `packages/README.md` 使用说明，并将产物归档为顶层 `packages/` 文件夹。

## 本地运行脚本（scripts/npm/）

环境要求：Node.js 18+、npm 9+，以及全局安装的 `npm-offline-packager`（npo）：

```bash
npm install -g npm-offline-packager
# 或使用脚本（默认走 npmmirror 镜像）
bash scripts/npm/npo_setup.sh
```

`scripts/npm/npo_fetch.py` 依赖 Python 3.6+ 与 `click`、`jinja2`（`pip install click jinja2`）：

```bash
# 使用 packages.txt
python scripts/npm/npo_fetch.py --pt scripts/npm/packages.txt

# 使用 package.json
python scripts/npm/npo_fetch.py -p package.json

# 直接下载指定包
python scripts/npm/npo_fetch.py vue axios react

# 启用打包
python scripts/npm/npo_fetch.py --need-pack
```

完整参数：

```text
Options:
  -r, --registry TEXT       npm 镜像源
  -d, --destination TEXT    下载目录
  -p, --package-json TEXT   package.json 文件路径
  --packages-txt, --pt TEXT packages.txt 文件路径（一行一个包名）
  --need-pack / --no-need-pack
                            是否在下载完成后打包
  -h, --help                Show this message and exit.
```

辅助脚本：

| 文件 | 用途 |
|---|---|
| `scripts/npm/.env.npm` | 默认配置（镜像源、下载目录、packages.txt、是否打包） |
| `scripts/npm/npo_setup.sh` | 通过 npmmirror 安装 `npm-offline-packager` |
| `scripts/npm/npo_fetch.sh` | `npo fetch` 命令示例模板 |
| `scripts/npm/npm_install.sh` | 从 `./packages/*.tgz` 离线安装依赖 |
| `scripts/npm/packages.txt`、`scripts/npm/package.json` | 默认包列表文件 |

配置文件 `scripts/npm/.env.npm`：

```env
REGISTRY=https://registry.npmmirror.com
D=./packages/
PT=./packages.txt
NEED_PACK=true
```

参数优先级（从低到高）：脚本默认值 → `.env.npm` → 系统环境变量 → 命令行参数。

### npm 镜像源

- 淘宝：https://registry.npmmirror.com
- 腾讯云：https://mirrors.cloud.tencent.com/npm/
- 华为云：https://repo.huaweicloud.com/repository/npm/
- 清华：https://mirrors.tuna.tsinghua.edu.cn/npm/
- 中科大：https://mirrors.ustc.edu.cn/npm/

其他 npm 离线方案（缓存法等）见 [npm-offline-package-guide.md](npm-offline-package-guide.md)。