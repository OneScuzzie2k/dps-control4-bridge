"""Contracts for the public HA distribution; driver tests live privately."""
from pathlib import Path
import json
import zipfile

ROOT = Path(__file__).parents[1]
INTEGRATION = ROOT / "custom_components/dps_control4"


def test_hacs_manifest_and_package():
    manifest = json.loads((INTEGRATION / "manifest.json").read_text())
    assert manifest["domain"] == "dps_control4"
    assert manifest["version"] == "0.11.0"
    assert manifest["config_flow"] is True
    assert json.loads((ROOT / "hacs.json").read_text())["name"] == "DP-Solutions Control4"
    with zipfile.ZipFile(ROOT / "dist/dps_control4.zip") as archive:
        assert "dps_control4/manifest.json" in archive.namelist()
        assert "dps_control4/frontend/dps-control4-room-card.js" in archive.namelist()
        assert not any("__pycache__" in n or n.endswith(".pyc") or ".private" in n for n in archive.namelist())


def test_card_copies_match_source():
    expected = (ROOT / "frontend/dps-control4-room-card.js").read_bytes()
    assert (INTEGRATION / "frontend/dps-control4-room-card.js").read_bytes() == expected
    assert (ROOT / "dist/dps-control4-room-card.js").read_bytes() == expected
