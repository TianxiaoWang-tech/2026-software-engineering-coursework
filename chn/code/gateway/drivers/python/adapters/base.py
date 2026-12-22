"""Shared contract for protocol-library adapters.

The Python protocol host is deliberately tiny: it only invokes vendor protocol
libraries and maps their results to the central gateway's canonical device model.
It does not contain users, ACL, automation, persistence, or Home Assistant code.
"""

from __future__ import annotations

import inspect
from typing import Any, Callable


class ProtocolError(Exception):
    """Error whose ``reason`` maps to the Node gateway's fail reason."""

    def __init__(self, message: str, *, reason: str = "internal") -> None:
        super().__init__(message)
        self.reason = reason


class ProtocolAdapter:
    """One vendor/protocol library adapter loaded by ``host.py``."""

    driver_id = ""
    protocol = "lan"

    def __init__(self, config: dict[str, Any], log: Callable[[str, str], None]) -> None:
        self.config = config or {}
        self._log = log
        self._emit: Callable[[str, dict[str, Any]], None] | None = None
        self._closing = False
        self.poll_interval: float | None = 30.0

    def bind_emitter(self, emit: Callable[[str, dict[str, Any]], None]) -> None:
        self._emit = emit

    def log(self, level: str, message: str) -> None:
        self._log(level, message)

    def emit_state(self, device_id: str, state: dict[str, Any]) -> None:
        if self._emit is not None and state:
            self._emit("state", {"deviceId": device_id, "state": state})

    def emit_availability(self, device_id: str, online: bool) -> None:
        if self._emit is not None:
            self._emit("availability", {"deviceId": device_id, "online": bool(online)})

    # Lifecycle / protocol operations. Subclasses override what they need.
    async def start(self) -> None:
        return None

    async def discover(self) -> list[dict[str, Any]]:
        raise NotImplementedError

    async def attach(self, device_id: str, device_ref: dict[str, Any] | None) -> dict[str, Any] | None:
        return None

    async def detach(self, device_id: str) -> None:
        return None

    async def get_state(self, device_id: str) -> dict[str, Any] | None:
        raise NotImplementedError

    async def set_capability(self, device_id: str, capability: str, value: Any) -> dict[str, Any] | None:
        raise NotImplementedError

    async def stop(self) -> None:
        self._closing = True


def maybe_await(value: Any) -> Any:
    """Await a value only when the library method is awaitable."""
    if inspect.isawaitable(value):
        return value
    return value
