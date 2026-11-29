"""Shared entity support."""

from __future__ import annotations

from typing import Any

from homeassistant.helpers.device_registry import DeviceInfo
from homeassistant.helpers.update_coordinator import CoordinatorEntity

from .const import DOMAIN
from .coordinator import Control4Coordinator


class Control4RoomEntity(CoordinatorEntity[Control4Coordinator]):
    """Base entity tied to one Control4 room."""

    _attr_has_entity_name = True

    def __init__(self, coordinator: Control4Coordinator, room_id: str) -> None:
        super().__init__(coordinator)
        self.room_id = room_id
        self._attr_device_info = DeviceInfo(
            identifiers={(DOMAIN, room_id)},
            name=self.room.get("name", room_id),
            manufacturer="Control4",
            model="DP-Solutions Control4 Bridge",
            via_device=(DOMAIN, coordinator.bridge_identifier),
        )

    @property
    def room(self) -> dict[str, Any]:
        return (self.coordinator.data or {}).get(self.room_id, {})
