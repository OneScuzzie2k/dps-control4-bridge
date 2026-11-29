"""Tests for safe Control4 media parsing without a Home Assistant runtime."""

from __future__ import annotations

import importlib.util
from pathlib import Path

MODULE_PATH = Path(__file__).parents[1] / "custom_components" / "dps_control4" / "metadata.py"
SPEC = importlib.util.spec_from_file_location("dps_control4_metadata_standalone", MODULE_PATH)
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)
parse_control4_media = MODULE.parse_control4_media
clean_media_value = MODULE.clean_media_value


def test_control4_xml_is_parsed_to_clean_fields() -> None:
    result = parse_control4_media(
        {
            "current_media": "<media><title>Premier League Netbusters</title><artist>Sky Sports</artist><album>Garage</album></media>"
        }
    )
    assert result["title"] == "Premier League Netbusters"
    assert result["artist"] == "Sky Sports"
    assert result["album"] == "Garage"
    assert "<" not in "".join(value or "" for value in result.values())


def test_malformed_or_nested_raw_xml_is_never_a_title() -> None:
    assert parse_control4_media({"current_media": "<media><title>broken"})["title"] is None
    assert parse_control4_media({"media_title": "<title>raw</title>"})["title"] is None


def test_plain_media_and_explicit_fields_still_work() -> None:
    assert parse_control4_media({"current_media": "BBC Radio 1Xtra"})["title"] == "BBC Radio 1Xtra"
    assert parse_control4_media({"media_artist": "BBC Radio"})["artist"] == "BBC Radio"


def test_companion_placeholders_are_suppressed_by_same_policy() -> None:
    for value in ("no desc", "unknown", "No media selected", "<media>raw</media>", ""):
        assert clean_media_value(value) is None
