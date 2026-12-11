# 授权矩阵与授权规则

本文件是 `modules/bastion` 的授权契约，与 `modules/bastion/policies.tf` 中的
`local.authorization_rules`、`tests/plan_assert.py` 的断言一一对应。

## 1. 矩阵表

| 用户组 | 主机组 | 协议 / 端口 | 文件上传 | 文件下载 | 说明 |
| --- | --- | --- | --- | --- | --- |
| ops_readonly | app_hosts | SSH / 22 | 禁止 | 禁止 | 只读运维：仅应用节点，双向文件传输关闭 |
| ops_readonly | data_ops | 未授权 | 未授权 | 未授权 | 矩阵与 Terraform 绑定都不包含该组合 |
| ops_admin | app_hosts | SSH / 22 | 允许 | 允许 | 应用节点日常运维 |
| ops_admin | data_ops | PostgreSQL / 5432 | 不适用 | 不适用 | 经堡垒机转发访问数据库运维通道 |

补充约束：

- 所有运维用户登录必须完成双因素认证（实例级 `require_mfa = true`）。
- 外部访问只放行 `admin_cidrs`，安全组 `sg_bastion` 入站仅该集合、端口 60022。
- 授权规则的优先级从小到大排列：只读规则优先级低于管理员规则，管理员 5432 转发规则
  优先于默认拒绝。

## 2. Terraform 中的落地方式

| 契约项 | 落地位置 | 类型 |
| --- | --- | --- |
| `sg_bastion` 入站仅 `admin_cidrs` | `policies.tf` `alicloud_security_group_rule.bastion_ingress` | 真实资源 |
| 主机组 `app_hosts` / `data_ops` | `main.tf` `alicloud_bastionhost_host_group` | 真实资源 |
| 用户组 `ops_admin` / `ops_readonly` | `main.tf` `alicloud_bastionhost_user_group` | 真实资源 |
| 主机与主机组绑定 | `main.tf` `alicloud_bastionhost_host_attachment` | 真实资源 |
| 用户与用户组绑定 | `main.tf` `alicloud_bastionhost_user_attachment` | 真实资源 |
| 用户组 x 主机组 x 主机账户授权 | `main.tf` `alicloud_bastionhost_host_group_account_user_group_attachment` | 真实资源 |
| 文件传输开关、MFA、协议/端口矩阵 | `policies.tf` `local.policy_spec` + `terraform_data.bastion_policy_spec` | 计划对象，`plan_assert.py` 断言 |

## 3. 为什么有一部分是「计划对象」而不是资源

`aliyun/alicloud` provider 2.3.x 的 bastionhost 资源集合不包含授权规则（policy）、
实例级 MFA、审计保留与导出任务，具体缺失项：

- 没有 policy 资源，无法用 HCL 设置 `FileTransfer` / `FileUpload` / `FileDownload` 与 5432 转发规则；
- 没有实例级 `RequireMfa` 属性；
- 没有命令审计、会话录像、180 天保留与每月导出任务资源；
- 没有数据库资产资源，PostgreSQL 5432 只能以「主机组 + 转发规则」表达。

因此模块用两个 `terraform_data` 计划对象承载这些设置的**期望态**，由
`tests/plan_assert.py` 在 `terraform plan` 阶段逐项断言；apply 之后按
[`audit-export.md`](./audit-export.md) 在客户账号内完成对应配置。这样处理的取舍：

- 安全组、主机组、用户组与授权绑定是真实资源，可被 Terraform 创建与回滚；
- 文件传输、MFA、审计保留是计划对象，变更会出现在 plan 里并触发断言；
- 未做云端实测的部分在 README 的「验证边界」中明确标注。

## 4. 断言与反向对照映射

| 契约项 | plan_assert 断言 | 反向 fixture 结果 |
| --- | --- | --- |
| 入站 CIDR 等于 admin_cidrs | `ingress CIDRs equal admin_cidrs` | `tests/negative_cidr` 直接被变量校验拒绝 |
| 无任意来源入站 | `no wildcard ingress CIDR` | 同上 |
| 堡垒机端口 | `ingress port/policy/protocol correct` | 改端口即失败 |
| 只读仅应用节点 | `ops_readonly bound only to allowed host groups` | `tests/negative` 追加 data_ops 后失败 |
| 只读禁止文件传输 | `ops_readonly file transfer disabled on app_hosts` | `tests/negative` 打开开关后失败 |
| MFA 强制 | `policy spec requires MFA` | `tests/negative` 置 false 后失败 |
| 审计保留 180 天 | `audit retention >= 180 days` | `tests/negative` 改 7 天后失败 |
| 月归档到 backups/audit/ | `audit archive bucket/prefix/schedule` | 改动任一字段即失败 |

## 5. 回滚

授权规则可在 Terraform 中回退到上一提交：

```bash
git revert <commit>
terraform -chdir=envs/dev plan -out=tfplan
terraform -chdir=envs/dev apply tfplan
```

`sg_bastion`、主机组、用户组与授权绑定都是声明式资源，回退后由 Terraform 对齐；
计划对象（文件传输、MFA、审计保留）回退后会体现在下一次 plan 的 diff 与断言中，
需要在客户账号内按 `audit-export.md` 同步设置。

## 6. 验证边界

- **本机验证**：`terraform plan` 断言（安全组、绑定矩阵、计划对象、输出）与
  Docker 行为仿真（AC1–AC4）。
- **真实客户云账号**：托管堡垒机实例、主机组/用户组、授权规则、审计与 MFA 设置。
  本交付没有客户云账号，未做云端实测，详见 `README.md` 的「验证边界」。