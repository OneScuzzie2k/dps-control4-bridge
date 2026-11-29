"""Unit tests for the standalone bridge client transport."""

from __future__ import annotations

import asyncio
import importlib.util
import sys
import types
from pathlib import Path


class ClientError(Exception):
    """Minimal aiohttp-compatible test error."""


class ClientConnectionError(ClientError):
    """Minimal connection error."""


class ClientTimeout:
    def __init__(self, **kwargs) -> None:
        self.kwargs = kwargs


aiohttp_stub = types.ModuleType("aiohttp")
aiohttp_stub.ClientError = ClientError
aiohttp_stub.ClientSession = object
aiohttp_stub.ClientTimeout = ClientTimeout
sys.modules.setdefault("aiohttp", aiohttp_stub)

MODULE_PATH = Path(__file__).parents[1] / "custom_components" / "dps_control4" / "client.py"
SPEC = importlib.util.spec_from_file_location("dps_control4_client_standalone", MODULE_PATH)
assert SPEC and SPEC.loader
CLIENT_MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CLIENT_MODULE)
Control4BridgeClient = CLIENT_MODULE.Control4BridgeClient
Control4BridgeAuthError = CLIENT_MODULE.Control4BridgeAuthError
Control4BridgeConnectionError = CLIENT_MODULE.Control4BridgeConnectionError


class FakeResponse:
    def __init__(self, status: int, data: dict) -> None:
        self.status = status
        self._data = data

    async def __aenter__(self):
        return self

    async def __aexit__(self, *args):
        return None

    def raise_for_status(self) -> None:
        if self.status >= 400:
            raise ClientConnectionError(f"HTTP {self.status}")

    async def json(self, content_type=None):
        return self._data


class FakeSession:
    def __init__(self, response: FakeResponse | Exception) -> None:
        self.response = response
        self.calls: list[tuple] = []

    def request(self, method, url, **kwargs):
        self.calls.append((method, url, kwargs))
        if isinstance(self.response, Exception):
            raise self.response
        return self.response


def test_get_rooms_uses_bearer_auth() -> None:
    session = FakeSession(FakeResponse(200, {"rooms": [{"id": "42", "name": "Garage"}]}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "secret")
    rooms = asyncio.run(client.get_rooms())
    assert rooms == [{"id": "42", "name": "Garage"}]
    assert session.calls[0][2]["headers"]["Authorization"] == "Bearer secret"


def test_system_rooms_uses_whole_home_endpoint() -> None:
    session = FakeSession(FakeResponse(200, {"rooms": [{"id": "42", "ha_exposed": False}]}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "secret")
    rooms = asyncio.run(client.get_system_rooms())
    assert rooms == [{"id": "42", "ha_exposed": False}]
    assert session.calls[0][0:2] == ("GET", "http://192.0.2.1:8240/api/system/rooms")


def test_command_is_one_post() -> None:
    session = FakeSession(FakeResponse(202, {"accepted": True}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "secret")
    asyncio.run(client.command("42", "watch", source="Sky Q"))
    assert len(session.calls) == 1
    assert session.calls[0][0:2] == ("POST", "http://192.0.2.1:8240/api/rooms/42/watch")
    assert session.calls[0][2]["json"] == {"source": "Sky Q"}


def test_source_refresh_uses_dedicated_endpoint() -> None:
    session = FakeSession(FakeResponse(202, {"accepted": True}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "secret")
    asyncio.run(client.refresh_sources())
    assert session.calls[0][0:2] == ("POST", "http://192.0.2.1:8240/api/topology/refresh")
    assert session.calls[0][2]["json"] == {}


def test_physical_source_inventory_uses_bridge_wide_endpoint() -> None:
    session = FakeSession(FakeResponse(200, {"physical_sources": []}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "secret")
    result = asyncio.run(client.get_physical_sources())
    assert result == {"physical_sources": []}
    assert session.calls[0][0:2] == ("GET", "http://192.0.2.1:8240/api/sources")


def test_auth_failure_is_specific() -> None:
    client = Control4BridgeClient(FakeSession(FakeResponse(401, {})), "192.0.2.1", 8240, "bad")
    try:
        asyncio.run(client.get_rooms())
    except Control4BridgeAuthError:
        pass
    else:
        raise AssertionError("expected Control4BridgeAuthError")


def test_connection_failure_is_wrapped() -> None:
    client = Control4BridgeClient(
        FakeSession(ClientConnectionError("offline")), "192.0.2.1", 8240, "secret"
    )
    try:
        asyncio.run(client.get_rooms())
    except Control4BridgeConnectionError as err:
        assert "offline" in str(err)
    else:
        raise AssertionError("expected Control4BridgeConnectionError")


def test_feedback_path_contains_no_command_call() -> None:
    coordinator = (
        Path(__file__).parents[1] / "custom_components" / "dps_control4" / "coordinator.py"
    ).read_text(encoding="utf-8")
    event_handler = coordinator.split("def _event_received", 1)[1].split("async def async_shutdown", 1)[0]
    assert ".command(" not in event_handler
    assert "async_set_updated_data" in event_handler


def test_missing_license_is_not_reported_as_auth_or_network_error() -> None:
    import pytest
    client = Control4BridgeClient(FakeSession(FakeResponse(402, {})), "192.0.2.1", 8240, "test")
    with pytest.raises(CLIENT_MODULE.Control4BridgeLicenseError):
        asyncio.run(client.get_rooms())


def test_old_driver_requires_upgrade_instead_of_bypassing_activation() -> None:
    import pytest
    client = Control4BridgeClient(FakeSession(FakeResponse(404, {})), "192.0.2.1", 8240, "test")
    with pytest.raises(CLIENT_MODULE.Control4BridgeUpgradeRequired):
        asyncio.run(client.require_license())


def test_license_gate_requires_boolean_true() -> None:
    import pytest
    for value in (False, None, "true", 1):
        client = Control4BridgeClient(FakeSession(FakeResponse(200, {"valid": value})), "192.0.2.1", 8240, "test")
        with pytest.raises(CLIENT_MODULE.Control4BridgeLicenseError):
            asyncio.run(client.require_license())
    client = Control4BridgeClient(FakeSession(FakeResponse(200, {"valid": True})), "192.0.2.1", 8240, "test")
    assert asyncio.run(client.require_license())["valid"] is True


def test_activation_posts_only_key_to_authenticated_controller() -> None:
    session = FakeSession(FakeResponse(200, {"valid": True}))
    client = Control4BridgeClient(session, "192.0.2.1", 8240, "test")
    asyncio.run(client.activate_license("  issued-key  "))
    method, url, kwargs = session.calls[0]
    assert (method, url) == ("POST", "http://192.0.2.1:8240/api/license")
    assert kwargs["json"] == {"license_key": "issued-key"}
    assert kwargs["headers"]["Authorization"] == "Bearer test"
