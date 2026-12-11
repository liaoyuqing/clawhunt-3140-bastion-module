# 会话审计、保留期与导出归档

本文件描述命令审计、会话录像、180 天保留、每月导出到 `backups` 桶 `audit/` 前缀，
以及**实例释放前先导出**的取证步骤。

## 1. 审计期望态（spec + apply 时 OpenAPI）

`modules/bastion/audit.tf` 导出 `bastion_audit_spec`；`modules/bastion_controls` 在 apply 时
调用 `ModifyInstanceAuditConfig` 发送同一份 spec；`tests/plan_assert.py` 与
`tests/assert_control_payloads.py` 分别断言 spec 与请求体：

| 设置 | 值 | 断言行 |
| --- | --- | --- |
| 命令审计 | 开启 | `command audit enabled` |
| 会话录像 | 开启 | `session recording enabled` |
| 保留天数 | 180（`audit_retention_days`） | `audit retention >= 180 days` |
| 归档桶 | `backups` | `audit archive bucket` |
| 归档前缀 | `audit/` | `audit archive prefix` |
| 归档周期 | 每月 1 日 02:00（`0 2 1 * *`） | `monthly audit archive schedule` |
| 录像格式 | `asr` | `audit archive format asr` |

保留期必须大于导出周期：180 天远大于 30 天，避免记录在导出前被清理。

## 2. apply 时发送的请求（控制台兜底步骤）

provider 2.3.x 没有审计资源，`modules/bastion_controls` 的 `local-exec` 在 apply 时按 spec
发送 `ModifyInstanceAuditConfig`（`apply_security_controls=true` 时）。如需在控制台补做，
等价步骤与字段如下：

1. 打开实例的**命令审计**与**会话录像**开关（请求字段 `EnableCommandAudit`、
   `EnableSessionRecording`）。
2. 把**审计保留期**设为 180 天（`RetentionDays`），与 `audit_retention_days` 一致。
3. 配置**每月导出**：目标桶 `backups`，前缀 `audit/`，格式 `asr`，周期与
   `0 2 1 * *` 对齐；导出任务使用客户账号内的 RAM 角色，只授予该桶
   `audit/` 前缀的写入权限。
4. 配置**授权规则**：按 `docs/authorization-matrix.md` 的矩阵创建两条规则，
   只读规则关闭文件上传与下载，管理员规则包含 PostgreSQL 5432 转发。
5. 打开**实例级双因素认证**（`RequireMfa`），并要求所有运维用户完成绑定。

完成后重新执行 `terraform plan`：计划对象与输出应无差异，`plan_assert.py` 全绿。

## 3. 每月导出与核验

导出任务运行后，在客户账号内核验：

```bash
# 1) 列出本月归档对象（ossutil 使用客户账号的 RAM 凭证）
ossutil ls oss://backups/audit/ --limited-num 20

# 2) 抽查对象大小与命名（应为 asr 后缀、按月份分目录）
ossutil stat oss://backups/audit/2026-12/s-20261203-0915-7c41.asr

# 3) 下载一份录像做完整性抽查（文件名取自上一步的审计列表）
ossutil cp oss://backups/audit/2026-12/s-20261203-0915-7c41.asr ./sample.asr
```

核验要点：当月对象数大于 0、对象大小非 0、命名含月份与 session id、
与审计列表中的 `CommandCount`、`RecordingUrl` 能对上。

## 4. 实例释放前必须先导出（关键步骤）

`terraform destroy` 会连带删除堡垒机存储中的录像与命令记录，**顺序不能颠倒**：

1. 冻结变更：暂停授权规则与用户变更，记录当前 `git` 提交。
2. 手动触发一次全量导出到 `backups/audit/`，等待任务完成。
3. 核验对象数、抽样下载、记录对象清单（月份、session id、大小、校验值）。
4. 把对象清单与抽查记录归档到交付证据目录，保留至少 180 天。
5. 确认导出成功后才执行 `terraform destroy`。
6. destroy 之后复核 `backups/audit/` 前缀仍可匿名/授权读取（按客户策略）。

导出完成前不得执行 destroy；否则录像随实例释放丢失，无法举证。

## 5. 本机仿真中的对应证据

本交付没有客户云账号，AC3 的行为证据来自 `tests/sim` 的本地 sshd 沙箱：

- 一次 3 条命令的运维会话结束后，`auditctl` 输出 `COMMANDS=3`、录像文件非空；
- 关闭审计开关（`AUDIT_ENABLED=0`）后同一检查变红，证明断言有效；
- 证据文件：`evidence/ac3_audit_check.txt`、`evidence/ac3-negative-control.txt`、
  `evidence/ac3-audit.png`、`docs/checks/ac-states.log`。

云端导出（`ossutil`）与保留期核验需在客户账号执行，本交付未执行，README 已标注。