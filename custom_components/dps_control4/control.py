"""Normalized, single-path source command router."""

from __future__ import annotations

from typing import TYPE_CHECKING

from homeassistant.components.media_player import MediaPlayerEntityFeature

if TYPE_CHECKING:
    from .coordinator import Control4Coordinator

NAVIGATION = {"up", "down", "left", "right", "select", "back", "menu", "home"}
TRANSPORT = {"play", "pause", "play_pause", "stop", "next", "previous", "rewind", "fast_forward"}
REMOTE_COMMANDS = {"back": "menu", "menu": "home", "home": "home",
                   "rewind": "skip_backward", "fast_forward": "skip_forward"}
MEDIA_SERVICES = {
    "play": ("media_play", MediaPlayerEntityFeature.PLAY),
    "pause": ("media_pause", MediaPlayerEntityFeature.PAUSE),
    "stop": ("media_stop", MediaPlayerEntityFeature.STOP),
    "next": ("media_next_track", MediaPlayerEntityFeature.NEXT_TRACK),
    "previous": ("media_previous_track", MediaPlayerEntityFeature.PREVIOUS_TRACK),
}


class UnsupportedControlAdapter(ValueError):
    """Raised before any unsafe or duplicate command can be dispatched."""


async def async_control_room(coordinator: "Control4Coordinator", room_id: str, command: str) -> str:
    """Resolve active source mapping and dispatch through exactly one adapter."""
    mapping = coordinator.active_source_mapping(room_id)
    adapter = str(mapping.get("resolved_adapter", mapping.get("adapter", "auto")))
    remote_entity = mapping.get("remote")
    media_entity = mapping.get("media_player")
    bridge_supported = command in coordinator.room_state(room_id).get("supported_remote_commands", {})

    if adapter == "auto":
        source_driver = str(mapping.get("source_driver", "")).lower()
        classification = str(mapping.get("source_classification", "")).lower()
        if ("satellite" in source_driver or "cable" in source_driver) and bridge_supported:
            adapter = "control4_native"
        elif classification == "receiver_service" and media_entity and command in TRANSPORT:
            adapter = "home_assistant_media_player"
        elif remote_entity and command in NAVIGATION | TRANSPORT:
            adapter = "home_assistant_remote"
        elif media_entity and command in TRANSPORT:
            adapter = "home_assistant_media_player"
        elif bridge_supported:
            adapter = "control4_native"
        else:
            adapter = "none"

    if adapter == "home_assistant_remote":
        if not remote_entity or command not in NAVIGATION | TRANSPORT:
            raise UnsupportedControlAdapter("mapped Home Assistant remote does not support this command class")
        remote_state = coordinator.hass.states.get(remote_entity)
        if not remote_state or remote_state.state in ("unavailable", "unknown"):
            raise UnsupportedControlAdapter("mapped Home Assistant remote is unavailable")
        remote_command = REMOTE_COMMANDS.get(command, command)
        if command == "play_pause":
            media_state = coordinator.hass.states.get(media_entity) if media_entity else None
            remote_command = "pause" if media_state and media_state.state == "playing" else "play"
        await coordinator.hass.services.async_call(
            "remote", "send_command", {"entity_id": remote_entity, "command": [remote_command]}, blocking=True
        )
        return "home_assistant_remote"

    if adapter == "home_assistant_media_player":
        if not media_entity:
            raise UnsupportedControlAdapter("mapped Home Assistant media player unavailable")
        if command == "play_pause":
            state = coordinator.hass.states.get(media_entity)
            command = "pause" if state and state.state == "playing" else "play"
        service = MEDIA_SERVICES.get(command)
        state = coordinator.hass.states.get(media_entity)
        if not service or not state or not int(state.attributes.get("supported_features", 0)) & int(service[1]):
            raise UnsupportedControlAdapter("mapped Home Assistant media player does not support this command")
        await coordinator.hass.services.async_call(
            "media_player", service[0], {"entity_id": media_entity}, blocking=True
        )
        return "home_assistant_media_player"

    if adapter == "control4_native":
        if not bridge_supported:
            raise UnsupportedControlAdapter("Control4 source does not advertise this command")
        await coordinator.client.command(room_id, command)
        return "control4_native"

    raise UnsupportedControlAdapter("controls disabled or no safe adapter available")
