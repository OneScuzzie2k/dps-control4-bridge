"""Control4 room-off and selected-device remote buttons."""

from __future__ import annotations

from homeassistant.components.button import ButtonEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .const import DOMAIN
from .coordinator import Control4Coordinator
from .entity import Control4RoomEntity


async def async_setup_entry(
    hass: HomeAssistant,
    entry: ConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    coordinator: Control4Coordinator = hass.data[DOMAIN][entry.entry_id]
    entities = [Control4RoomOffButton(coordinator, room) for room in coordinator.room_ids]
    entities.extend(
        Control4RemoteButton(coordinator, room, command)
        for room in coordinator.room_ids
        for command in ("channel_up", "channel_down", "up", "down", "left", "right", "select", "back", "menu")
    )
    async_add_entities(entities)


class Control4RoomOffButton(Control4RoomEntity, ButtonEntity):
    """Explicit room-off action in addition to media player turn off."""

    _attr_translation_key = "room_off"

    def __init__(self, coordinator: Control4Coordinator, room_id: str) -> None:
        super().__init__(coordinator, room_id)
        self._attr_unique_id = f"{room_id}_off"

    async def async_press(self) -> None:
        await self.coordinator.client.command(self.room_id, "off")


class Control4RemoteButton(Control4RoomEntity, ButtonEntity):
    """Send a supported command to the room's currently selected proxy."""

    def __init__(self, coordinator: Control4Coordinator, room_id: str, command: str) -> None:
        super().__init__(coordinator, room_id)
        self.command = command
        self._attr_unique_id = f"{room_id}_{command}"
        self._attr_translation_key = command

    @property
    def available(self) -> bool:
        return self.command in self.coordinator.available_controls(self.room_id)

    async def async_press(self) -> None:
        await self.coordinator.async_control_room(self.room_id, self.command)
