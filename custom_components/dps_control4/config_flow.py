"""Config flow for DP-Solutions Control4."""

from __future__ import annotations

from typing import Any

import voluptuous as vol
from homeassistant import config_entries
from homeassistant.config_entries import ConfigEntry, OptionsFlow
from homeassistant.const import CONF_HOST, CONF_PORT
from homeassistant.core import HomeAssistant, callback
from homeassistant.data_entry_flow import FlowResult
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.helpers import device_registry as dr, entity_registry as er
from homeassistant.helpers.selector import (
    EntitySelector,
    EntitySelectorConfig,
    BooleanSelector,
    SelectSelector,
    SelectSelectorConfig,
    TextSelector,
    TextSelectorConfig,
    DeviceSelector,
    DeviceSelectorConfig,
    EntityFilterSelectorConfig,
)

from .client import (
    Control4BridgeAuthError,
    Control4BridgeClient,
    Control4BridgeError,
    Control4BridgeConnectionError,
    Control4BridgeLicenseError,
    Control4BridgeUpgradeRequired,
)
from .const import (
    CONF_COMPANION_MAPPINGS,
    CONF_ENABLED_ROOMS,
    CONF_ROOMS,
    CONF_SOURCE_ALIASES,
    CONF_SOURCE_MAPPINGS,
    CONF_SOURCE_VISIBILITY,
    CONF_TOKEN,
    DEFAULT_PORT,
    DOMAIN,
)
from .source_model import build_physical_inventory
from .source_mapping import (
    CONTROL_ADAPTERS,
    apply_visibility_action,
    build_unique_source_rows,
    conservative_match,
    default_adapter,
    visibility_key,
    visibility_value,
)


async def _validate(hass: HomeAssistant, data: dict[str, Any]) -> list[dict[str, Any]]:
    client = Control4BridgeClient(
        async_get_clientsession(hass), data[CONF_HOST], data[CONF_PORT], data[CONF_TOKEN]
    )
    exposed = await client.get_rooms()
    try:
        return await client.get_system_rooms()
    except Control4BridgeError:
        return exposed


class DPSControl4ConfigFlow(config_entries.ConfigFlow, domain=DOMAIN):
    """Set up one bridge while retaining the driver's HA exposure defaults."""

    VERSION = 4

    def __init__(self) -> None:
        self._connection: dict[str, Any] = {}
        self._rooms: list[dict[str, Any]] = []
        self._license_status: dict[str, Any] = {}

    def _client(self) -> Control4BridgeClient:
        return Control4BridgeClient(async_get_clientsession(self.hass),
            self._connection[CONF_HOST], self._connection[CONF_PORT], self._connection[CONF_TOKEN])

    async def async_step_user(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        errors: dict[str, str] = {}
        if user_input is not None:
            try:
                self._connection = dict(user_input)
                self._license_status = await self._client().get_license()
                if self._license_status.get("valid") is not True:
                    return await self.async_step_license()
                self._rooms = await _validate(self.hass, self._connection)
            except Control4BridgeUpgradeRequired:
                errors["base"] = "driver_upgrade_required"
            except Control4BridgeAuthError:
                errors["base"] = "invalid_auth"
            except Control4BridgeConnectionError:
                errors["base"] = "cannot_connect"
            except Exception:  # Home Assistant requires unknown failures to be recoverable.
                errors["base"] = "unknown"
            else:
                self._connection = user_input
                await self.async_set_unique_id(
                    f"{user_input[CONF_HOST]}:{user_input[CONF_PORT]}"
                )
                self._abort_if_unique_id_configured()
                data = {
                    **self._connection,
                    CONF_ROOMS: [str(room["id"]) for room in self._rooms if room.get("id") is not None],
                }
                return self.async_create_entry(title="DP-Solutions Control4", data=data)

        return self.async_show_form(
            step_id="user",
            data_schema=vol.Schema(
                {
                    vol.Required(CONF_HOST): str,
                    vol.Required(CONF_PORT, default=DEFAULT_PORT): int,
                    vol.Required(CONF_TOKEN): str,
                }
            ),
            errors=errors,
        )

    async def async_step_license(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Accept a key issued privately by DP-Solutions; never generate one in HA."""
        errors: dict[str, str] = {}
        try:
            client = self._client()
            if user_input is not None:
                await client.activate_license(user_input["license_key"])
            self._license_status = await client.get_license()
            if self._license_status.get("valid") is True:
                if self.context.get("source") == "reauth":
                    return self.async_update_reload_and_abort(self._get_reauth_entry())
                # Resume the normal entry creation path and preserve bridge unique IDs.
                return await self.async_step_user(dict(self._connection))
            if user_input is not None:
                errors["base"] = "invalid_license"
        except Control4BridgeLicenseError:
            errors["base"] = "invalid_license"
        except Control4BridgeUpgradeRequired:
            errors["base"] = "driver_upgrade_required"
        except Control4BridgeAuthError:
            errors["base"] = "invalid_auth"
        except Control4BridgeError:
            errors["base"] = "cannot_connect"
        return self.async_show_form(
            step_id="license",
            data_schema=vol.Schema({vol.Required("license_key"): str}),
            description_placeholders={
                "request_code": str(self._license_status.get("request_code", "Unavailable — check the controller driver")),
                "status": str(self._license_status.get("status", "Activation required")),
            },
            errors=errors,
        )

    async def async_step_reauth(self, entry_data: dict[str, Any]) -> FlowResult:
        self._connection = dict(entry_data)
        return await self.async_step_license()

    @staticmethod
    @callback
    def async_get_options_flow(config_entry: ConfigEntry) -> "DPSControl4OptionsFlow":
        """Create the companion-source options flow."""
        return DPSControl4OptionsFlow()


class DPSControl4OptionsFlow(OptionsFlow):
    """Native management menu for room-specific source presentation."""

    def __init__(self) -> None:
        self._room_id: str | None = None
        self._room_name = ""
        self._source_key = ""
        self._source_name = ""
        self._source_base_name = ""
        self._kind = "watch"
        self._mode = "both"
        self._pending_options: dict[str, Any] = {}
        self._diagnostic_sources: list[dict[str, Any]] = []
        self._diagnostic_source: dict[str, Any] = {}
        self._mapping_fields: dict[str, tuple[str, str]] = {}
        self._mapping_candidates: dict[str, dict[str, Any]] = {}

    def _rooms(self) -> list[dict[str, Any]]:
        coordinator = self.hass.data.get(DOMAIN, {}).get(self.config_entry.entry_id)
        return list(coordinator.available_rooms.values()) if coordinator else []

    @staticmethod
    def _visibility_key(room_id: str, kind: str, proxy_id: str | int) -> str:
        return visibility_key(room_id, kind, proxy_id)

    @staticmethod
    def _visibility_value(values: dict[str, Any], room_id: str, kind: str, proxy_id: str | int) -> bool:
        return visibility_value(values, room_id, kind, proxy_id)

    async def async_step_init(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Show the integration's Configure management menu."""
        return self.async_show_menu(
            step_id="init",
            menu_options=[
                "license",
                "rooms",
                "source_mapping",
                "tunein_favourites",
                "refresh_control4",
                "diagnostics",
            ],
        )

    async def async_step_license(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Show the request and replace an existing licence without losing options."""
        data = self.config_entry.data
        client = Control4BridgeClient(async_get_clientsession(self.hass),
            data[CONF_HOST], data[CONF_PORT], data[CONF_TOKEN])
        errors: dict[str, str] = {}
        status: dict[str, Any] = {}
        try:
            if user_input and user_input.get("license_key", "").strip():
                await client.activate_license(user_input["license_key"])
                await client.require_license()
                return self.async_create_entry(data=dict(self.config_entry.options))
            status = await client.get_license()
        except Control4BridgeLicenseError:
            errors["base"] = "invalid_license"
            status = await client.get_license()
        except Control4BridgeUpgradeRequired:
            errors["base"] = "driver_upgrade_required"
        except Control4BridgeError:
            errors["base"] = "cannot_connect"
        return self.async_show_form(step_id="license",
            data_schema=vol.Schema({vol.Optional("license_key"): str}), errors=errors,
            description_placeholders={"request_code": str(status.get("request_code", "Unavailable")),
                "status": str(status.get("status", "Unavailable"))})

    def _ha_device_candidates(self) -> list[dict[str, Any]]:
        """Build friendly registry candidates while retaining media-player and remote entities."""
        devices, entities = dr.async_get(self.hass), er.async_get(self.hass)
        result: list[dict[str, Any]] = []
        for device in devices.devices.values():
            related = [entry for entry in entities.entities.values() if entry.device_id == device.id and entry.domain in ("media_player", "remote") and entry.disabled_by is None]
            if not related: continue
            media = next((entry.entity_id for entry in related if entry.domain == "media_player"), None)
            remote = next((entry.entity_id for entry in related if entry.domain == "remote"), None)
            names = [device.name_by_user, device.name, device.model, device.manufacturer]
            names.extend(entry.name or entry.original_name or entry.entity_id for entry in related)
            clean_names = [name for name in names if name]
            result.append({"device_id": device.id, "name": device.name_by_user or device.name or next(iter(clean_names), device.id), "names": clean_names, "media_player": media, "remote": remote})
        return result

    async def async_step_source_mapping(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Configure mapping and visibility for every unique kind/proxy source."""
        rows = build_unique_source_rows(self._rooms())
        if not rows: return self.async_abort(reason="no_sources")
        current = dict(self.config_entry.options.get(CONF_SOURCE_MAPPINGS, {}))
        current_visibility = dict(self.config_entry.options.get(CONF_SOURCE_VISIBILITY, {}))
        candidates = self._ha_device_candidates()
        self._mapping_candidates = {item["device_id"]: item for item in candidates}
        if user_input is not None:
            updated: dict[str, dict[str, Any]] = {
                key: dict(value) for key, value in current.items()
            }
            visibility = dict(current_visibility)
            auto_match = bool(user_input.get("auto_match"))
            visibility_action = str(user_input.get("visibility_action", "keep"))
            for field, (key, field_type) in self._mapping_fields.items():
                if field_type == "visibility":
                    visibility[key] = bool(user_input.get(field, True))
                    continue
                updated.setdefault(key, dict(current.get(key, {})))
                if field_type == "target":
                    device_id = user_input.get(field)
                    if device_id and (target := self._mapping_candidates.get(device_id)):
                        updated[key].update({name: target.get(name) for name in ("device_id", "name", "media_player", "remote") if target.get(name)})
                    elif not device_id:
                        for name in ("device_id", "name", "media_player", "remote"): updated[key].pop(name, None)
                elif field_type == "adapter":
                    updated[key]["adapter"] = str(user_input.get(field, "auto"))
            assignment_keys = [
                self._visibility_key(room["id"], row["kind"], row["proxy_id"])
                for row in rows for room in row["available_rooms"]
            ]
            reset_keys = [
                key
                for row in rows
                for key in (
                    row["key"],
                    *(f'{room["id"]}|{row["kind"]}|{row["proxy_id"]}' for room in row["available_rooms"]),
                )
            ]
            visibility = apply_visibility_action(
                visibility, assignment_keys, visibility_action, reset_keys
            )
            if auto_match:
                for row in rows:
                    if updated.get(row["key"], {}).get("device_id"): continue
                    if target := conservative_match(row, candidates):
                        updated.setdefault(row["key"], {}).update({name: target.get(name) for name in ("device_id", "name", "media_player", "remote") if target.get(name)})
                        updated[row["key"]]["adapter"] = default_adapter(row, target)
            self._pending_options = dict(self.config_entry.options)
            self._pending_options[CONF_SOURCE_MAPPINGS] = {key: value for key, value in updated.items() if value.get("device_id") or value.get("adapter") not in (None, "auto")}
            self._pending_options[CONF_SOURCE_VISIBILITY] = visibility
            row_names = {row["key"]: row["name"] for row in rows}
            confirmed = [f'{row_names.get(key, key)} → {value.get("name", "no HA device")} ({value.get("adapter", "auto")})' for key, value in updated.items() if value.get("device_id")]
            self._room_name = "All rooms"; self._source_name = "; ".join(confirmed) or "No mapped sources"
            return await self.async_step_save()

        schema: dict[Any, Any] = {
            vol.Optional("auto_match", default=False): BooleanSelector(),
            vol.Required("visibility_action", default="keep"): SelectSelector(
                SelectSelectorConfig(
                    options=[
                        {"value": "keep", "label": "Keep individual choices"},
                        {"value": "show_all", "label": "Show all"},
                        {"value": "hide_all", "label": "Hide all"},
                        {"value": "reset", "label": "Reset visibility"},
                    ],
                    multiple=False,
                )
            ),
        }
        self._mapping_fields = {}
        for index, row in enumerate(rows):
            room_names = ", ".join(room["name"] for room in row["available_rooms"])
            configured = current.get(row["key"], {})
            resolved = self._mapping_candidates.get(configured.get("device_id"), {})
            media = resolved.get("media_player") or configured.get("media_player") or "not resolved"
            remote = resolved.get("remote") or configured.get("remote") or "not resolved"
            device_name = resolved.get("name") or configured.get("name") or "unmapped"
            label = f'{row["kind"].upper()} • {row["name"]} [{row["proxy_id"]}] • {room_names} • {row["classification"].replace("_", " ")} • Device: {device_name} • Media: {media} • Remote: {remote}'
            target_field, adapter_field = (
                f"{label} — HA device",
                f"{label} — Control adapter",
            )
            self._mapping_fields[target_field] = (row["key"], "target")
            self._mapping_fields[adapter_field] = (row["key"], "adapter")
            target_marker = vol.Optional(target_field, default=configured["device_id"]) if configured.get("device_id") else vol.Optional(target_field)
            schema[target_marker] = DeviceSelector(DeviceSelectorConfig(entity=EntityFilterSelectorConfig(domain=["media_player", "remote"])))
            schema[vol.Required(adapter_field, default=configured.get("adapter", "auto"))] = SelectSelector(SelectSelectorConfig(options=list(CONTROL_ADAPTERS), multiple=False))
            for room in row["available_rooms"]:
                visibility_key = self._visibility_key(room["id"], row["kind"], row["proxy_id"])
                visibility_field = f'{label} — Visible in {room["name"]}'
                self._mapping_fields[visibility_field] = (visibility_key, "visibility")
                schema[vol.Required(
                    visibility_field,
                    default=self._visibility_value(current_visibility, room["id"], row["kind"], row["proxy_id"]),
                )] = BooleanSelector()
        return self.async_show_form(step_id="source_mapping", data_schema=vol.Schema(schema), description_placeholders={"sources": str(len(rows))})

    async def async_step_sources_devices(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        self._mode = "both"
        return await self.async_step_room(user_input)

    async def async_step_media_players(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        self._mode = "media"
        return await self.async_step_room(user_input)

    async def async_step_rooms(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Enable or disable discovered rooms without exposing IDs."""
        rooms = sorted(self._rooms(), key=lambda room: str(room.get("name", "")).lower())
        if not rooms:
            return self.async_abort(reason="no_rooms")
        current = self.config_entry.options.get(CONF_ENABLED_ROOMS)
        if current is None:
            marked = [str(room["id"]) for room in rooms if room.get("ha_exposed")]
            current = marked or [str(room["id"]) for room in rooms]
        if user_input is not None:
            options = dict(self.config_entry.options)
            options[CONF_ENABLED_ROOMS] = [str(value) for value in user_input.get("enabled_rooms", [])]
            return self.async_create_entry(data=options)
        return self.async_show_form(
            step_id="rooms",
            data_schema=vol.Schema(
                {
                    vol.Required("enabled_rooms", default=current): SelectSelector(
                        SelectSelectorConfig(
                            options=[{"value": str(room["id"]), "label": room.get("name", "Control4 room")} for room in rooms],
                            multiple=True,
                        )
                    )
                }
            ),
        )

    async def async_step_room(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Choose a room without exposing its technical ID in the label."""
        rooms = self._rooms()
        if user_input is not None:
            self._room_id = str(user_input["room"])
            room = next((item for item in rooms if str(item.get("id")) == self._room_id), None)
            if not room:
                return self.async_abort(reason="room_unavailable")
            self._room_name = str(room.get("name", "Control4 room"))
            return await self.async_step_kind()
        options = [
            {"value": str(room["id"]), "label": room.get("name", str(room["id"]))}
            for room in rooms
            if room.get("id") is not None
        ]
        if not options:
            return self.async_abort(reason="no_rooms")
        return self.async_show_form(
            step_id="room",
            data_schema=vol.Schema(
                {
                    vol.Required("room"): SelectSelector(
                        SelectSelectorConfig(options=options, multiple=False)
                    )
                }
            ),
        )

    async def async_step_kind(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Choose Watch or Listen before showing sources."""
        if user_input is not None:
            self._kind = str(user_input["kind"])
            return await self.async_step_source()
        return self.async_show_form(
            step_id="kind",
            data_schema=vol.Schema(
                {
                    vol.Required("kind", default="watch"): SelectSelector(
                        SelectSelectorConfig(
                            options=[{"value": "watch", "label": "Watch"}, {"value": "listen", "label": "Listen"}],
                            multiple=False,
                        )
                    )
                }
            ),
            description_placeholders={"room": self._room_name},
        )

    def _source_rows(self) -> list[dict[str, str]]:
        room = next((item for item in self._rooms() if str(item.get("id")) == self._room_id), None)
        if not room:
            return []
        coordinator = self.hass.data.get(DOMAIN, {}).get(self.config_entry.entry_id)
        rows: list[dict[str, str]] = []
        for kind in (self._kind,):
            sources = coordinator.display_sources(self._room_id, kind, visible_only=False) if coordinator else room.get("sources", {}).get(kind, [])
            for source in sources:
                device_id = source.get("device_id")
                if device_id in (None, "", 0, "0"):
                    continue
                source_name = str(source.get("name", device_id))
                key = f"{self._room_id}|{kind}|{device_id}"
                rows.append({
                    "key": key, "name": source_name, "kind": kind,
                    "base_name": str(source.get("control4_name") or source_name),
                })
        return rows

    async def async_step_source(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Choose one source using readable room/source labels."""
        rows = self._source_rows()
        if user_input is not None:
            self._source_key = str(user_input["source"])
            row = next((item for item in rows if item["key"] == self._source_key), None)
            if not row:
                return self.async_abort(reason="source_unavailable")
            self._source_name = row["name"]
            self._source_base_name = row["base_name"]
            return await self.async_step_edit_source()
        if not rows:
            return self.async_abort(reason="no_sources")
        return self.async_show_form(
            step_id="source",
            data_schema=vol.Schema(
                {
                    vol.Required("source"): SelectSelector(
                        SelectSelectorConfig(
                            options=[
                                {"value": row["key"], "label": f'{row["kind"].title()} — {row["name"]}'}
                                for row in rows
                            ],
                            multiple=False,
                        )
                    )
                }
            ),
            description_placeholders={"room": self._room_name},
        )

    async def async_step_edit_source(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Edit one alias and/or optional media-player association."""
        mappings = dict(self.config_entry.options.get(CONF_COMPANION_MAPPINGS, {}))
        aliases = dict(self.config_entry.options.get(CONF_SOURCE_ALIASES, {}))
        visibility = dict(self.config_entry.options.get(CONF_SOURCE_VISIBILITY, {}))
        schema: dict[Any, Any] = {}
        if self._mode in ("both", "name"):
            schema[
                vol.Required(
                    "friendly_name",
                    description={"suggested_value": aliases.get(self._source_key, self._source_name)},
                )
            ] = TextSelector(TextSelectorConfig())
        if self._mode in ("both", "media"):
            marker = vol.Optional("companion_entity")
            if mappings.get(self._source_key):
                marker = vol.Optional(
                    "companion_entity",
                    description={"suggested_value": mappings[self._source_key]},
                )
            schema[marker] = EntitySelector(EntitySelectorConfig(domain="media_player"))
        if self._mode == "both":
            proxy_id = self._source_key.rsplit("|", 1)[-1]
            schema[vol.Required(
                "visible",
                default=self._visibility_value(visibility, self._room_id, self._kind, proxy_id),
            )] = BooleanSelector()
        if user_input is not None:
            if self._mode in ("both", "name"):
                friendly_name = str(user_input.get("friendly_name", "")).strip()
                if friendly_name and friendly_name != self._source_base_name:
                    aliases[self._source_key] = friendly_name
                else:
                    aliases.pop(self._source_key, None)
            if self._mode in ("both", "media"):
                companion = user_input.get("companion_entity")
                if companion:
                    mappings[self._source_key] = companion
                else:
                    mappings.pop(self._source_key, None)
            if self._mode == "both":
                visibility_key = self._visibility_key(self._room_id, self._kind, self._source_key.rsplit("|", 1)[-1])
                visibility[visibility_key] = bool(user_input.get("visible"))
            self._pending_options = dict(self.config_entry.options)
            self._pending_options[CONF_COMPANION_MAPPINGS] = mappings
            self._pending_options[CONF_SOURCE_ALIASES] = aliases
            self._pending_options[CONF_SOURCE_VISIBILITY] = visibility
            return await self.async_step_save()
        return self.async_show_form(
            step_id="edit_source",
            data_schema=vol.Schema(schema),
            description_placeholders={
                "room": self._room_name,
                "source": self._source_name,
                "control4_source": self._source_base_name,
                "kind": self._kind.title(),
            },
        )

    async def async_step_save(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Confirm and persist the selected source mapping."""
        if user_input is not None and user_input.get("confirm"):
            return self.async_create_entry(data=self._pending_options)
        return self.async_show_form(
            step_id="save",
            data_schema=vol.Schema({vol.Required("confirm", default=True): BooleanSelector()}),
            description_placeholders={"room": self._room_name, "source": self._source_name},
        )

    async def async_step_refresh_control4(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Request a documented-binding topology refresh from Control4."""
        errors: dict[str, str] = {}
        if user_input is not None and user_input.get("confirm"):
            coordinator = self.hass.data.get(DOMAIN, {}).get(self.config_entry.entry_id)
            try:
                await coordinator.async_refresh_inventory()
            except Exception:
                errors["base"] = "refresh_failed"
            else:
                return self.async_create_entry(data=dict(self.config_entry.options))
        return self.async_show_form(
            step_id="refresh_control4",
            data_schema=vol.Schema({vol.Required("confirm", default=True): BooleanSelector()}),
            errors=errors,
        )

    async def async_step_tunein_favourites(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Choose a room and display its configured TuneIn favourites."""
        rooms = self._rooms()
        if user_input is not None:
            self._room_id = str(user_input["room"])
            room = next((item for item in rooms if str(item.get("id")) == self._room_id), None)
            if not room:
                return self.async_abort(reason="room_unavailable")
            self._room_name = str(room.get("name", "Control4 room"))
            return await self.async_step_tunein_list()
        return self.async_show_form(
            step_id="tunein_favourites",
            data_schema=vol.Schema(
                {
                    vol.Required("room"): SelectSelector(
                        SelectSelectorConfig(
                            options=[{"value": str(room["id"]), "label": room.get("name", "Control4 room")} for room in rooms],
                            multiple=False,
                        )
                    )
                }
            ),
        )

    async def async_step_tunein_list(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        room = next((item for item in self._rooms() if str(item.get("id")) == self._room_id), {})
        favourites = [item for item in room.get("favourites", []) if str(item.get("provider", "")).lower() == "tunein"]
        if user_input is not None:
            return self.async_create_entry(data=dict(self.config_entry.options))
        names = ", ".join(str(item.get("name")) for item in favourites) or "No configured TuneIn favourites"
        return self.async_show_form(
            step_id="tunein_list",
            data_schema=vol.Schema({vol.Required("done", default=True): BooleanSelector()}),
            description_placeholders={"room": self._room_name, "favourites": names},
        )

    async def async_step_diagnostics(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Show a compact source inventory without changing configuration."""
        rooms = self._rooms()
        watch = sum(len(room.get("sources", {}).get("watch", [])) for room in rooms)
        listen = sum(len(room.get("sources", {}).get("listen", [])) for room in rooms)
        mappings = len(self.config_entry.options.get(CONF_COMPANION_MAPPINGS, {}))
        aliases = len(self.config_entry.options.get(CONF_SOURCE_ALIASES, {}))
        visible = len(self.config_entry.options.get(CONF_SOURCE_VISIBILITY, {}))
        physical_watch = len({str(source.get("physical_source_id") or source.get("device_id")) for room in rooms for source in room.get("sources", {}).get("watch", [])})
        physical_listen = len({str(source.get("physical_source_id") or source.get("device_id")) for room in rooms for source in room.get("sources", {}).get("listen", [])})
        if user_input is not None:
            selected = user_input.get("source")
            if selected:
                self._diagnostic_source = next(
                    (source for source in self._diagnostic_sources if str(source.get("physical_source_id")) == str(selected)),
                    {},
                )
                if self._diagnostic_source:
                    return await self.async_step_diagnostic_source()
            return self.async_create_entry(data=dict(self.config_entry.options))
        coordinator = self.hass.data.get(DOMAIN, {}).get(self.config_entry.entry_id)
        try:
            inventory = await coordinator.client.get_physical_sources() if coordinator else {}
            self._diagnostic_sources = list(inventory.get("physical_sources", []))
        except Exception:
            assignments = []
            for room in rooms:
                for kind in ("watch", "listen"):
                    for source in room.get("sources", {}).get(kind, []):
                        assignments.append({**source, "room_id": room.get("id"), "room_name": room.get("name"), "source_kind": kind})
            self._diagnostic_sources = build_physical_inventory(assignments)
        schema: dict[Any, Any] = {vol.Required("done", default=True): BooleanSelector()}
        if self._diagnostic_sources:
            schema[vol.Optional("source")] = SelectSelector(
                SelectSelectorConfig(
                    options=[
                        {
                            "value": str(source.get("physical_source_id")),
                            "label": f'{source.get("control4_name") or source.get("name") or "Source"} — '
                            f'{str(source.get("classification", "unknown")).replace("_", " ").title()} — '
                            f'{len(source.get("available_rooms", []))} rooms',
                        }
                        for source in self._diagnostic_sources
                    ],
                    multiple=False,
                )
            )
        return self.async_show_form(
            step_id="diagnostics",
            data_schema=vol.Schema(schema),
            description_placeholders={
                "rooms": str(len(rooms)), "watch": str(watch), "listen": str(listen),
                "mappings": str(mappings), "aliases": str(aliases), "visibility": str(visible),
                "physical_watch": str(physical_watch), "physical_listen": str(physical_listen),
            },
        )

    async def async_step_diagnostic_source(self, user_input: dict[str, Any] | None = None) -> FlowResult:
        """Show a readable physical source and its room assignments without proxy-ID soup."""
        if user_input is not None:
            return self.async_create_entry(data=dict(self.config_entry.options))
        source = self._diagnostic_source
        assignments = source.get("assignments", [])
        routable = sum(1 for assignment in assignments if assignment.get("routable"))
        provenance = sorted({
            origin
            for assignment in assignments
            for origin, present in (assignment.get("provenance") or {}).items()
            if present
        })
        rooms = ", ".join(str(room.get("name")) for room in source.get("available_rooms", [])) or "None"
        return self.async_show_form(
            step_id="diagnostic_source",
            data_schema=vol.Schema({vol.Required("done", default=True): BooleanSelector()}),
            description_placeholders={
                "source": str(source.get("control4_name") or source.get("name") or "Source"),
                "classification": str(source.get("classification", "unknown")).replace("_", " ").title(),
                "rooms": rooms,
                "routes": f"{routable}/{len(assignments)} assignments routable",
                "provenance": ", ".join(value.replace("_", " ").title() for value in provenance) or "Unknown",
            },
        )
