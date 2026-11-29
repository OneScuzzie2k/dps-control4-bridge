"""Create deterministic, manually installable archives without deploying them."""

from __future__ import annotations

import argparse
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).parents[1]
CONTROL4_VERSION = "0.8.31"


def validate_control4_version_sources() -> None:
    """Refuse to package a driver whose embedded version sources disagree."""
    xml = (ROOT / "control4" / "driver.xml").read_text(encoding="utf-8")
    lua = (ROOT / "control4" / "driver.lua").read_text(encoding="utf-8")
    documentation = (ROOT / "control4" / "documentation.html").read_text(encoding="utf-8")
    expected = CONTROL4_VERSION
    if f"<default>{expected}</default>" not in xml:
        raise RuntimeError(f"driver.xml does not declare Control4 version {expected}")
    if f'local VERSION = "{expected}"' not in lua:
        raise RuntimeError(f"driver.lua does not declare Control4 version {expected}")
    if f"Driver version:</strong> {expected}" not in documentation:
        raise RuntimeError(f"documentation.html does not declare Control4 version {expected}")


def add_tree(archive: zipfile.ZipFile, source: Path, prefix: str = "") -> None:
    for path in sorted(source.rglob("*")):
        if path.is_file() and "__pycache__" not in path.parts:
            archive.write(path, Path(prefix) / path.relative_to(source))


def build(
    control4_only: bool = False,
    ha_only: bool = False,
    integration_only: bool = False,
) -> None:
    driver_out = ROOT / "control4" / "dps_control4_bridge.c4z"
    obsolete_driver_out = ROOT / "control4" / "DP-Solutions_Control4_HA_Bridge.c4z"
    ha_out = ROOT / "dist" / "dps_control4.zip"
    card_out = ROOT / "dist" / "dps-control4-room-card.js"
    card_zip = ROOT / "dist" / "dps-control4-room-card.zip"
    outputs = ((driver_out,) if control4_only else (ha_out,) if integration_only else
               (ha_out, card_out, card_zip) if ha_only else
               (driver_out, ha_out, card_out, card_zip))
    for output in outputs:
        output.parent.mkdir(parents=True, exist_ok=True)
        output.unlink(missing_ok=True)
    if not ha_only and not integration_only:
        obsolete_driver_out.unlink(missing_ok=True)

    if not ha_only and not integration_only:
        validate_control4_version_sources()
        with zipfile.ZipFile(driver_out, "w", zipfile.ZIP_DEFLATED) as archive:
            for name in ("driver.xml", "driver.lua", "documentation.html"):
                archive.write(ROOT / "control4" / name, name)

    if not control4_only:
        with zipfile.ZipFile(ha_out, "w", zipfile.ZIP_DEFLATED) as archive:
            add_tree(archive, ROOT / "custom_components" / "dps_control4", "dps_control4")
    if not control4_only and not integration_only:
        shutil.copyfile(ROOT / "frontend" / "dps-control4-room-card.js", card_out)
        with zipfile.ZipFile(card_zip, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.write(card_out, card_out.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--control4-only", action="store_true")
    parser.add_argument("--ha-only", action="store_true")
    parser.add_argument("--integration-only", action="store_true")
    args = parser.parse_args()
    if sum((args.control4_only, args.ha_only, args.integration_only)) > 1:
        parser.error("build-only switches are mutually exclusive")
    build(
        control4_only=args.control4_only,
        ha_only=args.ha_only,
        integration_only=args.integration_only,
    )
