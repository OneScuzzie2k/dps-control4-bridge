"""Bridge-wide source mappings and conservative Home Assistant matching."""

from __future__ import annotations

import re
from typing import Any, Iterable

CONTROL_ADAPTERS = (
    "auto",
    "control4_native",
    "home_assistant_remote",
    "home_assistant_media_player",
    "none",
)


def mapping_key(kind: str, proxy_id: str | int) -> str:
    """Return the shared mapping identity, independent of room assignment."""
    return f"{kind}:{proxy_id}"


def visibility_key(room_id: str | int, kind: str, proxy_id: str | int) -> str:
    """Return the room-scoped source visibility identity."""
    return f"{room_id}:{kind}:{proxy_id}"


def visibility_value(
    values: dict[str, Any], room_id: str | int, kind: str, proxy_id: str | int
) -> bool:
    """Read current, legacy room-scoped, and legacy global visibility safely."""
    for key in (
        visibility_key(room_id, kind, proxy_id),
        f"{room_id}|{kind}|{proxy_id}",
        mapping_key(kind, proxy_id),
    ):
        if key in values:
            return bool(values[key])
    return True


def apply_visibility_action(
    values: dict[str, Any], assignment_keys: Iterable[str], action: str,
    reset_keys: Iterable[str] = (),
) -> dict[str, Any]:
    """Apply bulk visibility without mutating the caller or unrelated options."""
    result = dict(values)
    keys = list(assignment_keys)
    if action == "show_all":
        result.update({key: True for key in keys})
    elif action == "hide_all":
        result.update({key: False for key in keys})
    elif action == "reset":
        for key in (*keys, *list(reset_keys)):
            result.pop(key, None)
    return result


def build_unique_source_rows(rooms: Iterable[dict[str, Any]]) -> list[dict[str, Any]]:
    """Show each kind/proxy once while retaining every available room."""
    rows: dict[str, dict[str, Any]] = {}
    for room in rooms:
        room_id, room_name = str(room.get("id", "")), str(room.get("name", "Unknown room"))
        for kind in ("watch", "listen"):
            for source in room.get("sources", {}).get(kind, []):
                proxy_id = source.get("proxy_id", source.get("device_id"))
                if proxy_id in (None, "", 0, "0"):
                    continue
                key = mapping_key(kind, proxy_id)
                row = rows.setdefault(
                    key,
                    {
                        "key": key,
                        "kind": kind,
                        "proxy_id": str(proxy_id),
                        "name": str(source.get("control4_name") or source.get("name") or proxy_id),
                        "classification": str(source.get("classification") or "unknown"),
                        "driver": str(source.get("driver") or ""),
                        "rooms": {},
                    },
                )
                row["rooms"][room_id] = room_name
    result = []
    for row in rows.values():
        row["available_rooms"] = [
            {"id": room_id, "name": name}
            for room_id, name in sorted(row.pop("rooms").items(), key=lambda item: item[1].lower())
        ]
        result.append(row)
    return sorted(result, key=lambda row: (row["kind"] != "watch", row["name"].lower(), row["proxy_id"]))


def _normalise(value: Any) -> str:
    return " ".join(re.findall(r"[a-z0-9]+", str(value or "").lower()))


def conservative_match(source: dict[str, Any], candidates: Iterable[dict[str, Any]]) -> dict[str, Any] | None:
    """Return only a strong device/entity-name match; area alone never matches."""
    wanted = _normalise(source.get("name"))
    if len(wanted) < 4:
        return None
    ranked: list[tuple[int, dict[str, Any]]] = []
    for candidate in candidates:
        names = [_normalise(value) for value in candidate.get("names", []) if value]
        score = 0
        if wanted in names:
            score = 100
        elif any(len(name) >= 4 and (wanted in name or name in wanted) for name in names):
            score = 85
        else:
            wanted_tokens = set(wanted.split()) - {"tv", "player", "media", "room"}
            for name in names:
                name_tokens = set(name.split()) - {"tv", "player", "media", "room"}
                overlap = wanted_tokens & name_tokens
                if len(overlap) >= 2 and overlap == wanted_tokens:
                    score = max(score, 80)
        if score >= 80:
            ranked.append((score, candidate))
    ranked.sort(key=lambda item: (-item[0], str(item[1].get("name", "")).lower()))
    if not ranked or (len(ranked) > 1 and ranked[0][0] == ranked[1][0]):
        return None
    return ranked[0][1]


def default_adapter(source: dict[str, Any], target: dict[str, Any] | None = None) -> str:
    """Choose a safe default without installation-specific IDs."""
    target = target or {}
    driver = str(source.get("driver", "")).lower()
    classification = str(source.get("classification", "")).lower()
    if "satellite" in driver or "cable" in driver:
        return "control4_native"
    if classification == "receiver_service" and target.get("media_player"):
        return "home_assistant_media_player"
    if target.get("remote"):
        return "home_assistant_remote"
    if target.get("media_player"):
        return "home_assistant_media_player"
    return "none"
