"""Static build-contract tests that do not require a Control4 controller or HA runtime."""

from __future__ import annotations

import hashlib
import json
import re
import zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).parents[1]
INTEGRATION = ROOT / "custom_components" / "dps_control4"
DRIVER = ROOT / "control4"
EXPECTED_ACTIONS = {
    "Start Bridge": "START_BRIDGE",
    "Stop Bridge": "STOP_BRIDGE",
    "Test Listener": "TEST_LISTENER",
    "Dump Diagnostics": "DUMP_DIAGNOSTICS",
    "List Rooms": "LIST_ROOMS",
    "Refresh Source Topology": "REFRESH_SOURCE_TOPOLOGY",
    "Add Exposed Room": "ADD_EXPOSED_ROOM",
    "Remove Exposed Room": "REMOVE_EXPOSED_ROOM",
    "Expose All Rooms": "EXPOSE_ALL_ROOMS",
    "Expose Rooms With Media": "EXPOSE_ROOMS_WITH_MEDIA",
    "Remove All Exposed Rooms": "REMOVE_ALL_EXPOSED_ROOMS",
    "List Exposed Rooms": "LIST_EXPOSED_ROOMS",
    "Add Source Assignment": "ADD_SOURCE_ASSIGNMENT",
    "Remove Source Assignment": "REMOVE_SOURCE_ASSIGNMENT",
    "List Source Assignments": "LIST_SOURCE_ASSIGNMENTS",
    "Trace Source Decision": "TRACE_SOURCE_DECISION",
    "Forget Site Discovery State": "FORGET_SITE_DISCOVERY_STATE",
    "Add Favourite": "ADD_FAVOURITE",
    "Update Favourite": "UPDATE_FAVOURITE",
    "Remove Favourite": "REMOVE_FAVOURITE",
    "List Favourites": "LIST_FAVOURITES",
}


def test_manifest_contract() -> None:
    manifest = json.loads((INTEGRATION / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["domain"] == "dps_control4"
    assert manifest["config_flow"] is True
    assert manifest["iot_class"] == "local_push"
    assert manifest["version"] == "0.9.6"


def test_expected_platforms_exist() -> None:
    for filename in ("media_player.py", "select.py", "button.py", "sensor.py", "config_flow.py"):
        assert (INTEGRATION / filename).is_file()


def test_driver_uses_authenticated_server_and_sse() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "C4:CreateServer" in source
    assert 'headers["authorization"] == "Bearer " .. expected' in source
    assert "text/event-stream" in source
    assert "C4:RegisterVariableListener" in source


def test_driver_uses_supported_room_selection_commands() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert '"SELECT_VIDEO_DEVICE"' in source
    assert '"SELECT_AUDIO_DEVICE"' in source
    assert '"ROOM_OFF"' in source


def test_control4_archive_name_matches_custom_proxy() -> None:
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert "<proxy>dps_control4_bridge</proxy>" in xml
    assert (DRIVER / "dps_control4_bridge.c4z").stem == "dps_control4_bridge"


def test_runtime_diagnostic_actions_exist() -> None:
    root = ET.parse(DRIVER / "driver.xml").getroot()
    declared = {
        action.findtext("name"): action.findtext("command")
        for action in root.findall("./config/actions/action")
    }
    assert declared == EXPECTED_ACTIONS
    assert [action.findtext("sort_order") for action in root.findall("./config/actions/action")] == [
        *[str(value) for value in range(21)]
    ]


def test_runtime_diagnostic_actions_exist_in_built_c4z() -> None:
    with zipfile.ZipFile(DRIVER / "dps_control4_bridge.c4z") as archive:
        root = ET.fromstring(archive.read("driver.xml"))
    declared = {
        action.findtext("name"): action.findtext("command")
        for action in root.findall("./config/actions/action")
    }
    assert declared == EXPECTED_ACTIONS


def test_runtime_lifecycle_markers_exist() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    for marker in (
        "OnDriverInit entered",
        "OnDriverLateInit entered",
        "property changed:",
        "bridge enable requested",
        "listener create attempt",
        "listener bind attempt",
        "listener started",
        "ERROR:",
    ):
        assert marker in source


def test_composer_lua_output_is_explicitly_enabled() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "C4:AllowExecute(true)" in source
    assert "C4:DebugLog(line)" in source
    assert "C4:ErrorLog" in source


def test_room_selector_uses_supported_dynamic_list_enumeration() -> None:
    root = ET.parse(DRIVER / "driver.xml").getroot()
    xml = ET.tostring(root, encoding="unicode")
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    room_property = next(
        prop for prop in root.findall("./config/properties/property")
        if prop.findtext("name") == "Bridged Room"
    )
    assert room_property.findtext("type") == "DYNAMIC_LIST"
    assert room_property.find("default") is None
    assert room_property.find("items") is None
    assert "<type>ROOM</type>" not in xml
    assert 'C4:GetDevicesByC4iName("roomdevice.c4i")' in source
    assert 'for _, property_name in ipairs({"Bridged Room", "Exposure Room", "Assignment Room"})' in source
    assert 'C4:UpdatePropertyList(property_name, list_string)' in source
    assert 'C4:PersistSetValue("ExplicitExposedRoomsV1"' in source


def test_room_list_population_is_defensive_and_observable() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    for marker in ("ROOM RAW ENTRY =", "ROOM COUNT =", "ROOM LIST =", "DEFAULT ROOM ="):
        assert marker in source
    assert "if #discovered_rooms == 0 then" in source
    assert 'set_status("Error: No rooms discovered")' in source
    assert 'pcall(function() return C4:GetDevicesByC4iName("roomdevice.c4i") end)' in source
    assert 'C4:UpdatePropertyList(property_name, list_string)' in source


def test_v081_visible_diagnostic_properties_exist() -> None:
    root = ET.parse(DRIVER / "driver.xml").getroot()
    properties = {
        prop.findtext("name"): prop
        for prop in root.findall("./config/properties/property")
    }
    for name in ("Driver Version", "Room Discovery Status", "Discovered Rooms", "Selected Room ID", "Last Error"):
        assert properties[name].findtext("readonly") == "true"
    for name in ("Exposed Rooms", "Source Resolution Status", "Favourite Mapping Status"):
        assert properties[name].findtext("readonly") == "true"
    for name in (
        "Last Source Refresh", "Source Refresh Status", "Rooms Scanned", "Watch Sources Found",
        "Listen Sources Found", "Live-learned Sources", "Manual/Legacy Sources", "Effective Sources",
        "Unique Physical Watch Sources", "Unique Physical Listen Sources",
        "Room/Watch Assignments", "Room/Listen Assignments",
        "TuneIn Discovery Status", "Last Favourite Dispatch", "Graph Nodes", "AV Graph Edges",
        "Topology Routes", "Infrastructure Nodes", "Ambiguous Candidates",
        "Unique Physical/Logical Sources",
    ):
        assert properties[name].findtext("readonly") == "true"
    for name in ("Online Media Services Discovered", "Online Media Services"):
        assert properties[name].findtext("readonly") == "true"
    assert properties["Driver Version"].findtext("default") == "0.8.31"
    assert int(root.findtext("version")) > 14


def test_v0811_reset_and_trace_composer_contract() -> None:
    root = ET.parse(DRIVER / "driver.xml").getroot()
    properties = {
        prop.findtext("name"): prop
        for prop in root.findall("./config/properties/property")
    }
    diagnostic = properties["Diagnostic Source"]
    assert diagnostic.findtext("type") == "DYNAMIC_LIST"
    assert diagnostic.findtext("readonly") == "false"
    assert diagnostic.find("default") is None
    assert diagnostic.find("items") is None
    armed = properties["Discovery Reset Armed"]
    assert armed.findtext("type") == "LIST"
    assert [item.text for item in armed.findall("./items/item")] == ["No", "Yes"]
    assert armed.findtext("default") == "No"
    assert armed.findtext("readonly") == "false"
    exposure_armed = properties["Room Exposure Removal Armed"]
    assert exposure_armed.findtext("type") == "LIST"
    assert [item.text for item in exposure_armed.findall("./items/item")] == ["No", "Yes"]
    assert exposure_armed.findtext("default") == "No"


def test_v0811_reset_is_armed_scoped_and_preserves_core_configuration() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    reset = source.split("function DPSBridgeRuntime.forget_site_discovery_state()", 1)[1].split(
        "function ExecuteCommand", 1
    )[0]
    assert 'property_enabled("Discovery Reset Armed", "Yes")' in reset
    assert 'log("Discovery reset refused - not armed")' in reset
    assert 'update_property("Discovery Reset Armed", "No")' in reset
    assert 'C4:PersistSetValue("LearnedSourcesV1"' in reset
    for prop in (
        "Room Source IDs", "Watch Sources", "Listen Sources", "Source Classification Overrides"
    ):
        assert f'update_property("{prop}", "")' in reset
    for marker in (
        "FORGET SITE DISCOVERY STATE - BEGIN",
        "learned assignments cleared = ", "manual assignments cleared = ",
        "legacy source rows cleared = ", "cached topology entries cleared = ",
        "cached room/source relationships cleared = ",
        "legacy favourite ownership rows cleared = ", "provider/source cache cleared = ",
        "FORGET SITE DISCOVERY STATE - COMPLETE", "fresh topology refresh starting",
    ):
        assert marker in reset
    assert "PersistDeleteAll" not in source
    for preserved in (
        "ApiTokenV1", "ExplicitExposedRoomsV1", "Listening Port", "Bridge Enabled",
        "Allowed Client IPv4/CIDR", "Diagnostic Level",
    ):
        assert preserved not in reset
    assert 'update_property("Favourites", table.concat(normalised_favourites, ";"))' in reset
    assert "normalised_favourite_seen" in reset
    assert "reload_room_configuration()" in reset


def test_v0811_trace_reuses_production_classifier_without_writes() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    trace = source.split("function DPSBridgeRuntime.trace_source_decision()", 1)[1].split(
        "function DPSBridgeRuntime.refresh_diagnostic_source_list", 1
    )[0]
    assert "DPSBridgeRuntime.classify_source(" in trace
    assert "decision.classification_input" in trace
    for marker in (
        "SOURCE DECISION TRACE", "device_id=", "device_name=", "driver=",
        "project_device_present=", "binding_provider_present=", "binding_consumer_present=",
        "watch_graph_in=", "watch_graph_out=", "listen_graph_in=", "listen_graph_out=",
        "incoming_watch_edges=", "outgoing_watch_edges=", "upstream_nodes=",
        "downstream_nodes=", "rooms_reached=", "classify_source_result=",
        "classification_confidence=", "selectable=", "candidate_added=",
        "EXACT_REJECTION_BRANCH=", "EXACT_REJECTION_REASON=",
    ):
        assert marker in trace
    for mutation in ("update_property(", "PersistSetValue", "SendToDevice", "CreateServer"):
        assert mutation not in trace


def test_v0811_diagnostic_selector_contains_all_binding_nodes_before_eligibility() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    selector = source.split("function DPSBridgeRuntime.refresh_diagnostic_source_list", 1)[1].split(
        "function DPSBridgeRuntime.forget_site_discovery_state", 1
    )[0]
    assert 'C4:UpdatePropertyList("Diagnostic Source", table.concat(values, ","))' in selector
    assert '" [" .. tostring(device_id) .. "]"' in selector
    assert "for device_id, metadata in pairs(topology_devices)" in selector
    assert "for device_id, provider in pairs(providers)" in selector
    assert "for producer_id, edges in pairs(graph)" in selector
    assert "remember(edge.consumer)" in selector
    assert "for consumer_id, edges in pairs(reverse)" in selector
    assert "remember(edge.producer)" in selector
    assert "classify_source(" not in selector
    refresh = source.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert "DPSBridgeRuntime.refresh_diagnostic_source_list(providers, graph, reverse)" in refresh


def test_room_slug_is_accepted_by_api() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "exposed_by_slug" in source
    assert "find_room(selector, true)" in source


def test_room_api_rejects_unknown_room() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert '"404 Not Found", "room_not_found"' in source


def test_multi_room_exposure_and_independent_feedback() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'C4:PersistGetValue(name)' in source
    assert 'persisted_value("ExplicitExposedRoomsV1")' in source
    assert 'explicit_exposed_ids[room.id] = true' in source
    assert 'explicit_exposed_ids[room.id] = nil' in source
    assert "for _, room in ipairs(exposed_rooms) do send_sse_room(room) end" in source
    assert "local room = discovered_by_id[tonumber(id_device)]" in source


def test_source_ids_are_validated_and_never_placeholder_zero() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "if not device_id or device_id <= 0 then return nil end" in source
    assert "C4:GetDeviceDisplayName(device_id)" in source
    assert '"SELECT_VIDEO_DEVICE"' in source and '"SELECT_AUDIO_DEVICE"' in source
    assert "deviceid = item.device_id" in source


def test_learned_sources_persist_without_mutating_manual_assignments() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'C4:PersistSetValue("LearnedSourcesV1"' in source
    assert 'C4:PersistGetValue("LearnedSourcesV1")' in source
    assert "persist_learned_sources()" in source
    assert 'update_property("Source Resolution Status", status)' in source
    learned = source.split("local function learn_active_source", 1)[1].split("local function current_device_ids", 1)[0]
    assert 'Properties["Room Source IDs"]' not in learned
    assert 'Properties["Watch Sources"]' not in learned


def test_learned_source_persistence_is_versioned_and_migration_safe() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "LEARNED_SOURCE_SCHEMA_VERSION = 2" in source
    assert "decode_persisted_learned_sources" in source
    assert "legacy_delimited" in source and "double_encoded_json" in source
    assert 'C4:PersistSetValue("LearnedSourcesMalformedBackup"' in source
    assert "persisted source schema version=" in source
    assert "persisted source decode result=" in source
    assert "persisted source migrated entries count=" in source
    assert "persisted source invalid entries count=" in source


def test_v0820_remote_commands_use_capability_adapter_before_dispatch() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    for command in ("PLAY", "PAUSE", "STOP", "SKIP_FWD", "SKIP_REV", "PULSE_CHANNEL_UP", "BACK", "MENU"):
        assert f'"{command}"' in source
    assert "resolve_remote_target(room, kind)" in source
    assert "C4:SendToDevice(target.id, command, {})" in source
    branch = source.split("elseif REMOTE_COMMANDS[kind] then", 1)[1].split(
        'return false, "unknown_command"', 1
    )[0]
    assert branch.index("DPSBridgeRuntime.remote_command_adapter(target, kind)") < branch.index(
        "C4:SendToDevice(target.id, command, {})"
    )
    assert 'return false, dispatch_method or "unsupported_command_target"' in branch
    assert "WATCH_ONLY_REMOTE_COMMANDS" in source
    assert 'return nil, "command_not_supported_for_active_source"' in source
    assert "supported_remote_commands_for(selected_kind, selected_item)" in source
    assert 'home = "HOME"' not in source


def test_v0820_remote_adapter_contract_is_driver_capability_based_and_fail_safe() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    adapter = source.split("function DPSBridgeRuntime.remote_command_adapter", 1)[1].split(
        "local function supported_remote_commands_for", 1
    )[0]
    assert "source_item.driver" in adapter and "source_item.proxy_type" in adapter
    assert 'return "satellite_proxy", "C4:SendToDevice"' in adapter
    assert 'return "generic_media_player", "C4:SendToDevice"' in adapter
    assert 'return nil, "unsupported_command_target"' in adapter
    for playback_kind in ("play", "pause", "stop", "next", "previous"):
        assert f'remote_kind == "{playback_kind}"' in adapter
    for navigation_kind in ("left", "right", "up", "down", "select", "menu", "back"):
        assert f'remote_kind == "{navigation_kind}"' not in adapter
    assert "2393" not in adapter and "2579" not in adapter


def test_v0820_remote_trace_and_http_conflict_contract() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    branch = source.split("elseif REMOTE_COMMANDS[kind] then", 1)[1].split(
        'return false, "unknown_command"', 1
    )[0]
    for marker in (
        "source=", "source_driver=", "physical_source_proxy=", "resolved_command_target=",
        "command_adapter=", "command=", "dispatch_method=", "dispatch_duration_ms=",
        "dispatch_result=",
    ):
        assert marker in branch
    assert "DPSBridgeRuntime.command_time_ms()" in branch
    assert 'dispatch_result=rejected:' in branch
    assert '"call_returned"' in branch
    assert 'err == "unsupported_command_target"' in source
    assert 'fail(handle, "409 Conflict", err)' in source


def test_v0820_lifecycle_harness_covers_safe_remote_dispatch() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "satellite LEFT command was not accepted",
        "satellite RIGHT command was not accepted",
        "satellite remote adapter changed the proven direct command target",
        "Generic Media Player LEFT did not fail safely",
        "unsupported Apple TV navigation reached SendToDevice",
        "documented Generic Media Player PLAY was rejected",
        "unknown source command capability did not fail safely",
        "unknown command target reached SendToDevice",
    ):
        assert marker in harness


def test_v0830_provider_style_media_service_precedes_infrastructure_text_filter() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    assert "DPSBridgeRuntime.provider_style_media_service_evidence" in classifier
    assert classifier.index("media_service_driver and provider_style_listen_input and room_route_present") < classifier.index(
        '"switching/storage/distribution infrastructure"'
    )
    assert 'return "media_service", true, "provider-style media service relationship"' in classifier
    assert 'driver_name == "media_service.c4i"' in source
    assert 'kind == "listen" and semantics == "receiver_input_only"' in source
    assert "input_edges > 0 and output_edges == 0" in source


def test_v0830_lifecycle_harness_has_positive_and_negative_media_service_controls() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "routed provider-style media service was rejected as infrastructure",
        "listen_output media-service configuration helper became selectable",
        "audio network infrastructure became selectable",
        "existing non-infrastructure media-service classification regressed",
        "TuneIn classification path changed",
    ):
        assert marker in harness
    assert 'amazon_reason == "provider-style media service relationship"' in harness


def test_v0830_trace_reports_media_service_structural_evidence() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    trace = source.split("function DPSBridgeRuntime.trace_source_decision()", 1)[1].split(
        "function DPSBridgeRuntime.refresh_diagnostic_source_list", 1
    )[0]
    for marker in (
        'log("media_service_driver="',
        'log("provider_style_listen_input="',
        'log("room_route_present="',
    ):
        assert marker in trace


def test_v0824_composer_fallback_uses_documented_numeric_api_after_variables() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    branch = source.split("function DPSBridgeRuntime.dispatch_composer_favourite", 1)[1].split(
        "local function resolve_remote_target", 1
    )[0]
    event_call = branch.index("C4:FireEventByID(1)")
    assert "C4:FireEvent(1)" not in branch
    for variable in (
        "Target Room ID", "Target Room Name", "Provider", "Favourite ID", "Favourite Name",
        "Last Favourite ID", "Last Favourite Name", "Last Favourite Room ID",
        "Last Favourite Room Name", "Last Favourite Provider",
    ):
        assert branch.index(f'C4:SetVariable("{variable}"') < event_call
    assert "C4:SendToDevice" not in branch


def test_v0821_pending_favourite_is_bounded_and_requires_changed_media_identity() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "FAVOURITE_CONFIRMATION_WINDOW_MS = 10000" in source
    assert "expiry_timestamp_ms" in source and "pre_request_media_evidence" in source
    assert "pre_request_selected_proxy" in source and "pre_request_audio_proxy" in source
    assert '"timed_out", "deadline_expired", true' in source
    signal = source.split("function DPSBridgeRuntime.favourite_confirmation_signal", 1)[1].split(
        "function DPSBridgeRuntime.feedback_is_media_identity", 1
    )[0]
    assert "pre_request_media_evidence" in signal
    assert 'return "media_favourite_id"' in signal
    assert 'return "media_favourite_name"' in signal
    assert 'return "media_provider_and_favourite_id"' in signal
    confirmation = source.split("local function room_state", 1)[1].split(
        "local function system_room_payload", 1
    )[0]
    assert "DPSBridgeRuntime.feedback_is_media_identity(room)" in confirmation
    assert "selected_id == 100002" not in confirmation
    for marker in (
        "favourite_request_id=", "dispatch_timestamp=", "confirmation_deadline=",
        "confirmation_signal=", "confirmation_latency_ms=", "confirmation_result=", "timeout=",
    ):
        assert marker in source


def test_v0821_tunein_feedback_diagnostics_are_explicit_and_defensive() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "[1056] = \"Undocumented room variable\"" in source
    assert "pcall(function() C4:RegisterVariableListener(room.id, variable_id) end)" in source
    callback = source.split("function OnWatchedVariableChanged", 1)[1].split(
        "local function environment_value", 1
    )[0]
    for marker in (
        "TUNEIN ROOM FEEDBACK", "variable_id=", "variable_meaning=", "old_value=", "new_value=",
        "selected_proxy=", "audio_proxy=", "room_state=", "media_provider=", "media_station=",
        "media_title=", "media_id=",
    ):
        assert marker in callback


def test_v0821_manual_global_favourite_editor_and_api_contract() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    root = ET.parse(DRIVER / "driver.xml").getroot()
    actions = {item.findtext("name") for item in root.findall("./config/actions/action")}
    assert {"Add Favourite", "Update Favourite", "Remove Favourite", "List Favourites"} <= actions
    properties = {item.findtext("name"): item for item in root.findall("./config/properties/property")}
    assert properties["Favourite Selection"].findtext("type") == "DYNAMIC_LIST"
    for name in ("Favourite Name", "Favourite Provider", "Favourite Provider ID", "Favourite Subtitle"):
        assert properties[name].findtext("readonly") == "false"
    assert "function DPSBridgeRuntime.add_favourite_action" in source
    assert "function DPSBridgeRuntime.update_favourite_action" in source
    assert "function DPSBridgeRuntime.remove_favourite_action" in source
    assert "function DPSBridgeRuntime.list_favourites_action" in source
    assert 'control_method = "composer_fallback"' in source
    assert 'availability = "unrouted"' in source
    assert "favourite.provider_proxy" in source and "favourite.rooms" in source
    assert 'name = name, provider = provider, id = favourite_id, favourite_id = favourite_id' in source
    for forbidden in ("KISS STORY", "KISS XTRA", "Urbanradio"):
        assert forbidden not in source


def test_v0821_harness_covers_timeout_media_confirmation_and_editor_lifecycle() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "BBC Radio 1Xtra did not fire Favourite Requested exactly once",
        "BBC Radio 1Xtra attempted an unsupported direct playback command",
        "BBC Radio 1Xtra Composer variables were not committed before the event",
        "manual favourite fallback did not fire exactly one Composer event",
        "Digital Media routing alone falsely confirmed favourite playback",
        "favourite request did not expire as unconfirmed",
        "manual media feedback after expiry confirmed the old request",
        "matching provider and station identity feedback did not confirm the current request",
        "second global favourite with subtitle was not added",
        "multi-favourite configuration did not survive restart/update model",
        "global favourite edit failed", "global favourite removal lost the migrated BBC Radio 1Xtra mapping",
    ):
        assert marker in harness


def test_v0822_favourite_selector_uses_documented_default_and_stable_identity() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    selector = source.split("function DPSBridgeRuntime.refresh_favourite_selector", 1)[1].split(
        "local function configure_favourites", 1
    )[0]
    assert '" [" ..' in selector and '" / " .. favourite.id .. "]"' in selector
    assert "local key = DPSBridgeRuntime.favourite_key(favourite.provider, favourite.id)" in selector
    assert 'C4:UpdatePropertyList("Favourite Selection", table.concat(values, ","), default_display)' in selector
    assert "preferred_key" in selector
    assert "DPSBridgeRuntime.current_favourite_editor_key" in selector
    assert 'default_display = default_display or "None"' in selector
    for field in ("Favourite Name", "Favourite Provider", "Favourite Provider ID", "Favourite Subtitle"):
        assert f'update_property("{field}"' in selector


def test_v0822_selector_refreshes_for_load_migration_and_every_crud_action() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    configure = source.split("local function configure_favourites", 1)[1].split(
        "reload_room_configuration", 1
    )[0]
    writer = source.split("function DPSBridgeRuntime.write_favourite_editor", 1)[1].split(
        "function DPSBridgeRuntime.add_favourite_action", 1
    )[0]
    assert "DPSBridgeRuntime.refresh_favourite_selector(preferred_key)" in configure
    assert "legacy_count > 0" in configure
    assert "configure_favourites(preferred_key)" in writer
    assert 'DPSBridgeRuntime.write_favourite_editor(items, "Added "' in source
    assert 'DPSBridgeRuntime.write_favourite_editor(items, "Updated "' in source
    assert 'DPSBridgeRuntime.write_favourite_editor(items, "Removed "' in source
    assert '"__none__"' in source
    assert "Favourite editor result:" in writer
    assert 'update_property("Favourite Mapping Status", status)' not in writer


def test_v0822_harness_covers_existing_row_hydration_and_crud_refresh() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "existing BBC Radio 1Xtra row did not populate/default Favourite Selection",
        "existing BBC Radio 1Xtra selection did not hydrate editor fields",
        "Add Favourite did not immediately retain selection and refresh mapping summary",
        "global favourite edit failed or did not retain the updated selection",
        "Remove Favourite did not clear the selector/editor fields",
    ):
        assert marker in harness
    assert '"BBC Radio 1Xtra [TuneIn / s20277]"' in harness


def test_documented_binding_topology_discovery_is_room_specific() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "C4:GetDevices({})" in source
    assert "C4:GetBindingsByDevice(device_id)" in source
    assert "C4:GetBoundConsumerDevices(device_id, binding.id)" in source
    assert "C4:GetBoundProviderDevice(device_id, binding.id)" in source
    assert "routes_to_rooms(graph, device_id, kind)" in source
    assert 'origin = "binding_topology"' in source
    assert "room_id = room.id" in source and "source_kind = kind" in source
    assert "proxy_id = device_id" in source and "routable = true" in source


def test_topology_walk_has_hop_and_endpoint_diagnostics() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    for marker in (
        "TOPOLOGY BINDING device=", "TOPOLOGY EDGE binding_id=",
        "TOPOLOGY WALK starting_source_proxy=", "TOPOLOGY WALK HOP binding_id=",
        "producer_device=", "consumer_device=", "next_hop=",
        "TOPOLOGY WALK ROOM ENDPOINT", "TOPOLOGY WALK FINAL CANDIDATE",
    ):
        assert marker in source
    assert "validate_effective_source_paths()" in source


def test_source_provenance_and_effective_counts_are_distinct() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'ORIGIN_PRIORITY = {legacy = 1, manual = 2, live_learned = 3, binding_topology = 4}' in source
    assert 'add_source(room, item.kind, item.device_id, "live_learned"' in source
    assert 'add_source(room, kind, device_id, "manual"' in source
    for marker in (
        "Topology-discovered Watch = ", "Topology-discovered Listen = ",
        "Live-learned Watch = ", "Live-learned Listen = ",
        "Manual/legacy Watch = ", "Manual/legacy Listen = ",
        "Effective Watch sources = ", "Effective Listen sources = ",
    ):
        assert marker in source


def test_topology_refresh_preserves_fallbacks_and_publishes_sse() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    configure = source.split("local function configure_sources(refresh_graph)", 1)[1].split(
        "local function rebuild_assignment_source_list()", 1
    )[0]
    assert 'refresh_source_topology("room/source configuration")' in configure
    assert "load_learned_sources()" in configure
    assert 'Properties["Room Source IDs"]' in configure
    assert 'Properties["Watch Sources"]' not in configure
    assert 'Properties["Listen Sources"]' not in configure
    assert "for _, room in ipairs(exposed_rooms) do send_sse_room(room) end" in source
    assert 'path == "/api/topology/refresh"' in source


def test_home_assistant_auto_discovers_and_preserves_unique_ids() -> None:
    setup = (INTEGRATION / "__init__.py").read_text(encoding="utf-8")
    media = (INTEGRATION / "media_player.py").read_text(encoding="utf-8")
    assert "exposed = await client.get_rooms()" in setup
    assert "async_migrate_entry" in setup
    assert 'f"{room_id}_media_player"' in media
    assert "MediaPlayerEntityFeature.PLAY_MEDIA" in media


def test_companion_options_use_native_media_player_selector_per_room_source() -> None:
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    setup = (INTEGRATION / "__init__.py").read_text(encoding="utf-8")
    assert "async_get_options_flow" in flow
    assert "class DPSControl4OptionsFlow(OptionsFlow)" in flow
    assert "entry.add_update_listener(_async_options_updated)" in setup
    assert "SelectSelector(" in flow
    assert 'EntityFilterSelectorConfig(domain=["media_player", "remote"])' in flow
    assert "TextSelector(TextSelectorConfig())" in flow
    assert "async_show_menu(" in flow
    for option in ("rooms", "source_mapping", "tunein_favourites", "refresh_control4", "diagnostics"):
        assert f'"{option}"' in flow
    assert "async_step_room" in flow and "async_step_source" in flow and "async_step_edit_source" in flow
    assert "async_step_save" in flow
    assert "BooleanSelector()" in flow
    assert 'f"{self._room_id}|{kind}|{device_id}"' in flow
    assert "companion_for_room" in coordinator
    assert 'return f"{room_id}|{kind}|{device_id}"' in coordinator


def test_duplicate_source_names_are_disambiguated_without_proxy_ids() -> None:
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    assert 'f"{base_name} ({seen[base_name]})"' in coordinator
    assert '"label": f\'{row["kind"].title()} — {row["name"]}\'' in flow
    assert "Technical proxy IDs stay hidden here" in (INTEGRATION / "strings.json").read_text(encoding="utf-8")


def test_source_aliases_are_per_room_and_commands_use_real_proxy_ids() -> None:
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    media = (INTEGRATION / "media_player.py").read_text(encoding="utf-8")
    select = (INTEGRATION / "select.py").read_text(encoding="utf-8")
    assert "self.source_aliases.get(key)" in coordinator
    assert "display_sources" in coordinator
    assert 'item["ha_companion_entity"] = self.companion_mappings.get(key)' in coordinator
    assert 'device_id=item["device_id"]' in media
    assert '"device_id": self._source_id_for(option)' in select
    assert 'source=source' not in media


def test_companion_metadata_enriches_without_replacing_room_authority() -> None:
    media = (INTEGRATION / "media_player.py").read_text(encoding="utf-8")
    for attribute in (
        "media_title", "media_series_title", "media_season", "media_episode",
        "media_channel", "media_artist", "media_album_name", "entity_picture",
        "media_duration", "media_position", "companion_playback_state",
    ):
        assert attribute in media
    assert 'return MediaPlayerState.ON if self.room.get("power") else MediaPlayerState.OFF' in media
    assert 'value = self.room.get("volume")' in media
    assert "build_current_media(self.room, self.coordinator.selected_source_name(self.room_id), self.companion_state)" in media
    assert 'return room.get("selected_source") or room.get("selected_device")' in (
        INTEGRATION / "coordinator.py"
    ).read_text(encoding="utf-8")
    assert "async_track_state_change_event" in media


def test_transport_uses_exactly_one_command_path() -> None:
    media = (INTEGRATION / "media_player.py").read_text(encoding="utf-8")
    helper = media.split("async def _async_transport", 1)[1].split("async def async_media_play", 1)[0]
    assert "self.coordinator.async_control_room" in helper
    router = (INTEGRATION / "control.py").read_text(encoding="utf-8")
    assert "home_assistant_remote" in router and "control4_native" in router


def test_tunein_alias_requires_favourite_and_favourite_is_source_independent() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    favourite_branch = source.split('elseif kind == "favourite" then', 1)[1].split(
        "elseif REMOTE_COMMANDS[kind]", 1
    )[0]
    assert 'return false, "favourite_required"' in source
    assert 'item.selection_mode = "favourite_group"' in source
    assert "DPSBridgeRuntime.dispatch_composer_favourite(room, found)" in favourite_branch
    assert 'local dispatch_method = "composer_fallback"' in favourite_branch
    assert 'C4:SendToDevice(room.id, "SELECT_AUDIO_DEVICE"' not in favourite_branch
    assert "C4:SendToDevice" not in favourite_branch


def test_card_switches_companion_metadata_and_opens_provider_favourites() -> None:
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text(encoding="utf-8")
    for attribute in ("media_channel", "media_series_title", "media_season", "media_episode", "playback_state"):
        assert attribute in card
    assert 'media_content_type:"control4_favourite"' in card
    assert "visibleSources=visibleKind===\"listen\"?listen:watch" in card
    assert "this.sourceSection(visibleKind.toUpperCase(),visibleKind,visibleSources" in card
    assert "Source Type" not in card


def test_supplementary_entities_cover_metadata_and_remote() -> None:
    sensor = (INTEGRATION / "sensor.py").read_text(encoding="utf-8")
    button = (INTEGRATION / "button.py").read_text(encoding="utf-8")
    assert '("media_title", "media_artist", "media_album", "artwork_url")' in sensor
    assert "Control4RemoteButton" in button
    assert '"channel_up", "channel_down", "up", "down", "left", "right", "select", "back", "menu"' in button


def test_custom_card_contract() -> None:
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text(encoding="utf-8")
    assert 'customElements.define("dps-control4-room-card"' in card
    assert 'this.call("select_source"' in card
    assert 'this.call("volume_set"' in card
    assert 'this.call("turn_off"' in card
    assert "set hass(value)" in card


def test_logging_is_timestamped_and_redacts_token() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'os.date("%Y-%m-%d %H:%M:%S") .. " [DPS-C4] "' in source
    assert "API token changed (value redacted)" in source
    assert "Authorization" not in source


def test_radio_1xtra_is_configurable_default() -> None:
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert "BBC Radio 1Xtra|TuneIn|s20277" in xml


def test_logo_is_unchanged_copy() -> None:
    original = Path(r"D:\Codex Projects\HA Addons\Custom Controls Addon\dps-logo.png")
    if not original.exists():
        return
    assert hashlib.sha256((INTEGRATION / "brand" / "logo.png").read_bytes()).digest() == hashlib.sha256(original.read_bytes()).digest()


def test_icon_is_square_rgba() -> None:
    with Image.open(INTEGRATION / "brand" / "icon.png") as image:
        assert image.size == (320, 320)
        assert image.mode == "RGBA"


def test_built_archives_have_expected_roots() -> None:
    c4z = DRIVER / "dps_control4_bridge.c4z"
    ha_zip = ROOT / "dist" / "dps_control4.zip"
    card_js = ROOT / "dist" / "dps-control4-room-card.js"
    card_zip = ROOT / "dist" / "dps-control4-room-card.zip"
    assert c4z.is_file()
    assert ha_zip.is_file()
    assert card_js.is_file()
    assert card_zip.is_file()
    with zipfile.ZipFile(c4z) as archive:
        assert {"driver.xml", "driver.lua", "documentation.html"} <= set(archive.namelist())
        assert ET.fromstring(archive.read("driver.xml")).findtext("version") == "43"
    with zipfile.ZipFile(ha_zip) as archive:
        assert "dps_control4/manifest.json" in archive.namelist()
        assert "dps_control4/sensor.py" in archive.namelist()
        assert json.loads(archive.read("dps_control4/manifest.json"))["version"] == "0.9.6"
        assert "dps_control4/metadata.py" in archive.namelist()
    with zipfile.ZipFile(card_zip) as archive:
        assert "dps-control4-room-card.js" in archive.namelist()


def test_physical_source_and_assignment_model_is_explicit() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "rebuild_physical_source_inventory" in source
    assert 'local physical_key = tostring(source.physical_source_id or source.device_id)' in source
    assert 'source.available_rooms = physical.available_rooms' in source
    assert 'path == "/api/sources"' in source
    for field in (
        "physical_sources", "unique_physical_watch_sources", "unique_physical_listen_sources",
        "room_watch_assignments", "room_listen_assignments",
    ):
        assert field in source


def test_source_classification_and_visibility_override_model() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    for classification in (
        "physical_source", "logical_source", "media_service", "favourite_group",
        "infrastructure", "endpoint", "receiver_service", "unknown",
    ):
        assert classification in source
    assert "default_visible" in source
    assert "self.source_visibility" in coordinator
    assert 'CONF_SOURCE_VISIBILITY' in flow
    assert '"visible_in_home_assistant"' in coordinator


def test_zero_device_empty_filter_uses_documented_optional_filter_fallback() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    enumeration = source.split("local function enumerate_project_devices()", 1)[1].split(
        "local function collect_binding_entries", 1
    )[0]
    assert "C4:GetDevices({})" in enumeration
    assert "if next(raw) == nil then" in enumeration
    assert "C4:GetDevices()" in enumeration
    assert "omitted_filter_fallback" in enumeration
    assert "returned zero devices with both empty and omitted filters" in enumeration
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    assert "empty_filter_returns_no_devices" in harness
    assert 'get_devices_calls[1] == "table" and get_devices_calls[2] == "omitted"' in harness


def test_v0829_all_xpcall_handlers_are_qualified() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    executable = "\n".join(
        line for line in source.splitlines() if not line.lstrip().startswith("--")
    )
    assert "function DPSBridgeRuntime.traceback_error(err)" in executable
    assert "end, DPSBridgeRuntime.traceback_error)" in executable
    assert not re.search(r"(?<![.\w])traceback_error\b", executable)


def test_v0829_topology_and_sse_xpcalls_use_runtime_traceback_handler() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    topology = source.split("local function refresh_source_topology(reason)", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    external_state = source.split("function OnWatchedVariableChanged", 1)[1].split(
        "function DPSBridgeRuntime.environment_value", 1
    )[0]
    assert "end, DPSBridgeRuntime.traceback_error)" in topology
    assert "xpcall(function() send_sse_room(room) end, DPSBridgeRuntime.traceback_error)" in external_state


def test_v0829_topology_exception_keeps_useful_traceback_and_normal_completion() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    traceback_handler = source.split("function DPSBridgeRuntime.traceback_error(err)", 1)[1].split(
        "local function protected", 1
    )[0]
    topology = source.split("local function refresh_source_topology(reason)", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert "debug.traceback" in traceback_handler
    assert 'source_refresh_status = "Error: " .. tostring(err)' in topology
    assert 'source_refresh_status = "Completed: devices scanned="' in topology
    for counter in (
        'update_property("Rooms Scanned", rooms_scanned)',
        'update_property("Graph Nodes", topology_graph_node_count)',
        'update_property("AV Graph Edges", topology_edge_count)',
        'update_property("Topology Routes", topology_route_count)',
    ):
        assert counter in topology


def test_whole_home_hub_and_room_exposure_ui() -> None:
    setup = (INTEGRATION / "__init__.py").read_text(encoding="utf-8")
    entity = (INTEGRATION / "entity.py").read_text(encoding="utf-8")
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    assert "async_get_or_create" in setup
    assert 'name="DP-Solutions Control4"' in setup
    assert "via_device=(DOMAIN, coordinator.bridge_identifier)" in entity
    assert "CONF_ENABLED_ROOMS" in flow
    assert "multiple=True" in flow


def test_tunein_command_has_dispatch_and_feedback_trace() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    client = (INTEGRATION / "client.py").read_text(encoding="utf-8")
    for stage in (
        "request method/path:", "authentication success", "request room resolved:",
        "favourite stage=request_validated", "favourite stage=composer_variables",
        "favourite stage=event_dispatch_attempt", "favourite stage=composer_fallback",
        "favourite stage=event_dispatched",
        "favourite stage=dispatch_complete",
        "favourite stage=room_feedback_confirmed",
    ):
        assert stage in source
    assert '"direct_msp_dispatch_failed"' not in source and '"favourite_dispatch_failed"' in source
    assert 'confirmation = "pending_room_feedback"' in source
    assert "Control4 favourite stage=http_post" in client
    assert "Control4 favourite stage=bridge_response" in client


def test_tunein_database_records_build_automatic_inventory_with_composer_playback() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "C4:MediaGetAllBroadcastAudio()" in source
    assert "C4:MediaGetBroadcastAudioInfo" in source
    assert 'station_id:match("^[sS]%d+$")' in source
    assert 'origin = "control4_media_database"' in source
    assert 'control_method = "composer_fallback"' in source
    assert "control4_media_id" in source
    assert "DPSBridgeRuntime.merge_favourite_inventory" in source
    assert "DPSBridgeRuntime.manual_favourites" in source
    assert "DPSBridgeRuntime.discovered_favourites" in source


def test_v0823_manual_and_discovered_favourites_have_separate_persistence() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    configure = source.split("local function configure_favourites", 1)[1].split(
        "reload_room_configuration", 1
    )[0]
    writer = source.split("function DPSBridgeRuntime.write_favourite_editor", 1)[1].split(
        "function DPSBridgeRuntime.list_favourites_action", 1
    )[0]
    assert "probe_online_media_favourites()" in configure
    assert "DPSBridgeRuntime.merge_favourite_inventory" in configure
    assert "DPSBridgeRuntime.manual_favourites" in writer
    assert "serialise_favourites(DPSBridgeRuntime.manual_favourites)" in configure
    assert "serialise_favourites(global_favourites)" not in source


def test_v0825_composer_fallback_is_primary_and_fires_single_event() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    branch = source.split('elseif kind == "favourite" then', 1)[1].split(
        "elseif REMOTE_COMMANDS[kind]", 1
    )[0]
    fallback = source.split("function DPSBridgeRuntime.dispatch_composer_favourite", 1)[1].split(
        "local function resolve_remote_target", 1
    )[0]
    for variable in (
        "Target Room ID", "Target Room Name", "Provider", "Favourite ID", "Favourite Name"
    ):
        assert f'C4:SetVariable("{variable}"' in fallback
        assert fallback.index(f'C4:SetVariable("{variable}"') < fallback.index("C4:FireEventByID(1)")
    assert fallback.count("C4:FireEventByID(1)") == 1
    assert "DPSBridgeRuntime.direct_msp_parameters" not in source
    assert "direct_msp_dispatch_attempt" not in source
    assert 'local dispatch_method = "composer_fallback"' in branch
    assert "s20277" not in branch and "s77960" not in branch and "s198663" not in branch
    assert "s159773" not in branch
    assert "C4:SendToDevice" not in branch
    assert "favourite stage=event_dispatch_attempt" in branch


def test_card_is_responsive_has_editor_and_one_room_off_control() -> None:
    card = (ROOT / "frontend" / "dps-control4-room-card.js").read_text(encoding="utf-8")
    assert "getConfigElement()" in card and "getStubConfig(hass)" in card
    assert "dps-control4-room-card-editor" in card
    assert "@media(max-width:760px)" in card
    assert card.count('class="header-power"') == 1
    assert "overflow-x:auto" not in card
    assert "grid-template-columns:repeat(auto-fit,minmax(145px,1fr))" in card
    assert "@container (max-width:760px)" in card
    assert "getGridOptions()" in card
    assert 'data-command' in card


def test_refresh_preserves_ha_options_and_driver_configuration() -> None:
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    refresh = flow.split("async def async_step_refresh_control4", 1)[1].split(
        "async def async_step_tunein_favourites", 1
    )[0]
    assert "dict(self.config_entry.options)" in refresh
    configure = driver.split("local function configure_sources(refresh_graph)", 1)[1].split(
        "local function probe_online_media_favourites()", 1
    )[0]
    assert "load_learned_sources()" in configure
    assert 'Properties["Room Source IDs"]' in configure


def test_v081_routability_is_not_source_eligibility() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    configure = source.split("local function configure_sources(refresh_graph)", 1)[1].split(
        "local function probe_online_media_favourites()", 1
    )[0]
    assert "if item.source_eligible then" in configure
    assert 'return "unknown", false, "routable provider lacks source eligibility evidence"' in source
    assert "route_evidence = \"documented AV binding path reaches room endpoint\"" in source


def test_v087_upstream_binding_does_not_disqualify_a_routable_source() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    topology = source.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert "local is_root" not in topology
    assert "not reverse[device_id]" not in topology
    assert "for device_id, provider in pairs(providers) do" in topology
    assert "routes_to_rooms(graph, device_id, kind)" in topology
    assert "graph-root status is not source eligibility" in topology
    assert "if eligible then" in topology


def test_v087_online_services_are_real_proxies_not_digital_media_aliases() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    favourites = source.split("local function configure_favourites(", 1)[1].split(
        "reload_room_configuration", 1
    )[0]
    assert 'add_source(room, "listen", 100002' not in favourites
    assert "if device_id == 100002 then return nil end" in source
    assert 'return "tunein", "TuneIn"' in source
    assert 'return "amazon-music", "Amazon Music"' in source
    assert 'path == "/api/online-media-services"' in source
    assert 'underlying_playback_infrastructure = 100002' in source
    assert 'provider_adapter = "composer_broadcast_audio"' in source
    assert 'service.direct_control_supported = "no"' in source
    assert 'service.composer_fallback_required = "all favourites"' in source
    assert 'provider_adapter = "amazon_music_unresolved"' in source


def test_v089_media_helpers_do_not_replace_downstream_source_identity() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    assert "DPSBridgeRuntime.is_media_helper(proxy_type, metadata)" in classifier
    assert '"media-service/helper proxy is traversable but not a selectable Watch source"' in classifier
    assert "metadata.upstream_media_helper == true" in classifier
    assert '"downstream AV source boundary fed by a non-selectable media helper"' in classifier
    assert classifier.index("DPSBridgeRuntime.is_media_helper") < classifier.index(
        "has_context(capability_context"
    )
    assert "upstream_media_helpers = upstream_media_helpers" in source
    assert "TOPOLOGY SOURCE IDENTITY proxy=" in source
    for project_specific in ("1547", "1492", "2393", "1489", "Sky Channels"):
        assert project_specific not in source
    assert "sky" not in source.lower()


def test_v089_runtime_harness_executes_identity_precedence() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    assert '"watch", "Channel Catalogue", "source-family-driver", "MediaService"' in harness
    assert 'helper_class == "media_service" and helper_eligible == false' in harness
    assert "upstream_media_helper = true" in harness
    assert 'source_class == "physical_source" and source_eligible == true' in harness


def test_v0810_executable_model_matches_observed_graph_shapes() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for edge in (
        '["2393|1000"] = 1492', '["1489|1000"] = 1547',
        '["2717|1001"] = 1489', '["2219|1001"] = 2393',
        '["2219|1002"] = 2717',
        '["2219|1004"] = 2659', '["2219|1005"] = 2186',
    ):
        assert edge in harness
    assert "first downstream selectable boundary was rejected" in harness
    assert "routed downstream selectable boundary was rejected" in harness
    assert "media helper was exposed as a Watch source" in harness
    assert "routing intermediate was exposed as a Watch source" in harness
    assert "working simple source was rejected" in harness


def test_v0810_provider_roles_precede_candidate_acceptance() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    topology = source.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert "local provider_roles = {}" in topology
    assert topology.index("local provider_roles = {}") < topology.index(
        "for device_id, provider in pairs(providers) do\n      for kind"
    )
    assert "topology_devices[upstream_edge.producer] or" in topology
    assert "(upstream_provider and upstream_provider.metadata)" in topology
    assert "av_outputs = role.av_outputs" in topology
    assert "graph_in = role.graph_in, graph_out = role.graph_out" in topology
    assert "SOURCE BOUNDARY DECISION" in topology
    assert "SOURCE BOUNDARY PROMOTION" in topology


def test_v0812_source_capability_precedes_receiver_graph_fallback() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    capability = classifier.index("has_context(capability_context")
    receiver = classifier.index('has_context(context, {"receiver"')
    intermediate = classifier.index("intermediate AV graph position")
    assert capability < receiver < intermediate
    capability_input = classifier.split("local capability_context", 1)[1].split(
        "if device_id == 100002", 1
    )[0]
    assert "binding_context" not in capability_input
    for driver_role in (
        "satellite", "cable box", "media_player", "dvd", "apple tv", "playstation", "xbox"
    ):
        assert f'"{driver_role}"' in classifier
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        '"satellite.c4i", "Receiver"',
        "satellite.c4i capability did not precede receiver/intermediate fallback",
        "receiver input labels incorrectly promoted receiver infrastructure",
        "transport node was promoted as a source",
        "working media-player source classification regressed",
    ):
        assert marker in harness


def test_v0813_receiver_owned_children_are_classified_per_signal_kind() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    helper = source.split("function DPSBridgeRuntime.is_receiver_owned_service_child", 1)[1].split(
        "function DPSBridgeRuntime.classify_source", 1
    )[0]
    normalizer = source.split("local function register_project_device", 1)[1].split(
        "local function enumerate_project_devices", 1
    )[0]
    assert classifier.index("is_receiver_owned_service_child") < classifier.index(
        "has_context(capability_context"
    )
    assert 'if kind == "listen" then' in classifier
    assert 'return "logical_source", true, "receiver-owned Listen service child"' in classifier
    assert 'return "receiver_service", false' in classifier
    assert "owner_device_id" in helper and "owner_driver" in helper and "owner_proxy_type" in helper
    assert "owner_device_id" in normalizer and "is_child_proxy" in normalizer
    for forbidden_name in ("onkyo", "integra", "spotify", "bluetooth", "tidal", "airplay"):
        assert forbidden_name not in helper.lower()
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for service_name in ("Spotify", "Bluetooth", "AirPlay", "NET", "USB"):
        assert f'"{service_name}"' in harness
    assert "receiver-owned child leaked into Watch" in harness
    assert "receiver-owned child was removed from Listen" in harness


def test_v0814_live_binding_direction_separates_receiver_child_from_source_output() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    semantics = source.split("function DPSBridgeRuntime.downstream_binding_semantics", 1)[1].split(
        "function DPSBridgeRuntime.classify_source", 1
    )[0]
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    topology = source.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert 'binding_type == string.lower(tostring(kind or "")) .. "_output"' in semantics
    assert 'binding_type == string.lower(tostring(kind or "")) .. "_input"' in semantics
    assert 'return "source_output"' in semantics
    assert 'return "receiver_input_only"' in semantics
    assert 'downstream_semantics == "receiver_input_only"' in classifier
    assert 'has_context(driver_role_context, {"media_player", "media player", "mediaplayer"})' in classifier
    assert classifier.index("receiver_owned_service_child") < classifier.index(
        "has_context(capability_context"
    )
    assert topology.count("downstream_edges =") >= 4
    assert "declared_av_outputs = metadata.av_outputs" in topology
    for forbidden_name in ("onkyo", "integra", "spotify", "bluetooth", "airplay", "tidal"):
        assert forbidden_name not in semantics.lower()
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        '2223] = "Receiver Service Child"',
        'bindingid = 1018, consumer = true, name = "Receiver service input"',
        'binding_type = "watch_input", discovery_direction = "input"',
        'binding_type = "watch_output", discovery_direction = "output"',
        "receiver input-only service child was exposed as a Watch source",
        "receiver service child did not remain a routed Listen source",
    ):
        assert marker in harness


def test_v0814_trace_exposes_downstream_control_flow_without_changing_classifier() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    trace = source.split("function DPSBridgeRuntime.trace_source_decision()", 1)[1].split(
        "function DPSBridgeRuntime.refresh_diagnostic_source_list", 1
    )[0]
    for marker in (
        "downstream_semantics.kind=", "downstream_semantics.result=",
        "downstream_semantics.receiver_input_only=",
        "downstream_semantics.explicit_source_output=",
        "downstream_semantics.declared_av_outputs=",
        "downstream_semantics.input_edge_count=",
        "downstream_semantics.output_edge_count=",
        "downstream_semantics.binding_types=",
        "downstream_semantics.binding_names=",
        "classifier_inputs=", "classifier_branch_order=",
        "classifier_first_matched_branch=",
    ):
        assert marker in trace
    for mutation in ("update_property(", "PersistSetValue", "SendToDevice", "CreateServer"):
        assert mutation not in trace


def test_v0815_observed_binding_evidence_precedes_declared_outputs() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    semantics = source.split("function DPSBridgeRuntime.downstream_binding_semantics", 1)[1].split(
        "function DPSBridgeRuntime.classify_source", 1
    )[0]
    explicit_output = semantics.index("if output_edges > 0 then")
    receiver_input = semantics.index("if input_edges > 0 then")
    declared_fallback = semantics.index("if declared_outputs > 0 then")
    assert explicit_output < receiver_input < declared_fallback
    assert 'return "source_output_fallback"' in semantics
    edge_builder = source.split("local function add_topology_edge", 1)[1].split(
        "local function route_to_room", 1
    )[0]
    assert "existing.observed_directions[direction] = true" in edge_builder
    assert "observed_directions = {[direction] = true}" in edge_builder
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "declared_av_outputs = 2",
        'binding_type = "watch_input", discovery_direction = "input"',
        'binding_type = "watch_output", discovery_direction = "output"',
        'fallback_semantics == "source_output_fallback"',
        'mixed_semantics == "source_output"',
        'merged_input_semantics == "receiver_input_only"',
        'merged_output_semantics == "source_output"',
        "receiver input-only service child was exposed as a Watch source",
        "receiver service child did not remain a routed Listen source",
    ):
        assert marker in harness


def test_v0816_binding_type_not_discovery_direction_is_semantic_authority() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    semantics = source.split("function DPSBridgeRuntime.downstream_binding_semantics", 1)[1].split(
        "function DPSBridgeRuntime.classify_source", 1
    )[0]
    assert 'binding_type == string.lower(tostring(kind or "")) .. "_output"' in semantics
    assert 'binding_type == string.lower(tostring(kind or "")) .. "_input"' in semantics
    assert "edge.observed_directions" not in semantics
    assert "edge.discovery_direction" not in semantics
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    assert 'binding_type = "watch_input", discovery_direction = "input"' in harness
    assert 'binding_type = "watch_output", discovery_direction = "output"' in harness
    assert "observed_directions = {input = true, output = true}" in harness
    assert 'merged_input_semantics == "receiver_input_only"' in harness
    assert 'merged_output_semantics == "source_output"' in harness
    assert 'merged_listen_input == "receiver_input_only"' in harness
    assert 'merged_listen_output == "source_output"' in harness


def test_v0817_dual_kind_receiver_children_are_watch_suppressed_only() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    helper = source.split("function DPSBridgeRuntime.dual_kind_receiver_service_evidence", 1)[1].split(
        "function DPSBridgeRuntime.classify_source", 1
    )[0]
    classifier = source.split("function DPSBridgeRuntime.classify_source", 1)[1].split(
        "local function media_service_identity", 1
    )[0]
    topology = source.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    trace = source.split("function DPSBridgeRuntime.trace_source_decision()", 1)[1].split(
        "function DPSBridgeRuntime.refresh_diagnostic_source_list", 1
    )[0]
    assert 'binding_type == "watch_output"' in helper
    assert 'binding_type == "listen_output"' in helper
    assert "not upstream_watch_present" in helper and "not upstream_listen_present" in helper
    assert "same_receiver_target" in helper
    assert '"media_player", "media player", "mediaplayer"' in helper
    assert classifier.index("metadata.dual_kind_receiver_service_child") < classifier.index(
        "has_context(capability_context"
    )
    assert 'return "receiver_service", false, "dual-kind receiver service child"' in classifier
    assert 'return "logical_source", true, "dual-kind receiver Listen service child"' in classifier
    assert "dual_kind_receiver_service_evidence(" in topology
    for marker in (
        "dual_kind_receiver_service_child=", "watch_output_targets=", "listen_output_targets=",
        "same_receiver_target=", "upstream_watch_present=", "upstream_listen_present=",
    ):
        assert marker in trace
    for forbidden_name in ("onkyo", "airplay", "bluetooth", "deezer", "tidal"):
        assert forbidden_name not in helper.lower()
        assert forbidden_name not in classifier.lower()
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "same-receiver dual-kind service evidence was not detected",
        "dual outputs to different destinations were treated as a receiver service child",
        "standalone Watch-only output was treated as a receiver service child",
        "dual-kind receiver service child leaked into Watch",
        "dual-kind receiver service child was removed from Listen",
    ):
        assert marker in harness


def test_v0818_composer_visibility_retains_legacy_values_and_cleans_normal_ui() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    root = ET.parse(DRIVER / "driver.xml").getroot()
    declared = {
        prop.findtext("name") for prop in root.findall("./config/properties/property")
    }
    visibility = source.split("function DPSBridgeRuntime.configure_composer_property_visibility()", 1)[1].split(
        "function OnDriverInit", 1
    )[0]
    always_hidden = (
        "Bridged Room", "Room Exposure", "Additional Room IDs", "Room Source IDs",
        "Selected Room ID", "Rooms Scanned", "Watch Sources Found", "Listen Sources Found",
        "Live-learned Sources", "Manual/Legacy Sources", "Effective Sources", "Graph Nodes",
        "AV Graph Edges", "Topology Routes", "Infrastructure Nodes", "Ambiguous Candidates",
        "Unique Physical/Logical Sources", "Unique Physical Watch Sources",
        "Unique Physical Listen Sources", "Room/Watch Assignments", "Room/Listen Assignments",
        "Last Favourite Dispatch", "Online Media Services Discovered", "Online Media Services",
    )
    advanced_only = (
        "Diagnostic Source", "Discovery Reset Armed", "Assignment Room", "Assignment Source",
        "Assignment Kind", "Source Classification Overrides",
    )
    normal_visible = (
        "Driver Version", "Bridge Enabled", "Listening Port", "API Token", "Exposure Room",
        "Exposed Rooms", "Diagnostic Level", "Bridge Status", "Last Error", "Room Discovery Status",
        "Discovered Rooms", "Source Resolution Status", "Last Source Refresh", "TuneIn Discovery Status",
        "Favourite Mapping Status",
    )
    assert "C4:SetPropertyAttribs(property_name, 1)" in visibility
    assert 'property_enabled("Diagnostic Level", "Verbose") and 0 or 1' in visibility
    for name in always_hidden + advanced_only + normal_visible:
        assert name in declared
    for name in always_hidden:
        assert f'"{name}"' in visibility
    for name in advanced_only:
        assert f'"{name}"' in visibility
    for name in normal_visible:
        if name == "Diagnostic Level":
            continue
        assert f'"{name}"' not in visibility
    callback = source.split("function OnPropertyChanged", 1)[1].split("function OnServerStatusChanged", 1)[0]
    assert 'name == "Diagnostic Level"' in callback
    assert "DPSBridgeRuntime.configure_composer_property_visibility" in callback


def test_v0818_dump_retains_hidden_diagnostics_and_exposure_harness() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    diagnostics = source.split("local function dump_diagnostics()", 1)[1].split(
        "function DPSBridgeRuntime.refresh_exposure_runtime", 1
    )[0]
    for marker in (
        "DEVICES SCANNED = ", "GRAPH NODES = ", "AV GRAPH EDGES = ", "ROUTES = ",
        "INFRASTRUCTURE NODES = ", "AMBIGUOUS CANDIDATES = ", "ROOM/WATCH ASSIGNMENTS = ",
        "ROOM/LISTEN ASSIGNMENTS = ", "ROOM DIAGNOSTIC name=", "SOURCE TOPOLOGY room=",
        "ONLINE MEDIA SERVICES DISCOVERED = ", "online media services: ",
    ):
        assert marker in diagnostics
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        'tostring(Properties["HA Rooms Exposed"]) == "1"', 'Properties["Exposed Rooms"] == "Garage [1063]"',
            "Garage exposure was not queued as a typed persisted set", "Garage exposure did not survive driver restart",
        'Properties["Control4 Rooms Discovered"] == "15"',
        'Properties["Control4 Rooms Scanned"] == "15"',
        "exposure workflow changed or regenerated the API token",
    ):
        assert marker in harness
    api_route = source.split("local function route(handle, method, path, headers, body)", 1)[1].split(
        "local function try_request", 1
    )[0]
    exposed_api = api_route.split('if method == "GET" and path == "/api/rooms" then', 1)[1].split(
        'elseif method == "GET" and path == "/api/system/rooms" then', 1
    )[0]
    system_api = api_route.split('elseif method == "GET" and path == "/api/system/rooms" then', 1)[1].split(
        'elseif method == "GET" and path == "/api/sources" then', 1
    )[0]
    assert "for _, room in ipairs(exposed_rooms)" in exposed_api
    assert "discovered_rooms" not in exposed_api
    assert "system_room_payload()" in system_api
    assert "control4_rooms_discovered = #discovered_rooms" in system_api


def test_v081_infrastructure_and_override_contract() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    for marker in (
        'device_id == 100002', 'return "infrastructure", false',
        'return "endpoint", false', 'return "receiver_service", false',
        'Properties["Source Classification Overrides"]',
    ):
        assert marker in source
    assert "proxy ID|classification|watch/listen/both/none|visible/hidden|optional display name" in xml


def test_v081_tunein_service_is_distinct_and_traced() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'return "media_service", kind == "listen"' in source
    assert "service_proxy_id" in source and "digital_media_device" in source
    assert 'item.device_id == 100002 then item.digital_media_device = 100002' in source
    for marker in (
        "FAVOURITE REQUEST room=", "current_room_state=", "current_watch_source=",
        "digital_media_device=", "tunein_proxy=", "dispatch_method=",
        "favourite stage=route_changed", "playback_confirmation=true",
    ):
        assert marker in source


def test_v081_normal_topology_logging_is_concise_and_verbose_is_available() -> None:
    source = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert "Diagnostic Level" in xml and "Verbose" in xml
    assert "if topology_verbose() then" in source
    assert "VERBOSE TOPOLOGY ROUTE EDGE" in source
    assert "eligible unique sources=" in source
    assert "infrastructure=" in source and "ambiguous=" in source


def test_v081_ha_diagnostics_show_source_room_associations_without_ids_in_labels() -> None:
    flow = (INTEGRATION / "config_flow.py").read_text(encoding="utf-8")
    strings = (INTEGRATION / "strings.json").read_text(encoding="utf-8")
    assert "get_physical_sources()" in flow
    assert "async_step_diagnostic_source" in flow
    assert "available_rooms" in flow
    assert "assignments routable" in flow
    assert "Inspect source association" in strings


def test_v082_whole_home_discovery_is_separate_from_ha_exposure() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    setup = (INTEGRATION / "__init__.py").read_text(encoding="utf-8")
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    assert 'path == "/api/system/rooms"' in driver
    topology = driver.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert "#discovered_rooms" in topology
    assert "routes_to_rooms(graph, device_id, kind)" in topology
    assignment_section = topology.split("topology_sources, rooms_scanned", 1)[1].split(
        "topology_graph, topology_reverse", 1
    )[0]
    assert "ipairs(exposed_rooms)" not in assignment_section
    assert "available = await client.get_system_rooms()" in setup
    assert "select_enabled_room_ids(available, exposed, configured_rooms)" in setup
    assert "if room_id not in self.room_ids" in coordinator


def test_v082_global_graph_is_enumerated_once_per_refresh() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    topology = driver.split("local function refresh_source_topology", 1)[1].split(
        "local function validate_effective_source_paths", 1
    )[0]
    assert topology.count("enumerate_project_devices()") == 1
    assert "routes_to_rooms" in topology
    assert "refresh already running" in topology


def test_v082_source_selection_has_absolute_safety_guards() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    validator = driver.split("local function validate_source_selection", 1)[1].split(
        "local function favourite_route_context", 1
    )[0]
    for marker in (
        "room_not_discovered", "source_not_assigned_to_room", "source_kind_mismatch",
        "source_not_user_selectable", "unsafe_source_classification", "invalid_source_proxy",
        "source_not_routable_or_trusted",
    ):
        assert marker in validator
    assert 'C4:SendToDevice(room.id, command, {deviceid = item.device_id})' in driver
    assert "duplicate_source_selection_suppressed" in driver


def test_v082_infrastructure_never_becomes_a_command_target() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    validator = driver.split("local function validate_source_selection", 1)[1].split(
        "local function favourite_route_context", 1
    )[0]
    assert 'item.classification == "infrastructure"' in validator
    assert 'item.classification == "endpoint"' in validator
    assert 'item.classification == "receiver_service"' in validator


def test_v082_feedback_path_only_publishes_sse() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    callback = driver.split("function OnWatchedVariableChanged", 1)[1].split(
        "local function environment_value", 1
    )[0]
    assert "send_sse_room(room)" in callback
    assert "C4:SendToDevice" not in callback
    assert "C4:FireEvent" not in callback
    assert "re-entrant room callback suppressed" in callback


def test_v082_storm_and_watchdog_diagnostics_are_declared() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert "STABILITY WARNING:" in driver
    for name in (
        "Commands Last 10 Seconds", "Room Events Last 10 Seconds", "Topology Refresh Running",
        "Topology Refresh Duration", "Callback Re-entry Count", "Last Source Selection",
        "Active HTTP Clients", "Active SSE Clients",
    ):
        assert name in xml and name in driver


def test_v0825_tunein_dispatch_is_pending_and_uses_composer_event() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    branch = driver.split('elseif kind == "favourite" then', 1)[1].split(
        "elseif REMOTE_COMMANDS[kind]", 1
    )[0]
    assert 'confirmation = "pending_room_feedback"' in branch
    assert "DPSBridgeRuntime.dispatch_composer_favourite(room, found)" in branch
    assert 'local dispatch_method = "composer_fallback"' in branch
    assert "C4:SendToDevice" not in branch
    assert "direct_msp_dispatch_attempt" not in driver
    assert 'control_method = "composer_fallback"' in driver
    assert "Composer Mapping Observable" in driver
    assert "SDK cannot determine" in driver


def test_v082_garage_regression_fixture_is_preserved_in_documentation() -> None:
    request = (ROOT / "README.md").read_text(encoding="utf-8") + (ROOT / "docs" / "SETUP.md").read_text(encoding="utf-8")
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    command_path = driver.split("local function apply_command", 1)[1].split("local function route", 1)[0]
    for proxy in (2393, 1489, 2579, 2659, 2186):
        # Known IDs remain data/configuration, not hard-coded command targets.
        assert str(proxy) not in command_path
    assert "Garage" in request


def test_v083_reconciliation_unions_sources_per_room_without_stealing() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    configure = driver.split("local function configure_sources(refresh_graph)", 1)[1].split(
        "local function probe_online_media_favourites()", 1
    )[0]
    assert configure.index("refresh_source_topology") < configure.index("load_learned_sources")
    assert configure.index("load_learned_sources") < configure.index('Properties["Room Source IDs"]')
    assert "for _, room in ipairs(discovered_rooms)" in configure
    assert 'mark_source_assignment(room, item.kind, item.device_id, "persisted_assignment")' in configure
    reconcile = driver.split("local function log_source_reconciliation()", 1)[1].split(
        "local function configure_favourites()", 1
    )[0]
    for marker in (
        "SOURCE RECONCILE", "persisted_rooms=", "learned_rooms=",
        "topology_rooms=", "manual_rooms=", "merge_decision=",
        "rejection_reason=", "final_rooms=",
    ):
        assert marker in reconcile
    assert "if not topology_verbose() then return end" in reconcile


def test_v086_default_room_is_not_an_ownership_input() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert "primary_room_id" not in driver
    assert "resolve_legacy_primary_room" not in driver
    assert 'persisted_value("ExplicitExposedRoomsV1")' in driver
    callback = driver.split("function OnPropertyChanged", 1)[1].split("function OnServerStatusChanged", 1)[0]
    assert "Bridged Room is deprecated" in callback
    assert "configure_sources()" not in callback.split("Bridged Room is deprecated", 1)[0][-250:]


def test_v086_exposure_is_explicit_persistent_and_action_driven() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert "ExplicitExposedRoomsV1" in driver
    assert 'schema_version = 1, room_ids = room_ids' in driver
    for command in ("ADD_EXPOSED_ROOM", "REMOVE_EXPOSED_ROOM", "REMOVE_ALL_EXPOSED_ROOMS", "LIST_EXPOSED_ROOMS"):
        assert command in driver and command in xml
    assert "CLEAR_EXPOSED_ROOMS" in driver  # Backward-compatible command alias; no unsafe duplicate UI action.
    exposure = driver.split("local function project_exposed_rooms", 1)[1].split(
        "local function begin_subscription_hydration", 1
    )[0]
    assert "explicit_exposed_ids" in exposure
    assert "Bridged Room" not in exposure
    assert "Room Exposure" not in exposure


def test_v0819_exposure_actions_do_not_reread_asynchronous_persistence() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    persist = driver.split("local function persist_exposed_rooms()", 1)[1].split(
        "local function load_exposed_rooms", 1
    )[0]
    runtime_refresh = driver.split("function DPSBridgeRuntime.refresh_exposure_runtime()", 1)[1].split(
        "function DPSBridgeRuntime.selected_exposure_room", 1
    )[0]
    actions = driver.split("function DPSBridgeRuntime.add_exposed_room_action()", 1)[1].split(
        "function DPSBridgeRuntime.list_exposed_rooms_action", 1
    )[0]
    assert 'C4:PersistSetValue("ExplicitExposedRoomsV1", payload, false)' in persist
    assert "local payload = {schema_version = 1, room_ids = room_ids}" in persist
    assert "project_exposed_rooms()" in runtime_refresh
    assert "build_exposed_rooms()" not in runtime_refresh
    assert "load_exposed_rooms()" not in runtime_refresh
    assert actions.index("explicit_exposed_ids[room.id] = true") < actions.index("persist_exposed_rooms()")
    assert actions.index("persist_exposed_rooms()") < actions.index("DPSBridgeRuntime.refresh_exposure_runtime()")
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        "persistence-lag fixture did not keep PersistGetValue stale",
        'api_get("/api/rooms", 9001)', 'api_get("/api/rooms", 9002)',
        'api_get("/api/system/rooms", 9003)', 'api_get("/api/rooms", 9004)',
        "duplicate Add Exposed Room created duplicate state",
        "Garage exposure did not survive Director restart model",
        "Remove Exposed Room did not immediately clear Garage",
    ):
        assert marker in harness


def test_v0819_online_listener_clears_only_stale_listener_error() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    callback = driver.split("function OnServerStatusChanged", 1)[1].split(
        "function OnServerConnectionStatusChanged", 1
    )[0]
    assert 'tostring(last_error):find("^listener error:")' in callback
    assert 'last_error = "None"' in callback
    assert 'update_property("Last Error", last_error)' in callback
    assert "cleared stale listener error after ONLINE confirmation" in callback


def test_v086_manual_assignments_are_additive_configuration_only() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    actions = driver.split("function DPSBridgeRuntime.add_source_assignment_action", 1)[1].split(
        "function DPSBridgeRuntime.list_source_assignments_action", 1
    )[0]
    assert 'Properties["Room Source IDs"]' in driver
    assert "selected proxy is not classified as an eligible" in driver
    assert "C4:SendToDevice" not in actions
    assert "configure_sources(false)" in driver
    assert "configuration only; no source command sent" in actions


def test_v088_driver_init_obeys_property_lifecycle_boundary() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    init = driver.split("function OnDriverInit", 1)[1].split("function OnDriverLateInit", 1)[0]
    late = driver.split("function OnDriverLateInit", 1)[1].split("function OnDriverDestroyed", 1)[0]
    assert "C4:UpdateProperty" not in init
    assert "update_property(" not in init
    assert "set_status(" not in init
    assert "property_updates_allowed = true" in late
    assert "DPSBridgeRuntime.ensure_api_token" in late
    assert late.index("DPSBridgeRuntime.ensure_api_token") < late.index("start_server")


def test_v088_api_token_is_random_encrypted_and_restart_safe() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    assert 'API_TOKEN_PERSIST_KEY = "ApiTokenV1"' in driver
    assert driver.count('C4:UUID("RANDOM")') == 2
    assert "C4:PersistGetValue(API_TOKEN_PERSIST_KEY, true)" in driver
    assert "C4:PersistSetValue(API_TOKEN_PERSIST_KEY, value, true)" in driver
    assert "DPSBridgeRuntime.active_api_token" in driver
    assert 'C4:UpdateProperty("API Token", token)' in driver
    assert "value intentionally not logged" in driver


def test_v088_executable_fresh_install_harness_covers_empty_and_upgrade_state() -> None:
    harness = (ROOT / "tests" / "control4_fresh_install_harness.lua").read_text(encoding="utf-8")
    for marker in (
        '["API Token"] = ""', "forbidden_updates == 0",
        "persisted.ApiTokenV1 == fresh_token", "uuid_calls == 2",
        "restart regenerated the token", "configured upgrade token changed",
        "create_server_calls == 1", "room_discovery_calls == 1",
        'Properties["Exposed Rooms"] == "None"',
    ):
        assert marker in harness


def test_v0811_diagnostics_do_not_add_chunk_level_lua_locals() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    diagnostics = driver.split("function DPSBridgeRuntime.trace_source_decision()", 1)[1].split(
        "function ExecuteCommand", 1
    )[0]
    assert "function DPSBridgeRuntime.trace_source_decision()" in driver
    assert "function DPSBridgeRuntime.forget_site_discovery_state()" in driver
    assert "local function DPSBridgeRuntime.trace_source_decision" not in driver
    assert "local function DPSBridgeRuntime.forget_site_discovery_state" not in driver
    assert "local VERSION" not in diagnostics


def test_v086_favourites_are_global_and_target_room_comes_from_request() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    favourites = driver.split("local function configure_favourites(", 1)[1].split(
        "reload_room_configuration", 1
    )[0]
    assert "#fields >= 3" in driver
    assert "global_favourites" in favourites
    assert "legacy room-qualified favourite globalised" in driver
    assert "primary_room_id" not in favourites
    assert "room.favourites[#room.favourites + 1]" in favourites
    branch = driver.split('elseif kind == "favourite" then', 1)[1].split(
        "elseif REMOTE_COMMANDS[kind]", 1
    )[0]
    fallback = driver.split("function DPSBridgeRuntime.dispatch_composer_favourite", 1)[1].split(
        "local function resolve_remote_target", 1
    )[0]
    assert 'C4:SetVariable("Target Room ID", tostring(room.id))' in fallback
    assert 'C4:SetVariable("Target Room Name", room.name)' in fallback
    assert 'C4:SetVariable("Provider", favourite.provider)' in fallback
    assert 'C4:SetVariable("Favourite ID", favourite.id)' in fallback
    assert 'C4:SetVariable("Favourite Name", favourite.name)' in fallback
    assert "C4:FireEventByID(1)" in fallback
    assert "C4:SendToDevice" not in fallback
    assert "DPSBridgeRuntime.favourite_routed_to_room(favourite, room)" in driver


def test_v083_initial_hydration_is_excluded_from_storm_counter() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    callback = driver.split("function OnWatchedVariableChanged", 1)[1].split(
        "local function environment_value", 1
    )[0]
    assert callback.index("if not storm_monitoring_active") < callback.index('record_activity("events")')
    assert 'C4:SetTimer(3000' in driver
    assert "runtime storm counter paused" in driver
    assert "runtime storm monitoring active" in driver


def test_v0831_bulk_room_exposure_is_additive_idempotent_and_armed() -> None:
    driver = (DRIVER / "driver.lua").read_text(encoding="utf-8")
    xml = (DRIVER / "driver.xml").read_text(encoding="utf-8")
    assert 'local VERSION = "0.8.31"' in driver
    assert "<version>43</version>" in xml
    for command in (
        "EXPOSE_ALL_ROOMS", "EXPOSE_ROOMS_WITH_MEDIA", "REMOVE_ALL_EXPOSED_ROOMS"
    ):
        assert command in driver and command in xml
    bulk = driver.split("function DPSBridgeRuntime.expose_rooms_action", 1)[1].split(
        "function DPSBridgeRuntime.remove_exposed_room_action", 1
    )[0]
    assert "for _, room in ipairs(discovered_rooms)" in bulk
    assert "explicit_exposed_ids[room.id] = true" in bulk
    assert "room.sources or {}" in bulk
    assert "persist_exposed_rooms()" in bulk
    assert "DPSBridgeRuntime.refresh_exposure_runtime()" in bulk
    removal = driver.split("function DPSBridgeRuntime.clear_exposed_rooms_action", 1)[1].split(
        "function DPSBridgeRuntime.list_exposed_rooms_action", 1
    )[0]
    assert 'property_enabled("Room Exposure Removal Armed", "Yes")' in removal
    assert 'update_property("Room Exposure Removal Armed", "No")' in removal


def test_ha_v096_reloads_when_bridge_exposure_changes() -> None:
    setup = (INTEGRATION / "__init__.py").read_text(encoding="utf-8")
    coordinator = (INTEGRATION / "coordinator.py").read_text(encoding="utf-8")
    assert "configured_rooms is None" in setup
    assert "follow_bridge_exposure" in coordinator
    assert "exposed = await self.client.get_rooms()" in coordinator
    assert "set(exposed_ids) != set(self.room_ids)" in coordinator
    assert "async_reload(self.entry_id)" in coordinator
    event = coordinator.split("def _event_received", 1)[1].split(
        "async def async_shutdown", 1
    )[0]
    assert "room_id not in self.room_ids" in event
    assert "self._schedule_entry_reload()" in event


def test_v087_live_graph_fixture_has_five_garage_watch_and_real_tunein_proxy() -> None:
    model_test = (ROOT / "tests" / "test_source_model.py").read_text(encoding="utf-8")
    for proxy in (2393, 1489, 2579, 2659, 2186, 2222):
        assert str(proxy) in model_test
    assert "assert len(listen) == 1" in model_test
    assert "{2393, 1489, 2579, 2659, 2186}" in model_test
