# Clean Workflow Run History（清理 Actions 运行历史）

`Clean Workflow Run History`（`.github/workflows/cleanup-run-history.yml`）按规则清理本仓库的 GitHub Actions 运行历史（删除整条 run，含日志与 Artifact），避免历史记录与存储无限增长。

## 使用方法

1. 进入 **Actions** → **Clean Workflow Run History** → **Run workflow**。
2. 选择清理依据与保留范围，保持默认的预演模式（`dry_run=true`）运行一次，确认 Summary 中列出的待删记录符合预期。
3. 再次运行并将 `dry_run` 设为 `false`，真正执行删除。

## 触发参数（Inputs）

| 参数 | 必填 | 取值 | 默认值 | 说明 |
|---|---|---|---|---|
| `clean_by` | 是 | `num` / `date` | `num` | 清理依据：按保留条数或按保留天数 |
| `keep_count` | 否 | 正整数 | `10` | `clean_by=num` 时保留最近 N 条运行记录（全部工作流合并计数，按创建时间倒序，不含本工作流） |
| `keep_days` | 否 | 正整数 | `30` | `clean_by=date` 时保留最近 N 天内完成（`updated_at`）的记录 |
| `dry_run` | 否 | `true` / `false` | `true` | 预演模式：只打印待删记录，不真正删除 |

## 规则与安全策略

- 永不删除排队/进行中（非 `completed`）的记录。
- 永不删除本工作流自身的运行记录，且本工作流不参与保留计数。
- 删除操作需要 `actions: write` 权限（工作流已声明）。
- 预演模式只输出清单到 Summary，不调用删除接口；正式执行时删除失败的记录会以 warning 列出。