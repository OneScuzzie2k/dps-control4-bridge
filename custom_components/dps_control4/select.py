"""Control4 room selectors."""

from __future__ import annotations

from homeassistant.components.select import SelectEntity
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
    async_add_entities(
        Control4RoomSelect(coordinator, room_id, kind)
        for room_id in coordinator.room_ids
        for kind in ("watch", "listen", "favourite")
    )


class Control4RoomSelect(Control4RoomEntity, SelectEntity):
    """Separate Watch, Listen, and favourite selectors."""

    def __init__(self, coordinator: Control4Coordinator, room_id: str, kind: str) -> None:
        super().__init__(coordinator, room_id)
        self.kind = kind
        self._attr_unique_id = f"{room_id}_{kind}"
        self._attr_translation_key = kind

    @property
    def options(self) -> list[str]:
        key = "favourites" if self.kind == "favourite" else self.kind
        collection = (
            self.room.get(key, [])
            if self.kind == "favourite"
            else self.coordinator.display_sources(self.room_id, key)
        )
        return [
            item["name"]
            for item in collection
            if item.get("selection_mode") != "favourite_group"
        ]

    @property
    def current_option(self) -> str | None:
        if self.kind == "favourite":
            return self.room.get("selected_favourite")
        if self.room.get("selected_source_kind") == self.kind:
            selected = self.coordinator.selected_source_name(self.room_id)
            return selected if selected in self.options else None
        return None

    async def async_select_option(self, option: str) -> None:
        if option not in self.options:
            raise ValueError(f"Unknown {self.kind}: {option}")
        payload = (
            {"favourite_id": self._id_for(option)}
            if self.kind == "favourite"
            else {"device_id": self._source_id_for(option)}
        )
        await self.coordinator.client.command(self.room_id, self.kind, **payload)

    def _id_for(self, option: str) -> str:
        for item in self.room.get("favourites", []):
            if item.get("name") == option:
                return str(item["id"])
        raise ValueError(f"Unknown favourite: {option}")

    def _source_id_for(self, option: str) -> int:
        for item in self.coordinator.display_sources(self.room_id, self.kind):
            if item.get("name") == option:
                return int(item["device_id"])
        raise ValueError(f"Unknown {self.kind} source: {option}")
