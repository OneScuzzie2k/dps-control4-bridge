"""DP-Solutions Control4 integration."""

from __future__ import annotations

from pathlib import Path

from aiohttp import web

from homeassistant.config_entries import ConfigEntry
from homeassistant.const import CONF_HOST, CONF_PORT
from homeassistant.core import HomeAssistant
from homeassistant.exceptions import ConfigEntryAuthFailed, ConfigEntryNotReady
from homeassistant.components.http import HomeAssistantView
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.helpers import device_registry as dr

from .client import (
    Control4BridgeClient, Control4BridgeError, Control4BridgeLicenseError,
    Control4BridgeUpgradeRequired, Control4BridgeAuthError,
)
from .const import (
    CONF_COMPANION_MAPPINGS,
    CONF_ENABLED_ROOMS,
    CONF_ROOMS,
    CONF_SOURCE_ALIASES,
    CONF_SOURCE_MAPPINGS,
    CONF_SOURCE_VISIBILITY,
    CONF_TOKEN,
    DOMAIN,
    PLATFORMS,
)
from .coordinator import Control4Coordinator
from .source_model import select_enabled_room_ids


class RoomCardView(HomeAssistantView):
    """Serve the bundled card with revalidation after integration updates."""

    url = "/dps_control4/room-card.js"
    name = "dps_control4:room_card"
    requires_auth = False

    async def get(self, request: web.Request) -> web.FileResponse:
        """Browser heuristic caching must not retain an older remote card."""
        return web.FileResponse(
            Path(__file__).parent / "frontend/dps-control4-room-card.js",
            headers={"Cache-Control": "no-cache, max-age=0, must-revalidate"},
        )


async def async_setup_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    domain_data = hass.data.setdefault(DOMAIN, {})
    if not domain_data.get("card_registered"):
        hass.http.register_view(RoomCardView())
        domain_data["card_registered"] = True
    client = Control4BridgeClient(
        async_get_clientsession(hass),
        entry.data[CONF_HOST],
        entry.data[CONF_PORT],
        entry.data[CONF_TOKEN],
    )
    try:
        await client.require_license()
    except (Control4BridgeLicenseError, Control4BridgeUpgradeRequired, Control4BridgeAuthError) as err:
        await client.close()
        raise ConfigEntryAuthFailed(str(err)) from err
    except Control4BridgeError as err:
        await client.close()
        raise ConfigEntryNotReady(str(err)) from err
    exposed = await client.get_rooms()
    bridge_supports_system_rooms = True
    try:
        available = await client.get_system_rooms()
    except Control4BridgeError:
        # Upgrade compatibility with pre-v0.8.2 drivers.
        bridge_supports_system_rooms = False
        available = exposed
    exposed_room_ids = [str(room["id"]) for room in exposed if room.get("id") is not None]
    configured_rooms = entry.options.get(CONF_ENABLED_ROOMS)
    room_ids = select_enabled_room_ids(available, exposed, configured_rooms)
    # The stored v0.4 room selection is retained solely as an offline-compatible
    # migration fallback. A reachable v0.6 bridge is authoritative.
    if not bridge_supports_system_rooms and not exposed_room_ids and configured_rooms is None:
        room_ids = list(entry.data.get(CONF_ROOMS, []))
    coordinator = Control4Coordinator(
        hass,
        client,
        room_ids,
        dict(entry.options.get(CONF_COMPANION_MAPPINGS, {})),
        dict(entry.options.get(CONF_SOURCE_ALIASES, {})),
        dict(entry.options.get(CONF_SOURCE_VISIBILITY, {})),
        dict(entry.options.get(CONF_SOURCE_MAPPINGS, {})),
        available,
        f"bridge:{entry.data[CONF_HOST]}:{entry.data[CONF_PORT]}",
        entry.entry_id,
        configured_rooms is None,
    )
    await coordinator.async_config_entry_first_refresh()
    hass.data.setdefault(DOMAIN, {})[entry.entry_id] = coordinator
    dr.async_get(hass).async_get_or_create(
        config_entry_id=entry.entry_id,
        identifiers={(DOMAIN, coordinator.bridge_identifier)},
        name="DP-Solutions Control4",
        manufacturer="DP-Solutions",
        model="Control4 Bridge",
    )
    entry.async_on_unload(entry.add_update_listener(_async_options_updated))
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    return True


async def _async_options_updated(hass: HomeAssistant, entry: ConfigEntry) -> None:
    """Reload once after the compatible OptionsFlow saves mappings."""
    await hass.config_entries.async_reload(entry.entry_id)


async def async_migrate_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    """Keep v0.4 data/unique IDs while moving discovery to bridge exposure."""
    if entry.version < 4:
        hass.config_entries.async_update_entry(entry, version=4)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: ConfigEntry) -> bool:
    if not await hass.config_entries.async_unload_platforms(entry, PLATFORMS):
        return False
    coordinator: Control4Coordinator = hass.data[DOMAIN].pop(entry.entry_id)
    await coordinator.async_shutdown()
    return True
