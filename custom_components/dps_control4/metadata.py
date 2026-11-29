"""Normalized, XML-safe room media metadata."""
from __future__ import annotations
from html import unescape
import re
from typing import Any
from xml.etree import ElementTree

_MARKUP = re.compile(r"<[^>]+>")
_OUTPUT_KEYS = {
    "media_title": ("title", "programme", "program", "track", "name"),
    "media_artist": ("artist", "performer", "creator"),
    "media_album": ("album", "collection"),
    "media_channel": ("channel", "channelname", "station", "mediastation"),
    "media_channel_number": ("channelnumber", "channelnum"),
    "media_series_title": ("seriestitle", "series"),
    "media_season": ("season", "seasonnumber"),
    "media_episode": ("episode", "episodename", "episodenumber"),
    "media_app": ("appname", "application", "app"),
    "media_content_type": ("contenttype", "mediatype"),
    "media_image_url": ("artworkurl", "imageurl", "coverurl", "artwork", "image", "cover"),
    "station_name": ("station", "stationname", "mediastation"),
}

def _clean(value: Any) -> str | None:
    if value is None or isinstance(value, (dict, list, tuple)): return None
    text = unescape(str(value)).strip()
    if not text or _MARKUP.search(text) or text.lower() in {"no desc", "unknown", "no media selected"}: return None
    return text

def clean_media_value(value: Any) -> str | None: return _clean(value)
def _key(value: Any) -> str: return re.sub(r"[^a-z0-9]", "", str(value).rsplit("}", 1)[-1].lower())

def _fields(room: dict[str, Any]) -> dict[str, str]:
    result: dict[str, str] = {}; raw = room.get("current_media")
    if isinstance(raw, dict): values = list(raw.items())
    elif isinstance(raw, str) and raw.strip().startswith("<"):
        try:
            root = ElementTree.fromstring(raw)
            values = [(node.tag, node.text) for node in root.iter()] + [(name, value) for node in root.iter() for name, value in node.attrib.items()]
        except (ElementTree.ParseError, ValueError): values = []
    elif clean := _clean(raw): values = [("title", clean)]
    else: values = []
    for key, raw_value in values:
        normalized, clean = _key(key), _clean(raw_value)
        if normalized and clean: result.setdefault(normalized, clean)
    return result

def parse_control4_media(room: dict[str, Any]) -> dict[str, str | None]:
    """Parse bridge fields without ever surfacing raw XML."""
    fields = _fields(room)
    result = {output: _clean(room.get(output)) or next((fields[key] for key in keys if fields.get(key)), None) for output, keys in _OUTPUT_KEYS.items()}
    result.update(title=result["media_title"], artist=result["media_artist"], album=result["media_album"], artwork_url=result["media_image_url"])
    return result

def build_current_media(room: dict[str, Any], active_source_name: str | None, companion_state: Any = None) -> dict[str, Any]:
    """Apply companion > Control4 > source fallback to one stable schema."""
    c4 = parse_control4_media(room); fields = _fields(room); attrs = companion_state.attributes if companion_state else {}
    selected = room.get("selected_favourite"); selected_name = selected.get("name") if isinstance(selected, dict) else selected
    provider = str((selected.get("provider") if isinstance(selected, dict) else None) or room.get("media_provider") or fields.get("provider") or "")
    tunein = provider.lower() == "tunein" or str(room.get("media_source_device") or fields.get("medsrcdev")) == "849"
    result: dict[str, Any] = {"active_source_name": "TuneIn" if tunein else _clean(active_source_name), "active_source_kind": room.get("selected_source_kind")}
    mapping = {"media_title": ("media_title",), "media_artist": ("media_artist",), "media_album": ("media_album_name",), "media_channel": ("media_channel",), "media_channel_number": ("media_channel_number",), "media_series_title": ("media_series_title",), "media_season": ("media_season",), "media_episode": ("media_episode",), "media_app": ("app_name", "source"), "media_content_type": ("media_content_type",), "media_image_url": ("entity_picture",), "station_name": ("media_station",)}
    for output, names in mapping.items(): result[output] = next((_clean(attrs.get(name)) for name in names if _clean(attrs.get(name))), None) or c4.get(output)
    if tunein:
        result["station_name"] = result.get("station_name") or _clean(selected_name) or _clean(room.get("media_station"))
        result["media_channel"] = result.get("media_channel") or result["station_name"]
    stream = str(room.get("stream_status") or room.get("streamStatus") or fields.get("streamstatus") or "").lower()
    result["playback_state"] = _clean(companion_state.state) if companion_state else ("playing" if "playing" in stream else None)
    result["media_title"] = result.get("media_title") or result.get("station_name") or result["active_source_name"]
    return result
