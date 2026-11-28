"""Async WebSocket JSON-RPC 2.0 client for Pixelorama AgentBridge."""

from __future__ import annotations

import asyncio
import json
import os
from typing import Any

import websockets


DEFAULT_WS_URL = os.environ.get("PIXELORAMA_WS_URL", "ws://127.0.0.1:18765")


class PixeloramaBridgeError(RuntimeError):
    """Raised when Pixelorama AgentBridge returns a JSON-RPC error."""

    def __init__(self, code: int, message: str) -> None:
        self.code = code
        super().__init__(f"Pixelorama RPC error ({code}): {message}")


class PixeloramaBridgeClient:
    """Lightweight JSON-RPC 2.0 client over WebSocket to Pixelorama's AgentBridge."""

    def __init__(self, url: str = DEFAULT_WS_URL, timeout: float = 30.0) -> None:
        self.url = url
        self.timeout = timeout
        self._req_id = 0
        self._lock = asyncio.Lock()

    async def call(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        async with self._lock:
            self._req_id += 1
            req_id = self._req_id

        payload = {
            "jsonrpc": "2.0",
            "id": req_id,
            "method": method,
            "params": params or {},
        }

        async with websockets.connect(
            self.url,
            max_size=32 * 1024 * 1024,
            open_timeout=self.timeout,
        ) as ws:
            await ws.send(json.dumps(payload))
            raw = await asyncio.wait_for(ws.recv(), timeout=self.timeout)

        data = json.loads(raw)
        if "error" in data and data["error"] is not None:
            err = data["error"]
            raise PixeloramaBridgeError(
                int(err.get("code", -32000)),
                str(err.get("message", "Unknown error")),
            )
        return data.get("result", {})
