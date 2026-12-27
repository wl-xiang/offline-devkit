# Pip Download（pip 离线包下载）

`Pip Download`（`.github/workflows/pip_download.yml`）按指定平台、架构、Python 版本与 glibc 下载 pip wheel 离线包，并打包成 artifact 供内网离线安装。你无需克隆仓库或安装环境，直接在 GitHub 网站上操作即可。

## 通过 GitHub Actions 使用

1. **Fork** 本仓库到你自己的 GitHub 账号（工作流需要以你的身份在 Actions 中运行）。
2. 进入 Fork 后的仓库，点击顶部 **Actions** 标签。
3. 在左侧工作流列表中选择 **Pip Download**，点击 **Run workflow**。
4. 填写触发参数（见下表），点击 **Run workflow** 启动。
5. 运行完成后打开该次运行，在 **Summary** 底部的 **Artifacts** 区域下载 `wheels_<platform>_<python_version>_<mmdd-HHMM>.zip` 产物（若填写了 `package_prefix`，产物名为 `<package_prefix>_wheels_<platform>_<python_version>_<mmdd-HHMM>.zip`）。
6. 解压产物得到 `wheels/` 目录，在内网/目标机器上进入该目录执行 `pip install -r requirements.txt` 即可离线安装全部依赖。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `platform` | 是 | `linux` / `win` | `linux` | 目标平台 |
| `arch` | 是 | `x86_64` / `arm64` | `x86_64` | 目标架构 |
| `python_version` | 是 | `3.6`–`3.14` | `3.10` | 目标 Python 版本 |
| `glibc_version` | 是 | `2.17` / `2.28` / `2.34` | `2.28` | Linux 目标 glibc 版本（Windows 忽略），决定 manylinux 平台标签 |
| `pip_mirror` | 是 | `THU (tuna)` / `Aliyun` / `USTC` / `Official (pypi.org)` / `Other (custom URL)` | `THU (tuna)` | pip 镜像源 |
| `custom_mirror_url` | 否 | 任意 URL | 空 | 仅当 `pip_mirror` 为 `Other (custom URL)` 时必填 |
| `requirements` | 否 | 文本 | 空 | requirements.txt 内容；留空则使用仓库内的 `scripts/pip/requirements.txt` |
| `package_prefix` | 否 | 文本 | 空 | 产物名前缀；非空时产物名变为 `<package_prefix>_wheels_<platform>_<python_version>_<mmdd-HHMM>.zip`，例如 `app_wheels_win_3.13_1208-1018.zip` |

> **提示：`requirements` 输入框无法直接换行**，请使用 `$` 表示换行。例如输入
> `requests!=2.0.0$fastapi$oracledb` 会被解析为三行：`requests!=2.0.0`、`fastapi`、`oracledb`。

## 产物内容

产物解压后的 `wheels/` 目录包含所有 `.whl` 文件以及一个 `requirements.txt`，其首行为 `--no-index --find-links=./`，保证离线安装时不会连接网络。

## 校验机制

工作流内置以下检查，任一失败都会以错误退出：

- 解析镜像源：`Other (custom URL)` 但 `custom_mirror_url` 为空，或未知镜像值时报错。
- `requirements` 输入仅为空白时报错。
- 扫描 `pip_download.py` 的下载日志，发现 `ERROR` / `Error:` / `失败` 即判定失败。
- 校验 `wheels/` 下存在 `.whl` 文件，并校验 `wheels/requirements.txt` 首行正确。

## 内网安装

```bash
# 解压 Artifact 后得到 wheels/ 目录
cd wheels
pip install -r requirements.txt
```

## 本地运行脚本（scripts/pip/pip_download.py）

环境要求：Python 3.6+，依赖 `click`（`pip install click`）。

```bash
# 使用默认配置（读取 scripts/pip/.env.pip）
python scripts/pip/pip_download.py

# 指定 Python 版本 / 平台 / 架构 / glibc
python scripts/pip/pip_download.py -v 311 -p linux -a arm64 -g 2.28

# 启用打包（生成 tarballs/wheels_<platform>_<arch>_<python>.tar.gz）
python scripts/pip/pip_download.py --need-pack

# 直接下载指定包
python scripts/pip/pip_download.py requests flask
```

完整参数：

```text
Options:
  -p, --platform TEXT       目标平台 [linux, win]，可传入多个
  -a, --arch TEXT           目标架构 [x86_64, amd64, arm64, aarch64]
  -v, --python-version TEXT Python 版本 [36, 38, 39, 310, 311, 312, 313, 314, ...]
  -g, --glibc TEXT          Linux 目标 glibc 版本 [2.17, 2.28, 2.34]，仅 Linux 生效
  -d TEXT                   下载目录，默认值为 ./wheels
  -r TEXT                   依赖文件 [auto, requirements.txt, 自定义文件路径]
  --index-url, --index TEXT pip 镜像源
  --need-pack / --no-need-pack
                            是否在下载完成后打包
  -h, --help                Show this message and exit.
```

配置文件 `scripts/pip/.env.pip`：

```env
INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
PLATFORM=linux
ARCH=amd64
PYTHON_VERSION=312
D=./wheels
R=./requirements.txt
NEED_PACK=true
```

> 如需指定 Linux 目标的 glibc 版本，可在 `.env.pip` 中增加 `GLIBC=2.28`（默认 `2.17`）。

参数优先级（从低到高）：脚本默认值 → `.env.pip` → 系统环境变量 → 命令行参数。

### PyPI 镜像源

- 清华大学：https://pypi.tuna.tsinghua.edu.cn/simple
- 阿里云：https://mirrors.aliyun.com/pypi/simple/
- 中科大：https://pypi.mirrors.ustc.edu.cn/simple/

更多平台标签资料见 [platforms.md](platforms.md) 与 [platform-qa.md](platform-qa.md)。