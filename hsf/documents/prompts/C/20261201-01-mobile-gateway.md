---
id: C-20261201-01
owner: C
date: 2026-12-01
requirement: [FR-2.1, FR-4.1, FR-6.3, FR-6.6, FR-7.3]
module: hsf/codes/app/SmartHome
model: Codex (GPT-6)
round: 1
status: adopted
---

## 意图

为 HSF App 接入远端控制中心，保留本地模拟，显示设备真实回执和连接状态。

## 上下文

HSF 使用 `DevicePort` 暴露设备状态和控制入口。远端接入采用 `wlq/codes/control-center/contracts/gateway-api.d.ts` 定义的 WebSocket v1 协议，参考 `d80363f` 中 WTX 客户端的鸿蒙加密实现。

## 提示词原文

> 执行，其它部分你也可以完成，但是要有说明文档

## 输出与人工修改

- **采纳**　网关登录、远端设备适配器、控制和状态回读、重连和门禁 PIN 页面交互。
- **人工修改**　无人工修改记录。

## 证据

- 源码位于 `hsf/codes/app/SmartHome/entry/src/main/ets/`。
- 客户端核心逻辑通过 TypeScript 严格检查和替代运行环境联调。签名 HAP、鸿蒙原生密码库和设备运行需在目标环境验收。
