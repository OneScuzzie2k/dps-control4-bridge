"""Behavioral tests for v0.8.2 source/assignment separation."""

from __future__ import annotations

import importlib.util
from pathlib import Path

MODULE_PATH = Path(__file__).parents[1] / "custom_components" / "dps_control4" / "source_model.py"
SPEC = importlib.util.spec_from_file_location("dps_control4_source_model_standalone", MODULE_PATH)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)
build_physical_inventory = MODULE.build_physical_inventory
classify_candidate = MODULE.classify_candidate
select_enabled_room_ids = MODULE.select_enabled_room_ids
retain_source_inventory = MODULE.retain_source_inventory
merge_room_inventory = MODULE.merge_room_inventory


def assignment(proxy: int, room: int, name: str, kind: str = "watch", **extra):
    return {
        "proxy_id": proxy, "device_id": proxy, "room_id": room,
        "room_name": f"Room {room}", "name": name, "source_kind": kind,
        "routable": True, **extra,
    }


def test_one_shared_apple_tv_is_one_source_with_four_assignments() -> None:
    inventory = build_physical_inventory(
        assignment(2579, room, "Cabinet Apple TV") for room in (1, 2, 3, 4)
    )
    assert len(inventory) == 1
    assert len(inventory[0]["assignments"]) == 4
    assert len(inventory[0]["available_rooms"]) == 4


def test_two_sky_boxes_remain_two_sources_across_many_rooms() -> None:
    rows = [assignment(proxy, room, "Sky Q") for proxy in (2393, 1489) for room in (1, 2, 3, 4)]
    assert len(build_physical_inventory(rows)) == 2


def test_sky_q_1489_additive_override_keeps_lounge_and_garage() -> None:
    rows = [
        assignment(1489, 9, "Sky Q 4K UHD", origin="binding_topology"),
        assignment(1489, 802, "Sky Q 4K UHD", origin="binding_topology"),
        assignment(1489, 1063, "Sky Q 4K UHD", origin="manual"),
    ]
    inventory = build_physical_inventory(rows)
    assert len(inventory) == 1
    assert inventory[0]["proxy_id"] == 1489
    assert {room["id"] for room in inventory[0]["available_rooms"]} == {"9", "802", "1063"}


def test_per_room_assignment_union_retains_all_evidence_origins() -> None:
    rows = [
        assignment(2579, 1063, "Apple TV", origin="binding_topology"),
        assignment(2393, 1063, "Sky Q", origin="live_learned"),
        assignment(1489, 1063, "Sky Q 4K UHD", origin="manual"),
        assignment(1489, 9, "Sky Q 4K UHD", origin="binding_topology"),
    ]
    inventory = build_physical_inventory(rows)
    by_proxy = {item["proxy_id"]: item for item in inventory}
    assert set(by_proxy) == {1489, 2393, 2579}
    assert {room["id"] for room in by_proxy[1489]["available_rooms"]} == {"9", "1063"}


def test_matrix_is_infrastructure_but_source_route_survives() -> None:
    classification, eligible = classify_candidate({"proxy_id": 50, "name": "HDMI Matrix", "routable": True})
    assert (classification, eligible) == ("infrastructure", False)
    source = build_physical_inventory([assignment(2579, 1, "Apple TV", route=[50])])[0]
    assert source["source_eligible"] is True
    assert source["assignments"][0]["route"] == [50]


def test_receiver_and_room_endpoint_are_not_promoted() -> None:
    assert classify_candidate({"name": "Garage AV Receiver", "routable": True}) == ("receiver_service", False)
    assert classify_candidate({"name": "Garage TV endpoint", "routable": True}) == ("endpoint", False)


def test_digital_media_is_not_tunein() -> None:
    assert classify_candidate({"proxy_id": 100002, "name": "Digital Media"}) == ("infrastructure", False)
    assert classify_candidate({"proxy_id": 1925, "name": "TuneIn Proxy"}) == ("media_service", True)


def test_tunein_favourite_group_uses_service_identity_not_digital_media() -> None:
    inventory = build_physical_inventory([
        assignment(
            1925, 1063, "TuneIn", kind="listen", classification="favourite_group",
            physical_source_id="service:tunein",
        )
    ])
    assert inventory[0]["physical_source_id"] == "service:tunein"
    assert inventory[0]["proxy_id"] == 1925
    assert inventory[0]["classification"] == "favourite_group"


def test_live_learning_and_manual_fallback_strengthen_unknown_sources() -> None:
    assert classify_candidate({"name": "Custom Source"}, "live_learned") == ("logical_source", True)
    assert classify_candidate({"name": "Dealer Source"}, "manual") == ("logical_source", True)


def test_assignment_deduplication_uses_room_kind_proxy_not_name() -> None:
    rows = [
        assignment(2393, 1063, "Sky Q"),
        assignment(2393, 1063, "Sky Q Mini"),
        assignment(2393, 1064, "Sky Q Main"),
    ]
    inventory = build_physical_inventory(rows)
    assert len(inventory) == 1
    assert len(inventory[0]["assignments"]) == 2


def test_garage_five_watch_sources_and_tunein_group_regression_fixture() -> None:
    rows = [
        assignment(2393, 1063, "Sky Q"),
        assignment(1489, 1063, "Sky Q 4K Main"),
        assignment(2579, 1063, "Apple TV"),
        assignment(2659, 1063, "Sony PlayStation 5"),
        assignment(2186, 1063, "Xbox Series X"),
        assignment(
            2222,
            1063,
            "TuneIn",
            kind="listen",
            classification="favourite_group",
            source_eligible=True,
            physical_source_id="service:tunein",
        ),
    ]
    inventory = build_physical_inventory(rows)
    watch = [item for item in inventory if "watch" in item["kinds"]]
    listen = [item for item in inventory if "listen" in item["kinds"]]
    assert {item["proxy_id"] for item in watch} == {2393, 1489, 2579, 2659, 2186}
    assert len(listen) == 1
    assert listen[0]["classification"] == "favourite_group"


def _reachable_rooms(edges, start, endpoints):
    graph = {}
    for producer, consumer in edges:
        graph.setdefault(producer, []).append(consumer)
    queue, visited, rooms = [start], {start}, set()
    while queue:
        current = queue.pop(0)
        for consumer in graph.get(current, []):
            if consumer in endpoints:
                rooms.add(endpoints[consumer])
            if consumer not in visited:
                visited.add(consumer)
                queue.append(consumer)
    return rooms


def test_v087_live_garage_graph_routes_non_root_sources_through_intermediates() -> None:
    """Model the supplied v0.8.6 edges without encoding room results in production."""
    edges = [
        (2579, 2219), (2659, 2219), (2186, 2219),
        (1492, 2393), (2393, 2219),
        (1547, 1489), (1489, 2717), (2717, 2219),
    ]
    endpoints = {2219: 1063}
    selectable = {2579, 2659, 2186, 2393, 1489}
    providers = {producer for producer, _ in edges}
    incoming = {consumer for _, consumer in edges}
    old_root_only_result = {
        proxy for proxy in providers - incoming
        if proxy in selectable and 1063 in _reachable_rooms(edges, proxy, endpoints)
    }
    assert old_root_only_result == {2579, 2659, 2186}
    accepted = {
        proxy for proxy in providers
        if proxy in selectable and 1063 in _reachable_rooms(edges, proxy, endpoints)
    }
    assert accepted == {2393, 1489, 2579, 2659, 2186}
    assert 2717 not in accepted
    assert _reachable_rooms(edges, 1489, endpoints) == {1063}


def test_fifteen_discovered_rooms_can_select_one_explicit_exposed_room() -> None:
    available = [{"id": room_id, "name": f"Room {room_id}"} for room_id in range(1, 16)]
    exposed = [{"id": 7, "name": "Garage"}]
    assert select_enabled_room_ids(available, exposed, None) == ["7"]
    assert select_enabled_room_ids(available, exposed, ["7", "12"]) == ["7", "12"]


def test_live_shared_apple_tv_2575_remains_one_source_with_five_rooms() -> None:
    rooms = ("Dining Room", "Equipment Room", "Kitchen", "Master Bedroom", "Tulisa Bedroom")
    rows = [
        {
            **assignment(2575, index, "Apple TV"),
            "room_name": room_name,
        }
        for index, room_name in enumerate(rooms, start=1)
    ]
    inventory = build_physical_inventory(rows)
    assert len(inventory) == 1
    assert inventory[0]["proxy_id"] == 2575
    assert {room["name"] for room in inventory[0]["available_rooms"]} == set(rooms)


def test_live_shared_satellite_sources_retain_multiple_room_assignments() -> None:
    rows = [
        assignment(proxy, room, name, origin="binding_topology")
        for proxy, name in ((1502, "Sky Q 1"), (1621, "Sky Q 2"))
        for room in (9, 802, 1063)
    ]
    inventory = build_physical_inventory(rows)
    by_proxy = {item["proxy_id"]: item for item in inventory}
    assert set(by_proxy) == {1502, 1621}
    assert all(len(item["assignments"]) == 3 for item in inventory)


def test_transient_empty_room_state_does_not_erase_source_inventory() -> None:
    retained = {
        "watch": [
            {"device_id": 2579, "name": "Apple TV"},
            {"device_id": 2393, "name": "Sky Q"},
        ],
        "listen": [{"device_id": 2222, "name": "TuneIn"}],
    }
    result = retain_source_inventory(retained, {"watch": [], "listen": []})
    assert result == retained
    room = merge_room_inventory({"id": "1063", "power": False, "sources": {}}, retained)
    assert room["power"] is False
    assert [source["device_id"] for source in room["sources"]["watch"]] == [2579, 2393]


def test_non_empty_inventory_refresh_replaces_only_observed_kind() -> None:
    retained = {"watch": [{"device_id": 1}], "listen": [{"device_id": 2}]}
    result = retain_source_inventory(retained, {"watch": [{"device_id": 3}], "listen": []})
    assert result["watch"] == [{"device_id": 3}]
    assert result["listen"] == [{"device_id": 2}]


def test_native_picker_includes_audio_and_disambiguates_shared_names():
    sources = {"watch": [{"name": "Shared", "device_id": 1}],
               "listen": [{"name": "Shared", "device_id": 1}, {"name": "Radio", "device_id": 2}]}
    choices = MODULE.source_choices(sources)
    assert [(c["name"], c["kind"]) for c in choices] == [
        ("Shared (Watch)", "watch"), ("Shared (Listen)", "listen"), ("Radio", "listen")]
    assert MODULE.source_choices({"watch": [], "listen": [{"name": "Radio", "device_id": 2}]})[0]["kind"] == "listen"
