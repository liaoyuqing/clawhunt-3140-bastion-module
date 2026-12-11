# 授权矩阵与授权规则

本文件是 `modules/bastion` 的授权契约，与 `modules/bastion/policies.tf` 中的
`local.authorization_rules`、`tests/plan_assert.py` 与 `tests/assert_control_payloads.py`
的断言一一对应。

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
| 主机共享密钥 | `main.tf` `alicloud_bastionhost_host_share_key` | 真实资源，只挂 `data_ops` 账户 |
| 文件传输开关、MFA、协议/端口矩阵 | `modules/bastion_controls` `terraform_data.bastion_policy_spec` | apply 时 local-exec 调 OpenAPI；离线断言请求体 |
| 命令审计、录像、保留、月归档 | `modules/bastion_controls` `terraform_data.bastion_audit_spec` | apply 时 local-exec 调 OpenAPI；离线断言请求体 |

## 3. 为什么有一部分是 apply 时 OpenAPI 调用

`aliyun/alicloud` provider 2.3.0 的 bastionhost 资源集合（`terraform providers schema -json`
共 15 个）不包含授权规则（policy）、实例级 MFA、审计配置，具体缺失项：

- 没有 policy 资源，无法用 HCL 设置文件上传/下载开关与 5432 转发规则；
- 没有实例级双因素属性；
- 没有命令审计、会话录像、180 天保留与每月导出任务资源；
- 没有数据库资产资源，PostgreSQL 5432 只能以「主机组 + 转发规则」表达。

因此 `modules/bastion` 导出 `bastion_policy_spec` / `bastion_audit_spec`，
`modules/bastion_controls` 用两个 `terraform_data` 承载它们：apply 时 `local-exec` 调用
`apply_controls.py`，按 spec 渲染 `CreatePolicy` / `AddPolicyRule` /
`ModifyInstanceTwoFactor` / `ModifyInstanceAuditConfig` 请求并签名发送。
`apply_security_controls=false`（默认）只渲染不发请求，控制项是否落地可在离线环境用
`tests/assert_control_payloads.py` 逐字段核验。取舍：

- 安全组、主机组、用户组、授权绑定与共享密钥是真实资源，可被 Terraform 创建与回滚；
- 控制项在 apply 阶段由同一次 run 发送，不再依赖人工后置步骤；
- 未做云端实测（没有客户云账号）在 README 的「验证边界」中明确标注。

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
| 共享密钥不挂只读可达账户 | `share key attached only to data_ops host accounts` | 把共享密钥改挂 app 账户后失败 |
| 请求体字段 | `control-payloads.txt` 的 24 条断言 | 改 spec 后失败 |

## 5. 回滚

授权规则可在 Terraform 中回退到上一提交：

```bash
git revert <commit>
terraform -chdir=envs/dev plan -out=tfplan
terraform -chdir=envs/dev apply tfplan
```

`sg_bastion`、主机组、用户组与授权绑定都是声明式资源，回退后由 Terraform 对齐；
控制项（文件传输、MFA、审计保留）回退后会体现在下一次 plan 的 diff 与断言中；
把 `apply_security_controls` 设回 `false` 只停止发送请求，不会撤销已创建对象，
需要在客户账号内按 `audit-export.md` 同步回退。

## 6. 验证边界

- **本机验证**：`terraform plan` 断言（安全组、绑定矩阵、控制项 spec、输出）、
  控制项请求体断言与 Docker 行为仿真（AC1–AC4）。
- **真实客户云账号**：托管堡垒机实例、主机组/用户组、授权规则、审计与 MFA 设置。
  本交付没有客户云账号，未做云端实测，详见 `README.md` 的「验证边界」。