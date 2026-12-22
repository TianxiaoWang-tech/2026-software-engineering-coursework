#!/usr/bin/env python3
"""Thin Python protocol-library host for the Node central gateway.

This process is NOT Home Assistant.  It imports only vendor protocol libraries
through small adapters in ``adapters/`` and speaks newline-delimited JSON-RPC
with the Node driver over stdin/stdout.

Protocol (one JSON object per line):
  Node -> host: {"id": 1, "method": "initialize", "params": {...}}
  host -> Node: {"type": "response", "id": 1, "ok": true, "result": {...}}
              or {"type": "response", "id": 1, "ok": false, "error": {...}}
  host -> Node: {"type": "event", "event": "state", "data": {...}}
              {"type": "log", "level": "info", "message": "..."}
"""

from __future__ import annotations

import argparse
import asyncio
import importlib
import json
import sys
from typing import Any

from adapters.base import ProtocolAdapter, ProtocolError


class ProtocolHost:
    def __init__(self, driver_id: str | None = None) -> None:
        self.driver_argument = driver_id
        self.adapter: ProtocolAdapter | None = None
        self.descriptors: dict[str, dict[str, Any]] = {}
        self.attached: set[str] = set()
        self.closing = False
        self._adapter_lock = asyncio.Lock()
        self._poll_task: asyncio.Task | None = None
        self._stdout_lock = asyncio.Lock()

    # --------------------------------------------------------------- output
    async def write(self, obj: dict[str, Any]) -> None:
        line = json.dumps(obj, ensure_ascii=False, separators=(",", ":"))
        async with self._stdout_lock:
            sys.stdout.write(line + "\n")
            sys.stdout.flush()

    def emit_event(self, event: str, data: dict[str, Any]) -> None:
        if self.closing:
            return
        # Called from adapter callbacks (same event loop thread).
        asyncio.get_running_loop().create_task(self.write({"type": "event", "event": event, "data": data}))

    def emit_log(self, level: str, message: str) -> None:
        if self.closing:
            return
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            return
        loop.create_task(self.write({"type": "log", "level": level, "message": message}))

    # -------------------------------------------------------------- adapter
    def _create_adapter(self, driver_id: str, config: dict[str, Any]) -> ProtocolAdapter:
        module_name = driver_id.replace("-", "_")
        try:
            module = importlib.import_module(f"adapters.{module_name}")
        except ImportError as exc:
            raise ProtocolError(f"协议适配器不存在: {driver_id} ({exc})", reason="unsupported") from exc
        factory = getattr(module, "create_adapter", None)
        if factory is None:
            raise ProtocolError(f"协议适配器缺少 create_adapter: {driver_id}", reason="internal")
        return factory(config, self.emit_log)

    async def initialize(self, params: dict[str, Any]) -> dict[str, Any]:
        driver_id = str(params.get("driver") or self.driver_argument or "")
        if not driver_id:
            raise ProtocolError("initialize 缺少 driver", reason="unsupported")
        config = params.get("config") or {}
        if not isinstance(config, dict):
            raise ProtocolError("driver config 必须是对象", reason="unsupported")
        adapter = self._create_adapter(driver_id, config)
        adapter.bind_emitter(self.emit_event)
        await adapter.start()
        self.adapter = adapter
        if adapter.poll_interval and adapter.poll_interval > 0:
            self._poll_task = asyncio.create_task(self._poll_loop(adapter.poll_interval))
        return {"driver": driver_id}

    async def _poll_loop(self, interval: float) -> None:
        while not self.closing:
            try:
                await asyncio.sleep(interval)
            except asyncio.CancelledError:
                break
            if self.closing or self.adapter is None:
                break
            for device_id in list(self.attached):
                if self.closing:
                    break
                try:
                    async with self._adapter_lock:
                        state = await self.adapter.get_state(device_id)
                    if state:
                        self.emit_event("state", {"deviceId": device_id, "state": state})
                        self.emit_event("availability", {"deviceId": device_id, "online": True})
                except asyncio.CancelledError:
                    raise
                except Exception as exc:
                    reason = getattr(exc, "reason", "internal")
                    self.emit_log("warn", f"poll {device_id} failed ({reason}): {exc}")
                    self.emit_event("availability", {"deviceId": device_id, "online": False})

    # ------------------------------------------------------------- requests
    async def handle(self, request: dict[str, Any]) -> Any:
        method = request.get("method")
        params = request.get("params") or {}
        if method == "initialize":
            return await self.initialize(params)
        if self.adapter is None:
            raise ProtocolError("协议进程尚未 initialize", reason="internal")

        if method == "discover":
            async with self._adapter_lock:
                devices = await self.adapter.discover()
            for device in devices:
                if isinstance(device, dict) and device.get("id"):
                    self.descriptors[str(device["id"])] = device
            return {"devices": devices}

        if method == "attach":
            device_id = str(params.get("deviceId") or "")
            if not device_id:
                raise ProtocolError("attach 缺少 deviceId", reason="unsupported")
            ref = params.get("vendorRef")
            if not isinstance(ref, dict):
                ref = (self.descriptors.get(device_id) or {}).get("vendorRef")
            async with self._adapter_lock:
                state = await self.adapter.attach(device_id, ref)
            self.attached.add(device_id)
            return {"state": state, "online": True}

        if method == "detach":
            device_id = str(params.get("deviceId") or "")
            self.attached.discard(device_id)
            async with self._adapter_lock:
                await self.adapter.detach(device_id)
            return {}

        if method == "refreshState":
            device_id = str(params.get("deviceId") or "")
            try:
                async with self._adapter_lock:
                    state = await self.adapter.get_state(device_id)
            except Exception:
                self.emit_event("availability", {"deviceId": device_id, "online": False})
                raise
            return {"state": state, "online": True}

        if method == "set":
            device_id = str(params.get("deviceId") or "")
            capability = str(params.get("capability") or "")
            value = params.get("value")
            try:
                async with self._adapter_lock:
                    state = await self.adapter.set_capability(device_id, capability, value)
            except Exception as exc:
                if getattr(exc, "reason", "internal") in ("offline", "timeout"):
                    self.emit_event("availability", {"deviceId": device_id, "online": False})
                raise
            if state:
                self.emit_event("state", {"deviceId": device_id, "state": state})
            self.emit_event("availability", {"deviceId": device_id, "online": True})
            return {"ok": True, "state": state}

        if method == "shutdown":
            self.closing = True
            return {}

        raise ProtocolError(f"未知方法: {method}", reason="unsupported")

    async def shutdown(self) -> None:
        self.closing = True
        if self._poll_task is not None:
            self._poll_task.cancel()
            try:
                await self._poll_task
            except (asyncio.CancelledError, Exception):
                pass
            self._poll_task = None
        if self.adapter is not None:
            try:
                async with self._adapter_lock:
                    await self.adapter.stop()
            except Exception as exc:
                self.emit_log("warn", f"adapter stop failed: {exc}")
            self.adapter = None


async def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--driver", default=None)
    args = parser.parse_args()
    try:
        sys.stdin.reconfigure(encoding="utf-8")
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass

    host = ProtocolHost(args.driver)

    async def read_line() -> str:
        return await asyncio.to_thread(sys.stdin.readline)

    try:
        while not host.closing:
            line = await read_line()
            if not line:
                break
            line = line.strip()
            if not line:
                continue
            try:
                request = json.loads(line)
            except json.JSONDecodeError as exc:
                await host.write({
                    "type": "log",
                    "level": "warn",
                    "message": f"invalid JSON request: {exc}",
                })
                continue
            request_id = request.get("id")
            try:
                result = await host.handle(request)
                await host.write({"type": "response", "id": request_id, "ok": True, "result": result})
            except Exception as exc:
                reason = getattr(exc, "reason", "internal")
                await host.write({
                    "type": "response",
                    "id": request_id,
                    "ok": False,
                    "error": {"message": str(exc) or "协议适配器失败", "reason": reason},
                })
    finally:
        await host.shutdown()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(asyncio.run(main()))
    except KeyboardInterrupt:
        sys.exit(0)
