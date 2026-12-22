# Windows 一键启动

## 启动

双击：

```text
start-all.bat
```

或在 PowerShell 中：

```powershell
.\start-all.ps1
```

脚本会：

1. 找到 Node.js（优先使用 DevEco Studio 自带 Node，也支持 PATH / `NODE_EXE`）；
2. 启动局域网模拟网关（默认 `9100` 端口，4 台设备）；
3. 启动独立灯光设备（默认 `9101` 端口，单设备模式）；
4. 等待两个模拟器就绪；
5. 启动中心网关（默认 `8765` 端口），自动接入模拟网关 + 独立灯光；
6. 打印调试网页、网关地址和账号；
7. 自动打开模拟网关调试网页。

总共 5 台设备：网关下的智能灯、空调、温湿度、门锁，以及一个不在网关下的独立书房灯。

## 默认账号

```text
admin  / admin12345   管理员
member / member12345  普通用户
```

## App 连接

```text
网关地址：电脑局域网 IP
端口：8765
```

管理员登录后，设备管理页应该已经自动出现 5 台设备：网关下 4 台 + 独立书房灯 1 台。

如果没有，点击“添加网关”，填写：

```text
http://127.0.0.1:9100
```

独立灯光如果要手动添加，使用“添加设备”模式：

```text
http://127.0.0.1:9101
```

## 协议库设备（可选）

中心网关可以在管理员 App 中按“接入方式”添加厂商协议设备，Python 协议进程由 Node 网关按需启动，不运行 HA Core：

- “演示协议（无需硬件）”：需要本机有 Python 3.10+，无需安装第三方包，可直接验证协议库 → 中心网关 → App 全链路；
- “格力空调（greeclimate）”：推荐在项目本地 venv 安装开源协议库（`resolvePython` 会自动优先使用 `.runtime/venv`）：

```powershell
python -m venv .runtime\venv
.\.runtime\venv\Scripts\python.exe -m pip install -r gateway\drivers\python\requirements.txt
```

管理中心网关会按需启动 Python protocol-host；也可用环境变量 `GATEWAY_PYTHON` 指定解释器。

### 模拟格力设备网关联调

`simulator/vendor-gree.mjs` 基于 `greeclimate==4.3.6` 自带的 `gree_emulator`，用真实格力局域网协议帧（UDP 7000，AES-GCM/ECB 加密）模拟 2 台格力空调：

```powershell
node simulator\vendor-gree.mjs
# 或 npm run sim:gree
```

默认读取 `simulator/vendor-gree.config.json`，输出两台模拟设备：`客厅格力空调`、`主卧格力空调`。

管理员 App：`+ 添加` → 选择“格力空调（greeclimate）” → 配置中填写设备 IP `127.0.0.1`（发现等待 1.5 秒、状态超时 3 秒、绑定超时可按需调整）→ 接入 → 设备选择中可只勾选一台 → 在空调页控制开关/模式/温度/风速/摆风。

自动化验证（需已安装 `.runtime\venv` 依赖）：

```powershell
node --test tests/gree-emulator.test.mjs
```

## 停止

双击 `stop-all.bat`，或：

```powershell
.\stop-all.ps1
```

## 重置数据

网关持久化文件在：

```text
.runtime/gateway-state.json
```

需要恢复默认成员/ACL/网关配置时：

```powershell
.\start-all.ps1 -ResetState
```

## 端口冲突

```powershell
.\start-all.ps1 -SimPort 9200 -GatewayPort 8866
```

如果改端口，App 连接端口也要改成对应的网关端口。
