# 目标

为 `cfxray.sh` 管理的 Xray 增加日志轮转（回收）能力：在安装、更新 Xray 或重建配置时自动确保日志轮转配置与定时任务生效，避免 `/var/log/xray/access.log`、`error.log`（或 `XRAY_LOG_DIR` 指定目录）长期运行无限增长占满磁盘；卸载时按用户选择清理。

## 背景与调研结论

当前 `cfxray.sh` 将 Xray 日志写入 `${XRAY_LOG_DIR}/access.log` 与 `error.log`（`loglevel: "warning"`），仅创建目录/文件并设置权限；脚本内没有 logrotate、systemd timer、cron 或大小上限。调用官方安装脚本时只传 `install -u <user>`，未传 `--logrotate`；直链安装回退路径同样不创建轮转配置；卸载只调用官方 `remove`，不清理日志。

主流项目做法：

- **XTLS/Xray-install（官方）**：`install --logrotate <HH:MM:SS>` 安装 `logrotate` 并写入 `/etc/logrotate.d/xray`（当前上游规则：`daily / missingok / rotate 7 / compress / delaycompress / notifempty / copytruncate`），同时创建并启用 `logrotate@.service`、`logrotate@.timer`。
- **3x-ui**：面板进程内约每 3600 秒轮转/截断 `access.log`，另有持久日志 `3xipl-ap.log`；社区常用自定义 logrotate。
- **sing-box**：默认日志交给 journald 管理（journald 自带容量/保留上限）；写文件时配合 `/etc/logrotate.d/sing-box`（`daily / rotate 7 / compress` + `postrotate` 重载服务）。
- **社区常见 Xray 配置**：`/etc/logrotate.d/xray` 配合 systemd timer，或 `daily / rotate 30 / compress / delaycompress / notifempty / create 0600 <user> <group>`。

参考来源：

- https://github.com/XTLS/Xray-install （`install-release.sh` 的 `--logrotate` 实现）
- https://deepwiki.com/XTLS/Xray-install/3.3-log-management
- https://github.com/XTLS/Xray-core/discussions/2369
- https://github.com/MHSanaei/3x-ui/issues/3247
- https://github.com/XTLS/Xray-core/discussions/3915
- https://deepwiki.com/johnsmith8736/sing-box-deploy/3.2-service-management
- https://deepwiki.com/hiddify/Hiddify-Manager/4.1-xray-and-sing-box

# 用户决定

- Q1：轮转策略采用每日轮转、gzip 压缩旧日志、保留 7 份，超出自动删除。
- Q2：保留 `access.log` 与 `error.log` 并统一轮转，不关闭 access 日志，不改变现有日志路径与 `loglevel`。
- Q3：卸载时删除脚本写入的 logrotate 配置和定时任务，保留 `${XRAY_LOG_DIR}` 目录及日志文件。

# 范围

## 目录结构

### 修改

- `cfxray.sh`：安装/更新/重建配置时确保 `logrotate` 已安装、写入受管的 `/etc/logrotate.d/xray`（按实际 `XRAY_LOG_DIR` 生成）并确保定时器启用；卸载时清理受管配置与脚本创建的定时器。
- `tests/`（本地验证材料，不纳入提交）：补充日志轮转相关验证用例。

### 新建

- `docs/comet/changes/xray-log-rotation/` 下的正式产物：`brief.md`、`specs/log-rotation/spec.md`。

### 明确不建

- 不改动 Xray 节点配置结构、协议参数或 WARP 逻辑。
- 不引入除系统 `logrotate` 外的新运行时依赖。
- 不修改 `README.md` 等非 Comet 项目文档（用户未要求）。

# 非目标

- 不改变节点、链接、证书和 WARP 分流的既有行为。
- 不实现日志内容脱敏、远程日志收集或日志分析功能。
- 不自动删除用户已有的历史日志文件（卸载时也保留日志）。
- 不关闭或改变 Xray 的 `access` / `error` 日志配置与级别。

# 关键决定（实现选择）

- 轮转由脚本自行管理，覆盖官方安装脚本与直链安装回退两条路径，不依赖官方 `--logrotate`（官方配置硬编码 `/var/log/xray`，无法适配 `CXN_XRAY_LOG_DIR`）。
- 受管配置位于 `/etc/logrotate.d/xray`，包含标记注释 `# Managed by cfxray.sh`；若同名文件已存在且不含该标记，先备份为 `<原文件>.bak.<时间戳>` 再写入受管配置。
- 轮转使用 `copytruncate`（与官方当前实现一致），无需重启或重载 Xray。
- 定时调度优先使用系统 `logrotate.timer`（Debian/Ubuntu 的 `logrotate` 包自带）；若不存在，则创建并启用本脚本专用的 systemd timer。

# 验收示例

1. 安装流程（官方安装脚本路径或直链回退路径）成功后，`/etc/logrotate.d/xray` 存在且包含受管标记，规则包含 `daily`、`rotate 7`、`compress`、`delaycompress`、`missingok`、`notifempty`、`copytruncate`，作用路径为 `${XRAY_LOG_DIR}/*.log`；Xray 配置中的 `log.access` 与 `log.error` 路径保持不变。
2. 生成的轮转配置可被 `logrotate -d` 无错误解析；对测试日志执行一次强制轮转后，旧日志被压缩为 `.gz` 且活跃日志被截断，保留的轮转文件不超过 7 份。
3. 脚本确保定时任务处于启用状态：系统存在 `logrotate.timer` 时启用并启动该 timer；系统不存在时创建并启用本脚本专用 timer（`cfxray-logrotate.timer`）。
4. 重复执行安装、更新或重建配置（`update-xray`、`add`、`modify`、`delete` 等）不会产生重复配置条目或重复定时器，命令成功且配置保持单一有效版本。
5. 使用自定义 `CXN_XRAY_LOG_DIR` 时，生成的轮转配置匹配该目录下的 `*.log`，而不是固定 `/var/log/xray/*.log`。
6. 已存在非本脚本生成（无受管标记）的 `/etc/logrotate.d/xray` 时，脚本先将其备份为带时间戳的 `.bak.*` 文件，再写入受管配置。
7. `uninstall` 成功后删除受管 logrotate 配置及脚本创建的 timer/unit；保留 `${XRAY_LOG_DIR}` 目录和日志文件；不含受管标记的自定义配置不被删除。

# Open questions

（无）
