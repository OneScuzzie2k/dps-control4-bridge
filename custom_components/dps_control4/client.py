"""Async client for the DP-Solutions Control4 Bridge local API."""

from __future__ import annotations

import asyncio
import json
import logging
from collections.abc import Awaitable, Callable
from contextlib import suppress
from typing import Any

from aiohttp import ClientError, ClientSession, ClientTimeout

LOGGER = logging.getLogger(__name__)


class Control4BridgeError(Exception):
    """Base bridge error."""


class Control4BridgeAuthError(Control4BridgeError):
    """Authentication failed."""


class Control4BridgeConnectionError(Control4BridgeError):
    """The bridge could not be reached."""


class Control4BridgeLicenseError(Control4BridgeError):
    """A controller-bound licence is required or was rejected."""


class Control4BridgeUpgradeRequired(Control4BridgeError):
    """The controller driver does not support licence activation."""


EventCallback = Callable[[dict[str, Any]], Awaitable[None] | None]


class Control4BridgeClient:
    """Small, dependency-free aiohttp client used by the integration."""

    def __init__(self, session: ClientSession, host: str, port: int, token: str) -> None:
        self._session = session
        self._base_url = f"http://{host}:{port}/api"
        self._headers = {"Authorization": f"Bearer {token}"}
        self._listeners: set[EventCallback] = set()
        self._event_task: asyncio.Task[None] | None = None
        self._closed = False

    async def _request(
        self, method: str, path: str, payload: dict[str, Any] | None = None
    ) -> Any:
        try:
            async with self._session.request(
                method,
                f"{self._base_url}{path}",
                headers=self._headers,
                json=payload,
                timeout=ClientTimeout(total=10),
            ) as response:
                if response.status in (401, 403):
                    raise Control4BridgeAuthError("Invalid API token")
                if response.status == 402:
                    raise Control4BridgeLicenseError("A valid controller licence is required")
                if response.status == 404 and path == "/license":
                    raise Control4BridgeUpgradeRequired("Install the licensed Control4 driver")
                response.raise_for_status()
                return await response.json(content_type=None)
        except Control4BridgeAuthError:
            raise
        except (ClientError, asyncio.TimeoutError, ValueError) as err:
            raise Control4BridgeConnectionError(str(err)) from err

    async def get_rooms(self) -> list[dict[str, Any]]:
        data = await self._request("GET", "/rooms")
        return data.get("rooms", [])

    async def get_license(self) -> dict[str, Any]:
        """Read activation status and a request derived by the controller itself."""
        return await self._request("GET", "/license")

    async def activate_license(self, license_key: str) -> dict[str, Any]:
        """Let the controller verify the issuer's signature and hardware binding."""
        return await self._request("POST", "/license", {"license_key": license_key.strip()})

    async def require_license(self) -> dict[str, Any]:
        status = await self.get_license()
        if status.get("valid") is not True:
            raise Control4BridgeLicenseError("A valid controller licence is required")
        return status

    async def get_system_rooms(self) -> list[dict[str, Any]]:
        """Return every Control4 room inventoried by the whole-home driver scan."""
        data = await self._request("GET", "/system/rooms")
        return data.get("rooms", [])

    async def get_room(self, room_id: str) -> dict[str, Any]:
        return await self._request("GET", f"/rooms/{room_id}")

    async def get_sources(self, room_id: str) -> dict[str, list[dict[str, Any]]]:
        return await self._request("GET", f"/rooms/{room_id}/sources")

    async def get_physical_sources(self) -> dict[str, Any]:
        """Return the bridge-wide physical-source and assignment inventory."""
        return await self._request("GET", "/sources")

    async def get_favourites(self, room_id: str) -> list[dict[str, Any]]:
        data = await self._request("GET", f"/rooms/{room_id}/favourites")
        return data.get("favourites", [])

    async def refresh_sources(self) -> dict[str, Any]:
        """Ask the Control4 driver to rebuild its AV-binding topology inventory."""
        return await self._request("POST", "/topology/refresh", {})

    async def command(self, room_id: str, command: str, **payload: Any) -> Any:
        if command == "favourite":
            LOGGER.info(
                "Control4 favourite stage=http_post room=%s favourite_id=%s",
                room_id,
                payload.get("favourite_id", "not supplied"),
            )
        result = await self._request("POST", f"/rooms/{room_id}/{command}", payload)
        if command == "favourite":
            LOGGER.info(
                "Control4 favourite stage=bridge_response room=%s dispatched=%s confirmation=%s",
                room_id,
                result.get("dispatched") if isinstance(result, dict) else "unknown",
                result.get("confirmation") if isinstance(result, dict) else "unknown",
            )
        return result

    def add_listener(self, callback: EventCallback) -> Callable[[], None]:
        self._listeners.add(callback)
        if self._event_task is None or self._event_task.done():
            self._event_task = asyncio.create_task(self._event_loop())

        def remove() -> None:
            self._listeners.discard(callback)

        return remove

    async def _event_loop(self) -> None:
        delay = 1
        while not self._closed and self._listeners:
            try:
                async with self._session.get(
                    f"{self._base_url}/events",
                    headers={**self._headers, "Accept": "text/event-stream"},
                    timeout=ClientTimeout(total=None, sock_read=90),
                ) as response:
                    if response.status in (401, 403):
                        raise Control4BridgeAuthError("Invalid API token")
                    response.raise_for_status()
                    delay = 1
                    event_data: list[str] = []
                    async for raw_line in response.content:
                        line = raw_line.decode("utf-8", errors="replace").rstrip("\r\n")
                        if line.startswith("data:"):
                            event_data.append(line[5:].lstrip())
                        elif not line and event_data:
                            event = json.loads("\n".join(event_data))
                            event_data.clear()
                            for listener in tuple(self._listeners):
                                result = listener(event)
                                if asyncio.iscoroutine(result):
                                    await result
            except (ClientError, asyncio.TimeoutError, ValueError, Control4BridgeError):
                if self._closed:
                    break
                await asyncio.sleep(delay)
                delay = min(delay * 2, 30)

    async def close(self) -> None:
        self._closed = True
        if self._event_task:
            self._event_task.cancel()
            with suppress(asyncio.CancelledError):
                await self._event_task
