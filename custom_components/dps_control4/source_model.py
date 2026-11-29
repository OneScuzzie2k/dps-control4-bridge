"""Source, assignment, and topology normalization for Control4 inventories."""

from __future__ import annotations

from collections.abc import Iterable
from typing import Any


def source_choices(sources: dict[str, list[dict[str, Any]]]) -> list[dict[str, Any]]:
    """Build the native HA source picker for both AV kinds without ambiguous labels."""
    rows = [(kind, item) for kind in ("watch", "listen") for item in sources.get(kind, [])
            if item.get("selection_mode") != "favourite_group"]
    counts: dict[str, int] = {}
    for _, item in rows:
        name = str(item.get("name", ""))
        counts[name] = counts.get(name, 0) + 1
    return [{"name": f'{item["name"]} ({kind.title()})' if counts[str(item["name"])] > 1 else item["name"],
             "source_name": item["name"], "kind": kind, "device_id": item["device_id"]}
            for kind, item in rows]

SOURCE_CLASSES = {
    "physical_source",
    "logical_source",
    "media_service",
    "favourite_group",
    "infrastructure",
    "endpoint",
    "receiver_service",
    "unknown",
}
SELECTABLE_CLASSES = {"physical_source", "logical_source", "media_service", "favourite_group"}


def retain_source_inventory(
    retained: dict[str, list[dict[str, Any]]] | None,
    observed: dict[str, list[dict[str, Any]]] | None,
) -> dict[str, list[dict[str, Any]]]:
    """Keep the last non-empty per-kind inventory across transient state updates."""
    result = {
        kind: [dict(item) for item in (retained or {}).get(kind, [])]
        for kind in ("watch", "listen")
    }
    for kind in ("watch", "listen"):
        incoming = (observed or {}).get(kind)
        if isinstance(incoming, list) and incoming:
            result[kind] = [dict(item) for item in incoming]
    return result


def merge_room_inventory(
    room: dict[str, Any], inventory: dict[str, list[dict[str, Any]]] | None
) -> dict[str, Any]:
    """Return a room state whose source catalogue is independent of live power state."""
    result = dict(room)
    result["sources"] = retain_source_inventory(inventory, room.get("sources"))
    return result


def select_enabled_room_ids(
    available: Iterable[dict[str, Any]],
    exposed: Iterable[dict[str, Any]],
    configured: Iterable[str] | None,
) -> list[str]:
    """Separate whole-home discovery from opt-in HA entity exposure."""
    available_ids = [str(room["id"]) for room in available if room.get("id") is not None]
    if configured is None:
        return [str(room["id"]) for room in exposed if room.get("id") is not None]
    wanted = {str(room_id) for room_id in configured}
    return [room_id for room_id in available_ids if room_id in wanted]


def _contains(context: str, values: tuple[str, ...]) -> bool:
    return any(value in context for value in values)


def classify_candidate(source: dict[str, Any], origin: str | None = None) -> tuple[str, bool]:
    """Classify old/missing bridge records conservatively; routability is not eligibility."""
    explicit = str(source.get("classification", "")).lower()
    if explicit in SOURCE_CLASSES:
        return explicit, explicit in SELECTABLE_CLASSES
    proxy_id = str(source.get("proxy_id", source.get("device_id", "")))
    context = " ".join(
        str(source.get(key, "")).lower()
        for key in ("name", "control4_name", "driver", "model", "proxy_type", "binding_context")
    )
    if proxy_id == "100002" or "digital media" in context:
        return "infrastructure", False
    if "tunein" in context:
        return "media_service", True
    if _contains(context, ("matrix", "avswitch", "av switch", "switcher", "virtual amp", "network file storage")):
        return "infrastructure", False
    if _contains(context, ("receiver", "amplifier", " avr ")):
        return "receiver_service", False
    if _contains(context, (" endpoint", "room endpoint", "audio endpoint", "video endpoint", "television", " tv proxy", "projector")):
        return "endpoint", False
    if _contains(context, ("controller audio", "control4 controller", "ea-", "hc-")):
        return "infrastructure", False
    if _contains(context, ("sky q", "satellite", "apple tv", "playstation", "xbox", "blu-ray", "dvd", "roku")):
        return "physical_source", True
    if origin in {"live_learned", "manual", "legacy"}:
        return "logical_source", True
    return "unknown", False


def assignment_key(assignment: dict[str, Any]) -> str:
    """Return canonical room/source identity without using its friendly name."""
    return "|".join(
        (
            str(assignment.get("room_id", "")),
            str(assignment.get("source_kind", assignment.get("kind", ""))),
            str(assignment.get("proxy_id", assignment.get("device_id", ""))),
        )
    )


def build_physical_inventory(assignments: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """Deduplicate sources while retaining every room assignment and route."""
    inventory: dict[str, dict[str, Any]] = {}
    seen_assignments: set[str] = set()
    for raw in assignments:
        assignment = dict(raw)
        key = assignment_key(assignment)
        if key in seen_assignments:
            continue
        seen_assignments.add(key)
        classification, eligible = classify_candidate(assignment, str(assignment.get("origin", "")))
        physical_id = str(
            assignment.get("physical_source_id")
            or assignment.get("service_proxy_id")
            or assignment.get("proxy_id")
            or assignment.get("device_id")
        )
        source = inventory.setdefault(
            physical_id,
            {
                "physical_source_id": physical_id,
                "proxy_id": assignment.get("service_proxy_id")
                or assignment.get("proxy_id")
                or assignment.get("device_id"),
                "name": assignment.get("name") or assignment.get("control4_name") or physical_id,
                "classification": classification,
                "source_eligible": eligible,
                "kinds": set(),
                "available_rooms": {},
                "assignments": [],
            },
        )
        kind = str(assignment.get("source_kind", assignment.get("kind", "")))
        if kind:
            source["kinds"].add(kind)
        room_id = str(assignment.get("room_id", ""))
        if room_id:
            source["available_rooms"][room_id] = assignment.get("room_name", room_id)
        source["assignments"].append(assignment)
    result = []
    for source in inventory.values():
        source["kinds"] = sorted(source["kinds"])
        source["available_rooms"] = [
            {"id": room_id, "name": name}
            for room_id, name in sorted(source["available_rooms"].items(), key=lambda item: str(item[1]).lower())
        ]
        result.append(source)
    return sorted(result, key=lambda source: str(source["name"]).lower())
