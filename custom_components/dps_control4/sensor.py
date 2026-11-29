"""Read-only Control4 media metadata sensors."""

from __future__ import annotations

from homeassistant.components.sensor import SensorEntity
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .const import DOMAIN
from .coordinator import Control4Coordinator
from .entity import Control4RoomEntity
from .metadata import parse_control4_media

FIELDS = ("media_title", "media_artist", "media_album", "artwork_url")


async def async_setup_entry(
    hass: HomeAssistant,
    entry: ConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    coordinator: Control4Coordinator = hass.data[DOMAIN][entry.entry_id]
    async_add_entities(
        Control4MetadataSensor(coordinator, room_id, field)
        for room_id in coordinator.room_ids
        for field in FIELDS
    )


class Control4MetadataSensor(Control4RoomEntity, SensorEntity):
    """One safely exposed metadata value."""

    def __init__(self, coordinator: Control4Coordinator, room_id: str, field: str) -> None:
        super().__init__(coordinator, room_id)
        self.field = field
        self._attr_unique_id = f"{room_id}_{field}"
        self._attr_translation_key = field

    @property
    def native_value(self) -> str | None:
        key = {"media_title": "title", "media_artist": "artist", "media_album": "album"}.get(
            self.field, self.field
        )
        value = parse_control4_media(self.room).get(key)
        return str(value) if value not in (None, "") else None
