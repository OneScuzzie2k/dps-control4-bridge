"""Push-first room state coordinator."""

from __future__ import annotations

from datetime import timedelta
from typing import Any

from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed
from homeassistant.helpers import entity_registry as er

from .client import Control4BridgeClient, Control4BridgeError
from .const import DOMAIN
from .source_model import classify_candidate, merge_room_inventory, retain_source_inventory
from .source_mapping import mapping_key, visibility_key, visibility_value
from .control import async_control_room


class Control4Coordinator(DataUpdateCoordinator[dict[str, dict[str, Any]]]):
    """Keep a room state cache, refreshed primarily by server-sent events."""

    def __init__(
        self,
        hass: HomeAssistant,
        client: Control4BridgeClient,
        room_ids: list[str],
        companion_mappings: dict[str, str] | None = None,
        source_aliases: dict[str, str] | None = None,
        source_visibility: dict[str, bool] | None = None,
        source_mappings: dict[str, dict[str, Any]] | None = None,
        available_rooms: list[dict[str, Any]] | None = None,
        bridge_identifier: str = "bridge",
        entry_id: str | None = None,
        follow_bridge_exposure: bool = True,
    ) -> None:
        super().__init__(
            hass,
            logger=__import__("logging").getLogger(__name__),
            name=DOMAIN,
            update_interval=timedelta(seconds=60),
        )
        self.client = client
        self.room_ids = room_ids
        self.companion_mappings = companion_mappings or {}
        self.source_aliases = source_aliases or {}
        self.source_visibility = source_visibility or {}
        self.source_mappings = source_mappings or {}
        self.available_rooms = {str(room["id"]): room for room in (available_rooms or []) if room.get("id") is not None}
        self.source_inventory: dict[str, dict[str, list[dict[str, Any]]]] = {}
        for room_id, room in self.available_rooms.items():
            self._remember_inventory(room_id, room.get("sources"))
        self.bridge_identifier = bridge_identifier
        self.entry_id = entry_id
        self.follow_bridge_exposure = follow_bridge_exposure
        self._reload_scheduled = False
        self._remove_listener = client.add_listener(self._event_received)

    @callback
    def _schedule_entry_reload(self) -> None:
        """Reload platforms once when the bridge's exposed-room set changes."""
        if self._reload_scheduled or not self.entry_id:
            return
        self._reload_scheduled = True

        async def _reload() -> None:
            try:
                await self.hass.config_entries.async_reload(self.entry_id)
            finally:
                self._reload_scheduled = False

        self.hass.async_create_task(_reload())

    @staticmethod
    def source_key(room_id: str, kind: str, device_id: str | int) -> str:
        """Return the stable per-room/per-proxy options key."""
        return f"{room_id}|{kind}|{device_id}"

    @staticmethod
    def visibility_key(room_id: str, kind: str, device_id: str | int) -> str:
        """Return the room-scoped visibility identity."""
        return visibility_key(room_id, kind, device_id)

    def companion_for_room(self, room_id: str) -> str | None:
        """Resolve the companion for the currently selected Control4 source."""
        room = self.room_state(room_id)
        kind = room.get("selected_source_kind")
        device_id = room.get("selected_device_id")
        if not kind or device_id in (None, "", 0, "0"):
            return None
        mapping = self.source_mappings.get(mapping_key(str(kind), device_id), {})
        return mapping.get("media_player") or self.companion_mappings.get(
            self.source_key(room_id, str(kind), device_id)
        )

    def active_source_mapping(self, room_id: str) -> dict[str, Any]:
        """Return the shared mapping for the active kind/proxy, with legacy fallback."""
        room = self.room_state(room_id)
        kind, device_id = room.get("selected_source_kind"), room.get("selected_device_id")
        if not kind or device_id in (None, "", 0, "0"):
            return {"adapter": "none"}
        result = dict(self.source_mappings.get(mapping_key(str(kind), device_id), {}))
        for source in self.room_state(room_id).get("sources", {}).get(str(kind), []):
            if str(source.get("device_id")) == str(device_id):
                result.setdefault("source_driver", source.get("driver"))
                result.setdefault("source_classification", source.get("classification"))
                break
        legacy = self.companion_mappings.get(self.source_key(room_id, str(kind), device_id))
        if legacy and not result.get("media_player"):
            result["media_player"] = legacy
        result.setdefault("adapter", "auto")
        device_id_value = result.get("device_id")
        if device_id_value:
            registry = er.async_get(self.hass)
            related = [entry for entry in registry.entities.values() if entry.device_id == device_id_value and entry.disabled_by is None]
            media = next((entry.entity_id for entry in related if entry.domain == "media_player"), None)
            remote = next((entry.entity_id for entry in related if entry.domain == "remote"), None)
            if media: result["media_player"] = media
            if remote: result["remote"] = remote
        requested = str(result.get("adapter", "auto"))
        resolved = requested
        driver = str(result.get("source_driver", "")).lower()
        if requested == "auto":
            if ("satellite" in driver or "cable" in driver): resolved = "control4_native"
            elif result.get("source_classification") == "receiver_service" and result.get("media_player"): resolved = "home_assistant_media_player"
            elif result.get("remote"): resolved = "home_assistant_remote"
            elif result.get("media_player"): resolved = "home_assistant_media_player"
            elif self.room_state(room_id).get("supported_remote_commands"): resolved = "control4_native"
            else: resolved = "none"
        result["resolved_adapter"] = resolved
        return result

    def companions_for_room(self, room_id: str) -> set[str]:
        """Return every configured companion that can become active in a room."""
        prefix = f"{room_id}|"
        entities = {entity_id for key, entity_id in self.companion_mappings.items() if key.startswith(prefix)}
        room = self.room_state(room_id)
        for kind in ("watch", "listen"):
            for source in room.get("sources", {}).get(kind, []):
                shared = self.source_mappings.get(mapping_key(kind, source.get("device_id", "")), {})
                entities.update(value for value in (shared.get("media_player"), shared.get("remote")) if value)
        return entities

    def source_name(self, room_id: str, kind: str, source: dict[str, Any]) -> str:
        """Return a per-room display alias without changing the proxy identity."""
        key = self.source_key(room_id, kind, source.get("device_id", ""))
        return self.source_aliases.get(key) or str(source.get("name", source.get("device_id", "")))

    def room_state(self, room_id: str) -> dict[str, Any]:
        """Return enabled live state or the last discovered disabled-room snapshot."""
        available = self.available_rooms.get(room_id, {})
        live = (self.data or {}).get(room_id, {})
        room = {**available, **live}
        return merge_room_inventory(room, self.source_inventory.get(room_id))

    def _remember_inventory(self, room_id: str, sources: Any) -> None:
        """Retain source availability separately from volatile room state."""
        if not isinstance(sources, dict):
            return
        self.source_inventory[room_id] = retain_source_inventory(
            self.source_inventory.get(room_id), sources
        )

    def _replace_available_rooms(self, rooms: list[dict[str, Any]]) -> None:
        """Replace explicit topology inventory after a requested refresh."""
        self.available_rooms = {
            str(room["id"]): room for room in rooms if room.get("id") is not None
        }
        for room_id, room in self.available_rooms.items():
            sources = room.get("sources")
            if isinstance(sources, dict):
                self.source_inventory[room_id] = {
                    kind: [dict(item) for item in sources.get(kind, [])]
                    for kind in ("watch", "listen")
                }

    def source_visible(self, room_id: str, kind: str, source: dict[str, Any]) -> bool:
        """Apply stable kind/proxy visibility, retaining legacy room-key overrides."""
        return visibility_value(
            self.source_visibility, room_id, kind, source.get("device_id", "")
        )

    def display_sources(self, room_id: str, kind: str, visible_only: bool = True) -> list[dict[str, Any]]:
        """Return aliased copies suitable for entity attributes and cards."""
        room = self.room_state(room_id)
        raw_sources = room.get("sources", {}).get(kind, [])
        if visible_only:
            raw_sources = [source for source in raw_sources if self.source_visible(room_id, kind, source)]
        base_names = [str(source.get("name", source.get("device_id", ""))) for source in raw_sources]
        totals = {name: base_names.count(name) for name in set(base_names)}
        seen: dict[str, int] = {}
        result = []
        for source, base_name in zip(raw_sources, base_names, strict=False):
            item = dict(source)
            classification, eligible = classify_candidate(item, str(item.get("origin", "")))
            item.setdefault("classification", classification)
            item.setdefault("source_eligible", eligible)
            item["control4_name"] = source.get("name")
            seen[base_name] = seen.get(base_name, 0) + 1
            key = self.source_key(room_id, kind, source.get("device_id", ""))
            item["name"] = self.source_aliases.get(key) or (
                f"{base_name} ({seen[base_name]})" if totals[base_name] > 1 else base_name
            )
            item["friendly_name"] = item["name"]
            item["ha_companion_entity"] = self.companion_mappings.get(key)
            shared = dict(self.source_mappings.get(mapping_key(kind, source.get("device_id", "")), {}))
            item["mapping_key"] = mapping_key(kind, source.get("device_id", ""))
            item["ha_mapping"] = shared
            item["ha_companion_entity"] = shared.get("media_player") or item["ha_companion_entity"]
            item["control_adapter"] = shared.get("adapter", "auto")
            item["visible_in_home_assistant"] = self.source_visible(room_id, kind, source)
            result.append(item)
        return result

    def selected_source_name(self, room_id: str) -> str | None:
        """Resolve the active proxy to its alias for this room."""
        room = self.room_state(room_id)
        kind = room.get("selected_source_kind")
        selected_id = str(room.get("selected_device_id", ""))
        if kind:
            for source in self.display_sources(room_id, kind, visible_only=False):
                if str(source.get("device_id", "")) == selected_id:
                    return source.get("name")
        return room.get("selected_source") or room.get("selected_device")

    def available_controls(self, room_id: str) -> list[str]:
        """Advertise only controls the normalized router can safely dispatch."""
        mapping = self.active_source_mapping(room_id)
        adapter = mapping.get("resolved_adapter", mapping.get("adapter", "auto"))
        bridge = set(self.room_state(room_id).get("supported_remote_commands", {}))
        remote = mapping.get("remote") and {"up", "down", "left", "right", "select", "back", "menu", "home", "play", "pause", "play_pause"} or set()
        remote_entry = er.async_get(self.hass).async_get(mapping["remote"]) if mapping.get("remote") else None
        if remote_entry and remote_entry.platform == "apple_tv":
            remote.update({"rewind", "fast_forward", "next", "previous"})
        media: set[str] = set()
        media_entity = mapping.get("media_player")
        state = self.hass.states.get(media_entity) if media_entity else None
        if state:
            features = int(state.attributes.get("supported_features", 0))
            from homeassistant.components.media_player import MediaPlayerEntityFeature
            for command, feature in (("play", MediaPlayerEntityFeature.PLAY), ("pause", MediaPlayerEntityFeature.PAUSE), ("stop", MediaPlayerEntityFeature.STOP), ("next", MediaPlayerEntityFeature.NEXT_TRACK), ("previous", MediaPlayerEntityFeature.PREVIOUS_TRACK)):
                if features & int(feature): media.add(command)
            if "play" in media or "pause" in media: media.add("play_pause")
        if adapter == "home_assistant_remote": return sorted(remote)
        if adapter == "home_assistant_media_player": return sorted(media)
        if adapter == "control4_native": return sorted(bridge)
        return []

    async def async_control_room(self, room_id: str, command: str) -> str:
        return await async_control_room(self, room_id, command)

    async def _async_update_data(self) -> dict[str, dict[str, Any]]:
        try:
            if self.follow_bridge_exposure:
                exposed = await self.client.get_rooms()
                exposed_ids = [
                    str(room["id"]) for room in exposed if room.get("id") is not None
                ]
                if set(exposed_ids) != set(self.room_ids):
                    self._schedule_entry_reload()
            result: dict[str, dict[str, Any]] = {}
            for room_id in self.room_ids:
                room = await self.client.get_room(room_id)
                self._remember_inventory(room_id, room.get("sources"))
                try:
                    sources = await self.client.get_sources(room_id)
                except Control4BridgeError:
                    sources = None
                self._remember_inventory(room_id, sources)
                result[room_id] = merge_room_inventory(
                    room, self.source_inventory.get(room_id)
                )
            return result
        except Control4BridgeError as err:
            raise UpdateFailed(str(err)) from err

    async def async_refresh_inventory(self) -> None:
        """Refresh topology plus all room snapshots, including disabled rooms."""
        await self.client.refresh_sources()
        try:
            rooms = await self.client.get_system_rooms()
        except Control4BridgeError:
            rooms = await self.client.get_rooms()
        self._replace_available_rooms(rooms)
        await self.async_request_refresh()

    @callback
    def _event_received(self, event: dict[str, Any]) -> None:
        if event.get("type") != "room_state":
            return
        state = event.get("room") or {}
        room_id = str(state.get("id", ""))
        if room_id not in self.room_ids:
            if self.follow_bridge_exposure and room_id in self.available_rooms:
                self._schedule_entry_reload()
            return
        self._remember_inventory(room_id, state.get("sources"))
        new_data = dict(self.data or {})
        new_data[room_id] = merge_room_inventory(
            state, self.source_inventory.get(room_id)
        )
        self.async_set_updated_data(new_data)

    async def async_shutdown(self) -> None:
        self._remove_listener()
        await self.client.close()
