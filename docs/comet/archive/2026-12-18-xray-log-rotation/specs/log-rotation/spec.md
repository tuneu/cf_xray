# 日志轮转（log-rotation）

`cfxray.sh` 管理的 Xray 服务将访问日志与错误日志写入 `${XRAY_LOG_DIR}/access.log` 和 `${XRAY_LOG_DIR}/error.log`（默认 `/var/log/xray`）。本能力为这两份日志提供自动轮转，防止日志无限增长占满磁盘，并在卸载时清理脚本自己创建的轮转配置。

## 要求：安装与更新时自动配置轮转

脚本在以下时机确保日志轮转配置存在且有效：

- `install` 成功安装或更新 Xray 后（官方安装脚本路径与直链安装回退路径均覆盖）；
- `update-xray` 更新 Xray 后；
- 任何重建 Xray 配置的操作（`add`、`modify`、`delete`、`delete-all`）完成后。

脚本检查 `logrotate` 命令是否存在，不存在时通过系统包管理器安装 `logrotate`。写入受管配置 `/etc/logrotate.d/xray`（权限 `0644`，属主 `root:root`），内容以 `# Managed by cfxray.sh` 开头，包含一个日志块：

- 路径为 `${XRAY_LOG_DIR}/*.log`（使用实际生效的日志目录，而不是固定 `/var/log/xray`）；
- 指令包含 `daily`、`missingok`、`rotate 7`、`compress`、`delaycompress`、`notifempty`、`copytruncate`。

不修改 Xray `config.json` 中 `log.access`、`log.error` 与 `loglevel` 的值，`access.log` 与 `error.log` 均保留并参与轮转。

### 场景：安装后生成受管配置

- Given 系统已安装或更新 Xray，`XRAY_LOG_DIR=/var/log/xray`
- When 脚本执行安装、更新或重建配置流程
- Then `/etc/logrotate.d/xray` 存在、权限为 `0644`、内容包含受管标记与上述全部指令，作用路径为 `/var/log/xray/*.log`
- 验收：A1

### 场景：配置可被 logrotate 解析并完成轮转

- Given 脚本已生成 `/etc/logrotate.d/xray`，日志目录中存在 `access.log` 与 `error.log`
- When 使用 `logrotate -d` 检查配置并执行一次强制轮转
- Then `logrotate -d` 无错误退出；旧日志被压缩为 `.gz` 文件，活跃日志被截断，保留的轮转文件不超过 7 份
- 验收：A2

### 场景：自定义日志目录

- Given `CXN_XRAY_LOG_DIR` 指向非默认目录
- When 脚本执行安装、更新或重建配置流程
- Then 受管轮转配置的作用路径为该自定义目录下的 `*.log`，不包含固定的 `/var/log/xray/*.log`
- 验收：A5

## 要求：确保定时调度

脚本在写入受管配置后确保定时任务处于启用状态：

- 若系统存在 `logrotate.timer` 单元，则执行 `systemctl enable --now logrotate.timer`（已启用/运行时不报错）；
- 若系统不存在 `logrotate.timer`，则创建本脚本专用单元 `/etc/systemd/system/cfxray-logrotate.service` 与 `/etc/systemd/system/cfxray-logrotate.timer`，服务执行 `/usr/sbin/logrotate /etc/logrotate.d/xray`，定时器每日运行（`OnCalendar=*-*-* 00:00:00`，`Persistent=true`），并执行 `systemctl daemon-reload` 与 `systemctl enable --now cfxray-logrotate.timer`。

### 场景：系统 timer 可用

- Given 系统存在 `logrotate.timer`
- When 脚本确保日志轮转配置
- Then 脚本启用并启动 `logrotate.timer`，不额外创建 `cfxray-logrotate.timer`
- 验收：A3

### 场景：系统 timer 不可用

- Given 系统不存在 `logrotate.timer`
- When 脚本确保日志轮转配置
- Then 脚本创建 `cfxray-logrotate.service` 与 `cfxray-logrotate.timer` 并启用、启动该 timer
- 验收：A3

## 要求：幂等与已有配置保护

重复执行安装、更新或重建配置时，受管配置与定时器保持单一有效版本，不重复追加条目、不产生重复 systemd 单元，命令成功。

若 `/etc/logrotate.d/xray` 已存在且不包含 `# Managed by cfxray.sh` 标记，脚本先将其复制为 `/etc/logrotate.d/xray.bak.<YYYYmmddHHMMSS>`（同一秒内重复执行时追加序号避免覆盖），再写入受管配置。

### 场景：重复执行保持幂等

- Given 受管配置与定时器已存在
- When 再次执行安装、更新或重建配置
- Then 配置中仅有一个受管日志块，定时器未被重复创建或报错，命令退出码为 0
- 验收：A4

### 场景：备份非受管既有配置

- Given `/etc/logrotate.d/xray` 存在且内容不含受管标记
- When 脚本确保日志轮转配置
- Then 原内容被保存到同目录的 `xray.bak.<时间戳>` 文件，随后 `/etc/logrotate.d/xray` 更新为受管配置
- 验收：A6

## 要求：卸载清理

`uninstall` 成功移除 Xray 后：

- 若 `/etc/logrotate.d/xray` 包含受管标记，则删除该文件；不含受管标记的自定义配置保留；
- 若 `cfxray-logrotate.timer` / `cfxray-logrotate.service` 由本脚本创建，则停止并禁用 timer、删除两个单元文件并执行 `systemctl daemon-reload`；不停止或删除系统自带的 `logrotate.timer`；
- 不删除 `${XRAY_LOG_DIR}` 目录及其中的日志文件。

### 场景：卸载清理受管配置但保留日志

- Given 脚本已创建受管配置与专用 timer，日志目录中存在日志文件
- When 执行卸载流程并成功移除 Xray
- Then 受管 `/etc/logrotate.d/xray` 与 `cfxray-logrotate.*` 单元被删除，`${XRAY_LOG_DIR}` 与日志文件仍保留
- 验收：A7

### 场景：卸载保留非受管配置

- Given `/etc/logrotate.d/xray` 存在但不含受管标记
- When 执行卸载流程
- Then 该自定义配置文件保留，不被删除
- 验收：A7

## 非目标

- 不关闭或修改 Xray 的 `access` / `error` 日志开关与级别。
- 不实现日志脱敏、远程转发、日志分析或手动清理历史日志的命令。
- 不改变节点、链接、证书与 WARP 分流行为。
