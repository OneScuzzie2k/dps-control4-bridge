"""Control4 room media player."""

from __future__ import annotations

from homeassistant.components.media_player import MediaPlayerEntity, MediaPlayerEntityFeature
from homeassistant.components.media_player.const import MediaPlayerState, MediaType
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import Event, HomeAssistant, callback
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.event import async_track_state_change_event
from homeassistant.helpers import entity_registry as er

from .const import DOMAIN
from .coordinator import Control4Coordinator
from .entity import Control4RoomEntity
from .metadata import build_current_media, clean_media_value
from .source_model import source_choices


async def async_setup_entry(
    hass: HomeAssistant,
    entry: ConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    coordinator: Control4Coordinator = hass.data[DOMAIN][entry.entry_id]
    async_add_entities(Control4RoomMediaPlayer(coordinator, room) for room in coordinator.room_ids)


class Control4RoomMediaPlayer(Control4RoomEntity, MediaPlayerEntity):
    """Native HA control surface for power, volume, mute, and combined sources."""

    _attr_name = None
    def __init__(self, coordinator: Control4Coordinator, room_id: str) -> None:
        super().__init__(coordinator, room_id)
        self._attr_unique_id = f"{room_id}_media_player"

    async def async_added_to_hass(self) -> None:
        """Refresh metadata whenever any configured companion changes."""
        await super().async_added_to_hass()
        companions = self.coordinator.companions_for_room(self.room_id)
        companions.discard(self.entity_id)
        if companions:
            self.async_on_remove(
                async_track_state_change_event(self.hass, companions, self._companion_changed)
            )

    @callback
    def _companion_changed(self, event: Event) -> None:
        """Publish companion metadata without sending a Control4 command."""
        self.async_write_ha_state()

    @property
    def companion_entity_id(self) -> str | None:
        entity_id = self.coordinator.companion_for_room(self.room_id)
        return None if entity_id == self.entity_id else entity_id

    @property
    def companion_state(self):
        entity_id = self.companion_entity_id
        return self.hass.states.get(entity_id) if entity_id and self.hass else None

    def _companion_attribute(self, name: str):
        state = self.companion_state
        return state.attributes.get(name) if state else None

    def _clean_companion_attribute(self, name: str) -> str | None:
        return clean_media_value(self._companion_attribute(name))

    @property
    def state(self) -> MediaPlayerState:
        return MediaPlayerState.ON if self.room.get("power") else MediaPlayerState.OFF

    @property
    def supported_features(self) -> MediaPlayerEntityFeature:
        """Expose only controls supported by the active bridge/companion source."""
        features = (
            MediaPlayerEntityFeature.TURN_OFF
            | MediaPlayerEntityFeature.VOLUME_SET
            | MediaPlayerEntityFeature.VOLUME_MUTE
            | MediaPlayerEntityFeature.PLAY_MEDIA
        )
        if self.source_list:
            features |= MediaPlayerEntityFeature.SELECT_SOURCE
        if self.room.get("audio_session", {}).get("supported"):
            features |= MediaPlayerEntityFeature.GROUPING
        commands = set(self.coordinator.available_controls(self.room_id))
        for command, feature in (
            ("play", MediaPlayerEntityFeature.PLAY), ("pause", MediaPlayerEntityFeature.PAUSE),
            ("stop", MediaPlayerEntityFeature.STOP), ("next", MediaPlayerEntityFeature.NEXT_TRACK),
            ("previous", MediaPlayerEntityFeature.PREVIOUS_TRACK),
        ):
            if command in commands:
                features |= feature
        return features

    def _group_entity(self, room_id: str) -> str | None:
        """Resolve only media players belonging to this bridge entry."""
        registry = er.async_get(self.hass)
        entity_id = registry.async_get_entity_id("media_player", DOMAIN, f"{room_id}_media_player")
        entry = registry.async_get(entity_id) if entity_id else None
        return entity_id if entry and entry.config_entry_id == self.coordinator.entry_id else None

    @property
    def group_members(self) -> list[str]:
        """Report real Digital Audio membership, with its owner first."""
        return [entity_id for room_id in self.room.get("audio_session", {}).get("member_room_ids", [])
                if (entity_id := self._group_entity(str(room_id)))]

    async def async_join_players(self, group_members: list[str]) -> None:
        """Add rooms to this room's existing Control4 audio stream."""
        session = self.room.get("audio_session", {})
        if not session.get("session_id"):
            raise ValueError("Start audio in this room before adding other rooms")
        choices = {self._group_entity(str(room_id)): str(room_id)
                   for room_id in self.coordinator.room_ids}
        targets = list(dict.fromkeys(group_members))
        for entity_id in targets:
            room_id = choices.get(entity_id)
            if not room_id or not self.coordinator.room_state(room_id).get("audio_session", {}).get("supported"):
                raise ValueError("Choose an enabled Digital Audio room from this Control4 bridge")
            destination = self.coordinator.room_state(room_id).get("audio_session", {})
            source_id = session.get("source_device_id")
            if source_id is not None and "can_receive_source_ids" in destination and str(source_id) not in destination["can_receive_source_ids"]:
                raise ValueError("This room has no Control4 audio route from the selected source")
        for entity_id in targets:
            room_id = choices[entity_id]
            if room_id != self.room_id:
                await self.coordinator.client.command(room_id, "audio_join", source_room_id=self.room_id)
        await self.coordinator.async_request_refresh()

    async def async_unjoin_player(self) -> None:
        """Stop audio in this room while other session members continue."""
        await self.coordinator.client.command(self.room_id, "audio_leave")
        await self.coordinator.async_request_refresh()

    @property
    def volume_level(self) -> float | None:
        value = self.room.get("volume")
        return None if value is None else max(0.0, min(1.0, float(value) / 100.0))

    @property
    def is_volume_muted(self) -> bool | None:
        value = self.room.get("mute")
        return None if value is None else bool(value)

    @property
    def source(self) -> str | None:
        return self.current_media["active_source_name"]

    @property
    def current_media(self) -> dict:
        return build_current_media(self.room, self.coordinator.selected_source_name(self.room_id), self.companion_state)

    @property
    def source_list(self) -> list[str]:
        return [item["name"] for item in source_choices({
            kind: self.coordinator.display_sources(self.room_id, kind)
            for kind in ("watch", "listen")
        })]

    @property
    def media_title(self) -> str | None:
        return self.current_media["media_title"] or self.current_media["active_source_name"]

    @property
    def media_artist(self) -> str | None:
        return self.current_media["media_artist"]

    @property
    def media_album_name(self) -> str | None:
        return self.current_media["media_album"]

    @property
    def entity_picture(self) -> str | None:
        return self.current_media["media_image_url"]

    @property
    def media_series_title(self) -> str | None:
        return self.current_media["media_series_title"]

    @property
    def media_season(self):
        return self.current_media["media_season"]

    @property
    def media_episode(self):
        return self.current_media["media_episode"]

    @property
    def media_channel(self) -> str | None:
        return self.current_media["media_channel"]

    @property
    def media_duration(self) -> float | None:
        return self._companion_attribute("media_duration")

    @property
    def media_position(self) -> float | None:
        return self._companion_attribute("media_position")

    @property
    def media_position_updated_at(self):
        return self._companion_attribute("media_position_updated_at")

    @property
    def app_name(self) -> str | None:
        return self.current_media["media_app"]

    @property
    def extra_state_attributes(self) -> dict:
        mapping = self.coordinator.active_source_mapping(self.room_id)
        available_controls = self.coordinator.available_controls(self.room_id)
        source_mapping_key = f'{self.room.get("selected_source_kind")}:{self.room.get("selected_device_id")}'
        mapping_diagnostics = {
            "mapping_key": source_mapping_key,
            "source_kind": self.room.get("selected_source_kind"),
            "proxy_id": self.room.get("selected_device_id"),
            "ha_device_id": mapping.get("device_id"),
            "ha_device_name": mapping.get("name"),
            "media_player_entity": mapping.get("media_player"),
            "remote_entity": mapping.get("remote"),
            "configured_adapter": mapping.get("adapter", "auto"),
            "resolved_adapter": mapping.get("resolved_adapter", "none"),
            "available_controls": available_controls,
            "remote_ready": bool(
                mapping.get("remote")
                and mapping.get("resolved_adapter") == "home_assistant_remote"
            ),
        }
        all_sources = {
            kind: self.coordinator.display_sources(self.room_id, kind, visible_only=False)
            for kind in ("watch", "listen")
        }
        visible_sources = {
            kind: [item for item in all_sources[kind] if item.get("visible_in_home_assistant") is not False]
            for kind in ("watch", "listen")
        }
        source_counts = {}
        for kind in ("watch", "listen"):
            mapped = sum(
                1 for item in all_sources[kind]
                if item.get("ha_companion_entity") or (item.get("ha_mapping") or {}).get("device_id")
            )
            source_counts[kind] = {
                "discovered": len(all_sources[kind]),
                "visible": len(visible_sources[kind]),
                "hidden": len(all_sources[kind]) - len(visible_sources[kind]),
                "mapped": mapped,
            }
        return {
            "control4_room_id": self.room_id,
            "control4_room_slug": self.room.get("slug"),
            "watch_sources": all_sources["watch"],
            "listen_sources": all_sources["listen"],
            "source_counts": source_counts,
            "av_capabilities": self.room.get("av_capabilities", {
                "watch": bool(all_sources["watch"]), "listen": bool(all_sources["listen"]),
            }),
            "watch_sources_discovered": source_counts["watch"]["discovered"],
            "watch_sources_visible": source_counts["watch"]["visible"],
            "watch_sources_hidden": source_counts["watch"]["hidden"],
            "watch_sources_mapped": source_counts["watch"]["mapped"],
            "listen_sources_discovered": source_counts["listen"]["discovered"],
            "listen_sources_visible": source_counts["listen"]["visible"],
            "listen_sources_hidden": source_counts["listen"]["hidden"],
            "listen_sources_mapped": source_counts["listen"]["mapped"],
            "favourites": self.room.get("favourites", []),
            "audio_session": self.room.get("audio_session", {"supported": False}),
            "selected_favourite": self.room.get("selected_favourite"),
            "selected_source_kind": self.room.get("selected_source_kind"),
            "active_source_id": self.room.get("selected_device_id"),
            "supported_remote_commands": self.room.get("supported_remote_commands", {}),
            "companion_entity_id": self.companion_entity_id,
            "companion_playback_state": clean_media_value(self.companion_state.state) if self.companion_state else None,
            "companion_source": self._clean_companion_attribute("source"),
            "available_controls": available_controls,
            "source_mapping_key": source_mapping_key,
            "mapped_ha_device_id": mapping.get("device_id"),
            "mapped_ha_device_name": mapping.get("name"),
            "mapped_media_player": mapping.get("media_player"),
            "mapped_remote_entity": mapping.get("remote"),
            "control_adapter": mapping.get("adapter", "auto"),
            "resolved_control_adapter": mapping.get("resolved_adapter", "none"),
            "navigation_capability": "available" if any(command in available_controls for command in ("up", "down", "left", "right", "select")) else "unavailable",
            "control_capability_reason": "Control4 source controls" if mapping.get("resolved_adapter") == "control4_native" else "mapped Home Assistant remote" if mapping.get("remote") else "No supported controls reported for this source",
            "source_mapping_diagnostics": mapping_diagnostics,
            **self.current_media,
        }

    @property
    def media_content_type(self) -> MediaType | None:
        if not self.media_title:
            return None
        value = self.current_media.get("media_content_type")
        if value: return value
        return MediaType.MUSIC if self.room.get("selected_source_kind") == "listen" else MediaType.VIDEO

    async def async_turn_off(self) -> None:
        await self.coordinator.client.command(self.room_id, "off")

    async def async_set_volume_level(self, volume: float) -> None:
        await self.coordinator.client.command(
            self.room_id, "volume", level=round(max(0, min(1, volume)) * 100)
        )

    async def async_mute_volume(self, mute: bool) -> None:
        await self.coordinator.client.command(self.room_id, "mute", mute=mute)

    async def async_select_source(self, source: str) -> None:
        requested_kind = None
        if "::" in source:
            prefix, source = source.split("::", 1)
            if prefix in ("watch", "listen"):
                requested_kind = prefix
        sources = {
            kind: self.coordinator.display_sources(self.room_id, kind)
            for kind in ("watch", "listen")
        }
        if requested_kind is None:
            for choice in source_choices(sources):
                if choice["name"] == source:
                    requested_kind, source = choice["kind"], choice["source_name"]
                    break
        for kind in ((requested_kind,) if requested_kind else ("watch", "listen")):
            for item in sources.get(kind, []):
                if item.get("name") == source:
                    await self.coordinator.client.command(
                        self.room_id, kind, device_id=item["device_id"]
                    )
                    return
        raise ValueError(f"Unknown Control4 source: {source}")

    async def _async_transport(self, service: str, feature: MediaPlayerEntityFeature, bridge_command: str) -> None:
        """Delegate all routing to the single-command router."""
        await self.coordinator.async_control_room(self.room_id, bridge_command)

    async def async_media_play(self) -> None:
        await self._async_transport("media_play", MediaPlayerEntityFeature.PLAY, "play")

    async def async_media_pause(self) -> None:
        await self._async_transport("media_pause", MediaPlayerEntityFeature.PAUSE, "pause")

    async def async_media_stop(self) -> None:
        await self._async_transport("media_stop", MediaPlayerEntityFeature.STOP, "stop")

    async def async_media_next_track(self) -> None:
        await self._async_transport("media_next_track", MediaPlayerEntityFeature.NEXT_TRACK, "next")

    async def async_media_previous_track(self) -> None:
        await self._async_transport(
            "media_previous_track", MediaPlayerEntityFeature.PREVIOUS_TRACK, "previous"
        )

    async def async_play_media(self, media_type: str, media_id: str, **kwargs) -> None:
        if media_type == "control4_favourite":
            await self.coordinator.client.command(self.room_id, "favourite", favourite_id=media_id)
            return
        if media_type == "control4_remote":
            await self.coordinator.async_control_room(self.room_id, media_id)
            return
        raise ValueError(f"Unsupported Control4 media type: {media_type}")
