# DP-Solutions Control4 Bridge 0.8.31

A local, bearer-authenticated whole-home Control4 bridge for Home Assistant. One DriverWorks instance exposes multiple rooms over HTTP/SSE; Home Assistant represents the bridge as a hub with one child device per enabled room.

Current versions are Control4 v0.8.31 / XML build 43, Home Assistant v0.9.6, and room card v0.9.8. Control4 provides additive bulk room exposure, while HA creates newly exposed room entities without a manual re-add. The card editor can independently hide rooms from a particular card's dropdown without changing Control4 exposure, HA entities, or source visibility.

Artifacts:

- `control4/dps_control4_bridge.c4z`
- `dist/dps_control4.zip`
- `dist/dps-control4-room-card.js`
- `dist/dps-control4-room-card.zip`

TuneIn favourites remain deliberately routed through the project’s Composer **Favourite Requested** programming. Public DriverWorks media-database calls are diagnostic only: the SDK does not document a provider-independent command for starting TuneIn’s private favourite identifier.

```powershell
pytest -q
python scripts/build.py
```

Building does not deploy anything. See `docs/SETUP.md`, `docs/MIGRATION.md`, `docs/API.md`, and `docs/CONTROL4_SDK_FINDINGS.md`.

## Install with HACS

Add `https://github.com/OneScuzzie2k/dps-control4-bridge` as a custom **Integration** repository in HACS, download it, and restart Home Assistant. Configure the existing DP-Solutions Control4 entry; do not create a duplicate. The Control4 driver and dashboard card are separate downloads listed above.

## Development

Use Python 3.13 and Node.js. Install test dependencies with `python -m pip install -r requirements-dev.txt`, then run `python -m pytest -q` and `python scripts/build.py`. Source for the integration is in `custom_components/dps_control4`.
