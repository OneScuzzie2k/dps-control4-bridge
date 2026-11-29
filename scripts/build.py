"""Build the public integration and card; the encrypted driver builds privately."""
from __future__ import annotations
import argparse
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def build(integration_only: bool = False) -> None:
    integration = ROOT / "custom_components/dps_control4"
    card = ROOT / "frontend/dps-control4-room-card.js"
    bundled = integration / "frontend/dps-control4-room-card.js"
    bundled.parent.mkdir(exist_ok=True)
    shutil.copyfile(card, bundled)
    output = ROOT / "dist"
    output.mkdir(exist_ok=True)
    with zipfile.ZipFile(output / "dps_control4.zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(integration.rglob("*")):
            if path.is_file() and "__pycache__" not in path.parts and path.suffix not in (".pyc", ".pyo"):
                archive.write(path, Path("dps_control4") / path.relative_to(integration))
    if not integration_only:
        shutil.copyfile(card, output / card.name)
        with zipfile.ZipFile(output / "dps-control4-room-card.zip", "w", zipfile.ZIP_DEFLATED) as archive:
            archive.write(card, card.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--integration-only", action="store_true")
    parser.add_argument("--ha-only", action="store_true", help="Compatibility alias: build integration and card")
    args = parser.parse_args()
    build(integration_only=args.integration_only)
