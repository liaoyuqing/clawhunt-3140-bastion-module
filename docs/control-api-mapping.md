# 控制项 OpenAPI 映射

`modules/bastion_controls` 在 apply 时用 `apply_controls.py` 把三份 spec 渲染成请求并签名
发往 Bastionhost OpenAPI（版本 `2019-12-09`，endpoint `https://bastionhost.aliyuncs.com/`）。
`--mode dry-run`（默认，`apply_security_controls=false`）只写出请求体，不建立连接。

## 1. 请求一览

| 控制项 | OpenAPI Action | 关键参数 | spec 来源 |
| --- | --- | --- | --- |
| 授权规则骨架 | `CreatePolicy` | `InstanceId`、`PolicyName`、`Priority`、`Comment` | `bastion_policy_spec` |
| 每条矩阵规则 | `AddPolicyRule` | `PolicyId`、`RuleName`、`RuleAction`、`HostGroupIds`、`UserGroupIds`、`Protocol`、`PortRange`、`FileUpload`、`FileDownload` | `bastion_policy_spec.rules` |
| 双因素 | `ModifyInstanceTwoFactor` | `InstanceId`、`EnableTwoFactor` | `bastion_policy_spec.require_mfa` |
| 审计配置 | `ModifyInstanceAuditConfig` | `InstanceId`、`EnableCommandAudit`、`EnableSessionRecording`、`RetentionDays`、`ExportBucket`、`ExportPrefix`、`ExportSchedule`、`ExportFormat` | `bastion_audit_spec` |

主机组/用户组名称在 apply 时先通过 `ListHostGroups`、`ListUserGroups` 解析成 ID；
渲染结果中的 `${host_group_*}` / `${user_group_*}` / `${policy_id}` 就是这两个解析步骤与
`CreatePolicy` 返回值要填的位置。

## 2. 复核顺序

1. `terraform plan`：控制项 spec 进入 plan，`plan_assert.py` 40 条断言全绿；
2. `python tests/assert_control_payloads.py --plan envs/dev/plan.json`：24 条请求体断言，
   确认只读规则 `FileUpload=false`、`FileDownload=false`、双因素为 `true`、审计四项设置正确；
3. `python tests/render_dry_run.py --plan envs/dev/plan.json`：用与 provisioner 相同的命令行
   生成 `.bastion-controls/*-requests.json`，可直接对照上表；
4. 首次在客户账号 apply 前，把 `apply_security_controls` 设为 `true`，先在一个测试实例上
   运行，核对响应与审计列表；本交付没有客户云账号，**未执行真实发送**。

## 3. 边界

- 参数名以目标账号的 OpenAPI 版本为准；dry-run 生成的请求体是实际发送内容的同源产物，
  若账号的 API 版本不同，按实际返回调整 `apply_controls.py` 的 `render_*` 函数即可，
  断言会同时覆盖新字段；
- 请求体渲染与 `--apply` 共用同一代码路径，离线断言因此能代表 apply 时的行为；
- 本交付未在云账号验证签名与响应，README 的「验证边界」已标注。
