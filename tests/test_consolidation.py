"""Regression tests for the consolidated HA mapping, media and driver UI model."""
from pathlib import Path
import importlib.util
from types import SimpleNamespace
from xml.etree import ElementTree as ET
import re

ROOT = Path(__file__).parents[1]

def load(name):
    path = ROOT / "custom_components" / "dps_control4" / f"{name}.py"
    spec = importlib.util.spec_from_file_location(name, path); module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module); return module

def test_unique_mapping_key_and_shared_rooms():
    m = load("source_mapping")
    rooms = [
        {"id": 1, "name": "Garage", "sources": {"watch": [{"device_id": 2575, "name": "Apple TV"}], "listen": []}},
        {"id": 2, "name": "Kitchen", "sources": {"watch": [{"device_id": 2575, "name": "Apple TV"}], "listen": []}},
    ]
    rows = m.build_unique_source_rows(rooms)
    assert len(rows) == 1 and rows[0]["key"] == "watch:2575"
    assert [room["name"] for room in rows[0]["available_rooms"]] == ["Garage", "Kitchen"]

def test_watch_and_listen_same_proxy_are_distinct():
    m = load("source_mapping")
    room = {"id": 1, "name": "Garage", "sources": {kind: [{"device_id": 99, "name": "Receiver"}] for kind in ("watch", "listen")}}
    assert [row["key"] for row in m.build_unique_source_rows([room])] == ["watch:99", "listen:99"]

def test_visibility_upgrade_without_existing_options_defaults_visible():
    m = load("source_mapping")
    assert m.visibility_value({}, 1063, "watch", 2579) is True
    assert m.visibility_value({"watch:2579": False}, 1063, "watch", 2579) is False
    assert m.visibility_value({"1063|watch|2579": False}, 1063, "watch", 2579) is False
    assert m.visibility_value({"1063:watch:2579": True}, 1063, "watch", 2579) is True

def test_visibility_bulk_actions_preserve_unrelated_and_reset_all_key_formats():
    m = load("source_mapping")
    keys = ["1063:watch:2579", "1063:listen:849"]
    original = {"unrelated:option": "keep", "watch:2579": False, "1063|listen|849": False}
    shown = m.apply_visibility_action(original, keys, "show_all")
    assert all(shown[key] is True for key in keys) and shown["unrelated:option"] == "keep"
    hidden = m.apply_visibility_action(original, keys, "hide_all")
    assert all(hidden[key] is False for key in keys) and hidden["unrelated:option"] == "keep"
    reset = m.apply_visibility_action(
        {**original, **{key: False for key in keys}}, keys, "reset",
        ["watch:2579", "1063|listen|849"],
    )
    assert reset == {"unrelated:option": "keep"}

def test_source_mapping_save_starts_from_existing_mapping_options():
    flow = (ROOT / "custom_components" / "dps_control4" / "config_flow.py").read_text()
    assert "key: dict(value) for key, value in current.items()" in flow
    assert "self._pending_options = dict(self.config_entry.options)" in flow

def test_auto_match_is_conservative_and_ambiguous_match_is_rejected():
    m = load("source_mapping"); source = {"name": "Apple TV"}
    exact = {"device_id": "a", "name": "Garage Apple TV", "names": ["Apple TV"]}
    assert m.conservative_match(source, [exact]) == exact
    assert m.conservative_match(source, [exact, {**exact, "device_id": "b"}]) is None
    assert m.conservative_match(source, [{"device_id": "x", "names": ["Garage"], "area": "Garage"}]) is None

def test_companion_media_precedence_and_xml_never_leaks():
    metadata = load("metadata")
    room = {"selected_source_kind": "watch", "current_media": "<media><title>Control4 title</title><channel>BBC One HD</channel></media>"}
    companion = SimpleNamespace(state="playing", attributes={"media_title": "EastEnders", "media_series_title": "EastEnders"})
    result = metadata.build_current_media(room, "Sky Q", companion)
    assert result["media_title"] == "EastEnders" and result["media_channel"] == "BBC One HD"
    assert "<media>" not in " ".join(str(value) for value in result.values())

def test_tunein_feedback_is_friendly_and_playing():
    metadata = load("metadata")
    room = {"selected_source_kind": "listen", "selected_favourite": "BBC Radio 1Xtra", "current_media": "<media><medSrcDev>849</medSrcDev><station>BBC Radio 1Xtra</station><streamStatus>OK_playing</streamStatus></media>"}
    result = metadata.build_current_media(room, "Digital Media", None)
    assert result["active_source_name"] == "TuneIn"
    assert result["station_name"] == "BBC Radio 1Xtra" and result["playback_state"] == "playing"

def test_driver_levels_and_visibility_contract():
    lua = (ROOT / "control4" / "driver.lua").read_text()
    xml = ET.parse(ROOT / "control4" / "driver.xml").getroot()
    items = [x.text for x in xml.findall("./config/properties/property[name='Diagnostic Level']/items/item")]
    assert items == ["Off", "Standard", "Verbose"]
    assert "function DPSBridgeRuntime.log_standard" in lua and 'DPSBridgeRuntime.diagnostic_level() == "Verbose"' in lua
    visibility = lua.split("function DPSBridgeRuntime.configure_composer_property_visibility()", 1)[1].split("function OnDriverInit", 1)[0]
    assert '"Graph Nodes"' in visibility and '"Diagnostic Source"' in visibility

def test_card_has_no_source_specific_dispatch_logic():
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text()
    assert "available_controls" in card and "control4_remote" in card
    remote_command = card.split("remoteCommand(name){", 1)[1].split("sourceSection(", 1)[0]
    assert "Apple TV" not in remote_command and "Sky Q" not in remote_command and "Onkyo" not in remote_command
    assert "Source Type" not in card and "source-tabs" in card

def test_apple_tv_device_mapping_is_reresolved_from_entity_registry():
    coordinator = (ROOT / "custom_components" / "dps_control4" / "coordinator.py").read_text()
    media = (ROOT / "custom_components" / "dps_control4" / "media_player.py").read_text()
    assert "entry.device_id == device_id_value" in coordinator
    assert 'entry.domain == "remote"' in coordinator and 'result["remote"] = remote' in coordinator
    for field in ("source_mapping_key", "mapped_ha_device_id", "mapped_media_player", "mapped_remote_entity", "resolved_control_adapter", "navigation_capability", "control_capability_reason"):
        assert field in media

def test_apple_tv_remote_controls_render_without_control4_capability():
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text()
    router = (ROOT / "custom_components" / "dps_control4" / "control.py").read_text()
    assert 'Array.isArray(a.available_controls)?a.available_controls:[]' in card and 'a.mapped_remote_entity' in card
    assert "Remote mapping unavailable" in card
    assert 'callService("remote","send_command"' in card
    for command in ("up", "down", "left", "right", "select", "back", "home", "play_pause"):
        assert f'"{command}"' in card
    remote_branch = router.split('if adapter == "home_assistant_remote":', 1)[1].split('if adapter == "home_assistant_media_player":', 1)[0]
    assert '"remote", "send_command"' in remote_branch
    assert "coordinator.client.command" not in remote_branch

def test_mapping_diagnostics_expose_both_companion_entities_and_controls():
    media = (ROOT / "custom_components" / "dps_control4" / "media_player.py").read_text()
    for field in ("source_mapping_diagnostics", "media_player_entity", "remote_entity", "available_controls", "remote_ready"):
        assert field in media

def test_visibility_uses_room_kind_proxy_keys_and_preserves_full_diagnostics():
    flow = (ROOT / "custom_components" / "dps_control4" / "config_flow.py").read_text()
    coordinator = (ROOT / "custom_components" / "dps_control4" / "coordinator.py").read_text()
    mapping = (ROOT / "custom_components" / "dps_control4" / "source_mapping.py").read_text()
    media = (ROOT / "custom_components" / "dps_control4" / "media_player.py").read_text()
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text()
    assert 'return f"{room_id}:{kind}:{proxy_id}"' in mapping
    assert "return visibility_key(room_id, kind, proxy_id)" in flow
    assert 'visibility_key = self._visibility_key(self._room_id, self._kind' in flow
    assert 'self._pending_options[CONF_SOURCE_VISIBILITY] = visibility' in flow
    for action in ('"show_all"', '"hide_all"', '"reset"'):
        assert action in flow
    assert "return visibility_value(" in coordinator
    assert 'f"{room_id}|{kind}|{proxy_id}"' in mapping
    assert "mapping_key(kind, proxy_id)" in mapping
    assert "return True" in mapping
    assert 'display_sources(self.room_id, "watch")' in media
    assert 'kind: self.coordinator.display_sources(self.room_id, kind, visible_only=False)' in media
    assert '"watch_sources": all_sources["watch"]' in media
    assert 'source.visible_in_home_assistant!==false' in card
    for field in ("watch_sources_discovered", "watch_sources_visible", "watch_sources_hidden", "watch_sources_mapped", "listen_sources_discovered", "listen_sources_visible", "listen_sources_hidden", "listen_sources_mapped"):
        assert field in media

def test_control4_top_level_local_limit_has_margin():
    lua = (ROOT / "control4" / "driver.lua").read_text()
    count = 0
    for line in lua.splitlines():
        if re.match(r"^local function\s+\w+", line): count += 1; continue
        match = re.match(r"^local\s+(.+?)(?:\s*=|$)", line)
        if match: count += sum(bool(re.fullmatch(r"[A-Za-z_]\w*", item.strip())) for item in match.group(1).split(","))
    assert count <= 180

def test_standard_keeps_favourite_editor_visible_and_hides_engineering_fields():
    lua = (ROOT / "control4" / "driver.lua").read_text()
    visibility = lua.split("function DPSBridgeRuntime.configure_composer_property_visibility()", 1)[1].split("function OnDriverInit", 1)[0]
    advanced = visibility.split("local advanced_only", 1)[1]
    for name in ("Diagnostic Source", "Graph Nodes", "AV Graph Edges", "Topology Routes", "Active SSE Clients"):
        assert f'"{name}"' in advanced
    for name in ("Favourite Selection", "Favourite Name", "Favourite Provider", "Favourite Provider ID"):
        assert f'"{name}"' not in advanced
