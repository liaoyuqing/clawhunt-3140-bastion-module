# 会员空间平台 · 堡垒机模块（modules/bastion）

托管堡垒机（Alibaba Cloud Bastionhost）的 Terraform 模块：实例、应用子网、安全组、
主机组与用户组、授权矩阵、会话审计与每月归档。附带可复现的验证脚本与真实运行证据。

## 1. 模块创建什么

| 资源 | 地址 | 说明 |
| --- | --- | --- |
| `alicloud_bastionhost_instance` | `module.bastion.alicloud_bastionhost_instance.bastion` | 部署在应用子网 `vswitch_id`，安全组 `sg_bastion` |
| `alicloud_security_group` | `module.bastion.alicloud_security_group.sg_bastion` | 名称 `<name_prefix>-sg-bastion` |
| `alicloud_security_group_rule` | `...bastion_ingress["<cidr>"]` | 入站仅 `admin_cidrs`、仅 60022/tcp |
| `alicloud_bastionhost_host_group` | `app_hosts` / `data_ops` | 应用节点 / 数据库运维通道 |
| `alicloud_bastionhost_host` + `_attachment` | 每台主机一条 | 主机与主机组绑定 |
| `alicloud_bastionhost_host_account` | 每台主机一个账户 | 协议 SSH |
| `alicloud_bastionhost_user_group` | `ops_admin` / `ops_readonly` | 运维用户组 |
| `alicloud_bastionhost_user` + `_attachment` | `bastion_users` | 用户与用户组绑定 |
| `alicloud_bastionhost_host_group_account_user_group_attachment` | `readonly` / `admin` | 用户组 x 主机组授权绑定 |
| `terraform_data.bastion_policy_spec` | `policies.tf` | 文件传输、MFA、协议/端口矩阵的计划对象 |
| `terraform_data.bastion_audit_spec` | `audit.tf` | 命令审计、录像、180 天保留、月归档的计划对象 |

`envs/dev` 是调用示例：虚构 VPC/vSwitch/许可码与虚构账号口令，只用于 `terraform plan`。

## 2. 目录结构

```text
modules/bastion/     versions.tf variables.tf main.tf policies.tf audit.tf outputs.tf
envs/dev/            main.tf（调用示例 + provider 配置）
docs/                authorization-matrix.md audit-export.md
tests/               plan_assert.py ac1_sg_deny.sh ac2_sftp_deny.sh ac3_audit_check.sh ac4_mfa_deny.sh
tests/negative/      plan_assert 反向 fixture（改坏开关，断言必须变红）
tests/negative_cidr/ 任意来源 CIDR 的反向 fixture（变量校验直接拒绝）
tests/sim/           Docker 行为仿真（sshd + PAM/TOTP + iptables + 会话录像）
evidence/            真实命令输出（text 日志，逐条对应 AC）
```

## 3. 依赖与版本

- Terraform >= 1.5.0（使用 `terraform_data` 与 `optional()` 对象属性）。
- `aliyun/alicloud` provider `~> 2.3`（本交付实测 2.3.0）。
- 行为仿真需要 Docker（Linux 容器）；脚本在 Linux、macOS、Git Bash 下均可运行。
- Python 3.8+（`tests/plan_assert.py` 只用标准库）。

本机 `terraform` 不在 PATH 时，用绝对路径调用，例如 `$HOME/bin/terraform`。

## 4. 运行与测试

### 4.1 plan 与结构化断言（证据链 1）

```bash
cd envs/dev
terraform init -input=false
terraform validate
terraform fmt -check -recursive
terraform plan -input=false -out=tfplan
terraform show -json tfplan > plan.json
python3 ../../tests/plan_assert.py --plan plan.json
```

预期输出：`Plan: 23 to add, 0 to change, 0 to destroy.`，plan_assert 输出 38 条 `PASS`，
以 `Summary: 38 passed, 0 failed` 结束，退出码 0。

`envs/dev` 的 provider 使用虚构凭证且只做 plan，不会访问客户云账号；
真正 apply 前把凭证改为环境变量 `ALICLOUD_ACCESS_KEY` / `ALICLOUD_SECRET_KEY`，
并去掉虚构的 `access_key` / `secret_key`。

### 4.2 反向对照（断言必须变红）

```bash
cd tests/negative
terraform init -input=false && terraform plan -input=false -out=tfplan
terraform show -json tfplan > plan.json
python3 ../plan_assert.py --plan plan.json
# 预期：PLAN 成功，plan_assert 5 条 FAIL，退出码 1

cd ../negative_cidr
terraform init -input=false && terraform plan -input=false
# 预期：变量校验拒绝任意来源 CIDR，退出码 1
```

`tests/negative` 打开只读文件传输、关闭 MFA、把保留期改成 7 天、把 data_ops 加进只读
授权，plan_assert 必须分别报错；`tests/negative_cidr` 把 `admin_cidrs` 改成任意来源，
在 plan 阶段就被变量校验拒绝。

### 4.3 行为仿真（证据链 2）

仿真镜像包含 openssh-server、PAM TOTP（`libpam-google-authenticator`）、iptables、
`expect` 与 `sshpass`；容器内运行真实的 sshd、PAM 与包过滤规则。

```bash
# 首次运行会自动构建镜像 bastion-sim:1.0；离线环境可指定 Debian 镜像源：
export DEBIAN_MIRROR=mirrors.aliyun.com

bash tests/ac1_sg_deny.sh      # 外部网络访问 60022 超时/被拒，admin 网络可连
bash tests/ac2_sftp_deny.sh    # ops_readonly 上传被拒，ops_admin 上传成功
bash tests/ac3_audit_check.sh  # 3 条命令的会话：COMMANDS=3、录像非空
bash tests/ac4_mfa_deny.sh     # 正确 TOTP 成功；错误 TOTP 与未绑定 TOTP 被拒
```

每条脚本打印 `PASS` / `FAIL` 与 `SUMMARY passed=N failed=0`，退出码 0 表示契约成立。

反向对照（把开关改掉，断言必须变红）：

```bash
NEGATIVE=1 bash tests/ac1_sg_deny.sh      # 防火墙放开：外部可连，deny 断言变红
NEGATIVE=1 bash tests/ac2_sftp_deny.sh    # sftp 可写：只读上传成功，deny 断言变红
NEGATIVE=1 bash tests/ac3_audit_check.sh  # 关闭审计：审计列表为空，计数断言变红
NEGATIVE=1 bash tests/ac4_mfa_deny.sh     # 关闭 MFA：无 TOTP 也能登录，deny 断言变红
```

四条反向脚本检测到违规后打印 `NEGATIVE CONTROL OK` 并退出 0；
如果违规没有被检测到，打印 `NEGATIVE CONTROL BROKEN` 并退出 1。

### 4.4 一键复跑

```bash
bash tests/run_all.sh
```

依次执行 fmt/init/validate/plan/plan_assert、两个反向 fixture、四条 AC 仿真与四条反向对照；
任一步失败即退出非 0。需要 `terraform` 在 PATH，或设置 `TF_BIN` 指向 terraform 可执行文件。

## 5. 证据文件（evidence/）

| 文件 | 内容 | 对应 AC |
| --- | --- | --- |
| `terraform-fmt.txt` / `terraform-init.txt` / `terraform-validate.txt` | 真实命令输出与退出码 | 全部 |
| `terraform-plan.txt` | plan 摘要与资源列表 | 全部 |
| `plan-assert.txt` | 38 条断言逐条 PASS | 全部 |
| `plan-assert-negative.txt` | 反向 fixture 的 5 条 FAIL | AC1–AC4 |
| `negative-cidr.txt` | 任意来源 CIDR 被变量校验拒绝 | AC1 |
| `ac1_sg_deny.txt` | 外部/管理网络 `nc` 命令、退出码、iptables 规则 | AC1 |
| `ac2_sftp_deny.txt` | 只读上传 `Permission denied`、管理员上传成功 | AC2 |
| `ac3_audit_check.txt` | 3 条命令会话、`COMMANDS=3`、录像字节数 | AC3 |
| `ac4_mfa_deny.txt` | 正确/错误 TOTP、未绑定 TOTP 的登录结果 | AC4 |
| `ac*-negative-control.txt` | 四个反向开关的变红证据 | AC1–AC4 |

所有证据都是本机真实命令输出（text），不是截图；正文逐条给出同值文本日志路径。

## 6. 验证边界（重要）

- **本机仿真环境**：AC1–AC4 的行为证据来自 `tests/sim` 的 Docker 沙箱。它在容器内运行
  真实 sshd、PAM/TOTP、iptables 与 `script(1)` 录像，但**不是**客户云账号里的托管堡垒机。
- **Terraform 期望态**：`terraform validate` 与 `terraform plan` 的断言（安全组、主机组、
  用户组、授权绑定、文件传输/MFA/审计计划对象）是本机真实执行结果。
- **真实客户云账号**：托管堡垒机实例、授权规则、MFA、审计保留与 `ossutil` 导出均需在
  客户账号执行；本交付没有客户云账号，**未做云端实测**，正文与证据中已逐条标注。

## 7. provider 2.3.x 的能力缺口与 apply 后步骤

`aliyun/alicloud` 2.3.x 没有 bastionhost 授权规则（policy）、实例级 MFA、审计保留/导出、
数据库资产资源。模块的处理方式：

- 安全组、主机组、用户组、主机与用户绑定、用户组 x 主机组授权绑定用真实资源落地；
- 文件传输开关、MFA、协议/端口矩阵、审计保留与月归档用 `terraform_data` 计划对象承载，
  由 `tests/plan_assert.py` 断言期望态；
- apply 之后按 `docs/authorization-matrix.md` 与 `docs/audit-export.md` 在客户账号内完成
  对应配置，并再次 plan 确认期望态未被改动。

这是本交付已知的、由 provider 能力决定的范围边界，不是遗漏。

## 8. 备选方案：单台加固跳板机（仅文档，本单不实现）

若客户账号不开通托管堡垒机，可用单台加固跳板机替代。**本单不实现该方案**，只记录要点：

- SSH 仅密钥登录：`PasswordAuthentication no`、`PermitRootLogin no`、`AllowUsers` 白名单；
- `fail2ban` 防护暴力破解，`auditd` 记录命令与登录事件；
- 会话录像用 `script` 或 `tlog`，日志外送到独立存储并设置保留期；
- 加固基线（内核参数、补丁、最小化安装）与版本升级由运维流程保证；
- 需要自行实现双因素（PAM + TOTP）、授权矩阵与审计导出，工作量与风险都高于托管堡垒机。

## 9. 回滚与安全注意事项

- 授权规则与安全组可在 Terraform 中回退到上一提交后 apply；计划的文件传输/MFA/审计设置
  需要同步回退到客户账号。
- **实例释放前必须先导出审计记录**，顺序与核验步骤见 `docs/audit-export.md`。
- 不要把真实凭证、客户名称或个人信息写进本仓库；示例中的 ID、CIDR 与口令均为虚构测试数据。
- `host_account_password` 与 `bastion_users[].password` 是敏感变量，生产环境请从密钥管理
  服务注入，不要提交到版本库。