"""Render a concise Chinese Step Summary for a built Herdr offline bundle."""


def render_build_summary(info: dict) -> str:
    glibc_text = f"{info['glibc_min']}" if info.get("glibc_min") else "不适用（Windows 原生二进制）"
    return f"""## Herdr 离线安装包构建完成 ✅

| 项目 | 值 |
| --- | --- |
| 目标平台 (`platform`) | `{info['platform']}`（上游目标 `{info['vendor_target']}`） |
| Artifact 名称 | `{info['artifact_name']}` |
| Herdr App 版本 | `{info['app_version']}` |
| herdr-core 版本 | `{info['core_version']}`（协议 generation `{info['core_generation']}`） |
| App 核心兼容下限 / 协议 | `core_min >= {info['core_min']}`，App generation `{info['app_generation']}` |
| 所需最低 glibc | `{glibc_text}` |
| App 必需 RPC 方法校验 | {info['uses_count']} 个方法已纳入 schema 校验 |

**为什么额外打包了 herdr-core**：上游 Herdr App 压缩包本身不包含 `herdr-core`（官方构建脚本标注 `no core inside`），只带 App 在内网首次安装会缺核心运行时。本包额外捆绑了协议兼容的 herdr-core，确保内网全新安装即可离线运行。

**Core 选取依据**：{info['core_reason']}

### Artifact 内容
- `packages/`：官方原版 Herdr App 与 herdr-core 离线资源压缩包（已按官方 `sha256` 校验）
- 安装脚本：Linux 为 `install.sh`，Windows 为 `install.ps1` + 双击友好的 `install.cmd`
- 卸载脚本：Linux `uninstall.sh`；Windows 自动注册“设置 → 应用”卸载项（`uninstall.ps1`）
- 文档与溯源：`README.md`（中文安装/升级/卸载指南）、`manifest.json`、`workflow-params.json`、`SHA256SUMS`

### 安装后升级行为
在已安装旧版 Herdr 的内网机器上，解压新版离线包再次运行安装脚本即可**自动升级**：App 原地替换目录并保留配置；herdr-core 通过官方 `update --from` 无损切换并**保持正在运行的终端不中断**；相同版本重复执行不重启后台服务，默认不会把更新版本降级（除非显式加 `--force` / `-Force`）。本离线包须在对应平台原生 Runner 上通过完整 E2E（升级保留终端、幂等、防降级、篡改拦截、卸载保留核心）后才会作为正式 Artifact 发布（验证详情见 E2E job 的 Summary）。
"""
