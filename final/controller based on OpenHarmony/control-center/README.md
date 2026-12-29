# OpenHarmony 控制中心 Gateway

这个目录可以单独复制到网关主机运行。运行环境为 Node.js 20 或更高版本，无需安装 npm 依赖；可选的协议库 Driver 需要 Python。网关在原有设备模型、MQTT 主题和 WebSocket v1 协议基础上，已包含管理员/普通用户/访客三种角色、成员管理、设备与自动化 ACL、局域网网关与协议库 Driver 接入、动态能力与设置、家庭看板与告警、本地面板、审计、网关侧持久化与在线升级。

## 主要功能

- **角色与权限**：`admin` / `member` / `guest`；管理员可创建成员、分配角色、禁用、重置密码，设置设备对普通用户的可见性与可控制能力（ACL），并给访客临时开关授权（`guest.*`，重启后失效）。
- **设备与网关管理**：`device.add` / `device.rename` / `device.remove`、`gateway.drivers` / `gateway.list` / `gateway.add` / `gateway.remove` / `gateway.refresh` / `gateway.devices` / `gateway.selectDevices`；可通过 `--lan http://host:port` 接入局域网模拟网关（`npm run sim:lan`），通过 `--gree <IP>` 接入格力协议库网关（`npm run sim:gree`）。
- **自动化与场景**：`automation.list/save/remove/toggle/acl.set/run`、`scene.save/remove/run/retry/undo`、`sleep.set`；支持每天定时/状态触发、动作列表、冲突检测、普通用户 ACL、断网期间待执行动作恢复与睡眠倒计时。
- **看板与审计**：`home.summary` / `home.limits`、`audit.list` / `audit.export`；记录设备在线率、温湿度历史、告警恢复与场景执行记录，审计日志加密落盘、按权限查询导出。
- **持久化**：成员、角色、ACL、设备改名、自动化、场景、网关配置与告警/执行记录写入 `--data-dir`（默认 `.runtime`）下的 `gateway-state.json`；`--no-persist` 可关闭。
- **安全**：X25519 协商 + AES-256-GCM 信封 + 防重放；TLS（`wss://`）；密钥库与数据加密保存在数据目录；MQTT 支持 TLS 与账号鉴权。
- **运维**：`--panel-port` 启动仅监听 `127.0.0.1` 的本地面板；`ops.selfCheck` 自检；`ops.upgrade.*` 配合签名升级包实现网关在线升级与失败回退。

## 同一局域网内演示

在网关主机进入本目录，设置至少 12 字符的管理员口令和密钥库口令，两者使用不同的值。可以在 Windows PowerShell 中启动：

```powershell
$env:GATEWAY_ADMIN_PASSWORD = '<管理员口令>'
$env:GATEWAY_KEYSTORE_PASSPHRASE = '<密钥库口令>'
node gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

Linux 上使用相同的参数：

```bash
export GATEWAY_ADMIN_PASSWORD='<管理员口令>'
export GATEWAY_KEYSTORE_PASSPHRASE='<密钥库口令>'
node gateway/main.mjs --host 0.0.0.0 --port 8765 --allow-insecure-lan
```

客户端用网关主机的实际 IP 连接，例如 `ws://192.168.1.50:8765`。若系统有入站防火墙，只需在可信局域网内放行配置的 TCP 端口。`--allow-insecure-lan` 适用于可信演示网络，WebSocket 本身在此模式下没有 TLS。默认模拟设备和场景由网关进程运行。

## TLS 部署

把证书和私钥放在网关主机上，沿用上述两个口令环境变量。证书的 SAN 需要包含客户端实际访问的主机名或 IP，客户端需要信任对应 CA。

```bash
node gateway/main.mjs --host 0.0.0.0 --port 8765 \
  --tls-cert /etc/control-center/server.pem \
  --tls-key /etc/control-center/server.key \
  --data-dir /var/lib/control-center
```

客户端使用 `wss://gateway.example.net:8765`。密钥库、网关状态和审计日志保存在数据目录，重启沿用相同的数据目录和口令，运行进程需要有该目录的写权限。

## 可选：协议库 Driver（Python）

协议库 Driver 通过一个薄的 Python protocol-host 复用厂商协议库，默认提供格力 `greeclimate` 与内置 `mock` 两种接入。Node 本身仍然零依赖，只有格力协议库需要安装 Python 依赖：

```bash
python -m pip install -r gateway/drivers/python/requirements.txt
node simulator/vendor-gree.mjs     # UDP 7000 格力协议模拟设备
node gateway/main.mjs --gree 127.0.0.1
```

未安装 Python 库时 `mock` 协议网关仍可工作，依赖 `greeclimate` 的用例会自动跳过。可以通过 `GATEWAY_PYTHON` 指定 Python 解释器；网关也会自动尝试 `.runtime/venv` 下的解释器。

## 本地面板

使用 `--panel-port 8780` 启用，仅监听 `127.0.0.1`，可避免把面板暴露到局域网：

```bash
node gateway/main.mjs --panel-port 8780
```

## 接入外部 MQTT

在启动命令后追加 `--mqtt --mqtt-host <Broker 地址> --mqtt-port 1883 --no-sim`。`--no-sim` 会关闭内置演示设备和场景。设备按 `home/discovery/<id>` 宣告，使用 `home/<id>/state`、`home/<id>/availability` 上报，并通过 `home/<id>/set` 和 `home/<id>/ack` 处理控制及回执。[设备与 API 契约](contracts/)

需要加密连接时追加 `--mqtt-tls`，默认端口变为 `8883`；使用私有 CA 时追加 `--mqtt-ca <PEM>`。Broker 要求账号时设置 `MQTT_USERNAME`、`MQTT_PASSWORD`，账号鉴权必须与 `--mqtt-tls` 一起使用。使用 `--broker --mqtt` 可启动仅监听 `127.0.0.1` 的内置演示 Broker（默认端口 `1883`）。外部 Broker 在运行中断开时，MQTT 设备立即标离线，网关会重连并重新订阅。若首次启动时 Broker 不可达，入口报错退出。

## 在线升级

网关支持基于 Ed25519 签名的发布包在线切换，相关 API 为 `ops.upgrade.status` / `ops.upgrade.stage` / `ops.upgrade.apply`。使用 `scripts/run-gateway.mjs` 作为守护入口，并设置：

- `GATEWAY_RELEASE_DIR`：发布包与版本状态目录；
- `GATEWAY_RELEASE_PUBLIC_KEY`：验签公钥 PEM；
- `GATEWAY_RELEASE_URL`：升级包来源；
- `GATEWAY_RELEASE_NUMBER`：当前版本号。

打包命令见 `scripts/pack-gateway-release.mjs`；升级失败时守护进程会回退到上一版本。

## 从客户端主机验证

可用同一份目录里的 `scripts/check.mjs` 联调。设置 `GATEWAY_CLIENT_PASSWORD`，默认用户名是 `admin`，可通过 `GATEWAY_CLIENT_USER` 指定。第一条只登录和读取设备列表。第二条会控制网关内的模拟灯并核对最终上报状态。

```bash
node scripts/check.mjs wss://gateway.example.net:8765 --ca /path/to/ca.pem
node scripts/check.mjs ws://192.168.1.50:8765 --device sim-light-living --value true
```

`--ca` 只用于客户端系统尚未信任的 CA。使用 `http://<网关地址>:<端口>/healthz` 检查 WS 部署，使用 `https://` 检查 WSS 部署。网关就绪返回 `200`，MQTT 连接中断返回 `503`。

HSF SmartHome 在首页的「网关设置」可连接 `ws://` 或 `wss://`，可在同一入口切回本地模拟。非回环地址部署时，默认关闭远程解锁。要启用门禁解锁，另外设置 `GATEWAY_ACCESS_PIN` 为 4–8 位且与演示值不同的数字。[本仓库 App（mobile/）与控制中心联调步骤](../docs/控制中心联调与交付说明.md)

## 参数和测试

`node gateway/main.mjs --help` 列出命令行参数；部分参数可通过环境变量传入，命令行优先。

| 参数 | 环境变量 | 默认值 |
| --- | --- | --- |
| `--host` | `GATEWAY_HOST` | `127.0.0.1` |
| `--port` | `GATEWAY_PORT` | `8765` |
| `--gateway-id` | `GATEWAY_ID` | `gateway-001` |
| `--data-dir` | 无 | `.runtime`（相对于启动目录） |
| `--log` | 无 | `info` |
| `--tls-cert` / `--tls-key` | `GATEWAY_TLS_CERT` / `GATEWAY_TLS_KEY` | 无 |
| `--state` | 无 | `<data-dir>/gateway-state.json` |
| `--no-persist` | 无 | 关闭持久化 |
| `--no-sim` | 无 | 关闭内置仿真设备与场景 |
| `--allow-insecure-lan` | 无 | 关闭（非回环监听必须配置 TLS 或显式开启） |
| `--lan` | 无 | 空（可重复，接入局域网模拟网关） |
| `--gree` | 无 | 空（可重复，按 IP 接入格力协议库网关） |
| `--mqtt` / `--mqtt-host` / `--mqtt-port` | `MQTT_USERNAME` / `MQTT_PASSWORD`（须配合 TLS） | `127.0.0.1` / `1883`（TLS 时 `8883`） |
| `--mqtt-tls` / `--mqtt-ca` | 无 | 关闭 / 系统 CA |
| `--broker` / `--broker-port` | 无 | `1883` |
| `--panel-port` | 无 | 不启用（启用后仅监听 `127.0.0.1`） |

只有回环监听且未设置管理员口令时，才启用参考实现原有的三组演示账号。部署账号默认名为 `admin`，可通过 `GATEWAY_ADMIN_NAME` 指定。

运行 `npm test` 可验证业务能力、角色与权限、局域网网关、协议库 Driver、自动化与断网恢复、看板与审计、持久化、模拟器、本地面板、在线升级、独立进程启动、TLS 配置检查和外部 MQTT 重连（当前 155 项用例：154 项通过，`greeclimate` 未安装时 1 项自动跳过）。
