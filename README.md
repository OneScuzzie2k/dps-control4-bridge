# DP-Solutions Control4 Bridge

Home Assistant integration and room card for the licensed DP-Solutions Control4 driver. HA and card version: 0.13.0. The protected driver is maintained privately and supplied separately by DP-Solutions.

The bridge discovers AV rooms and their routed sources from Control4. Audio-only rooms show Listen; video-only rooms show Watch; rooms with both offer both. HA exposes room power, volume, mute, available sources and the transport or remote commands supported by the source driver. Sources appear in rooms that can route them; physical installation location alone does not determine availability.

Protected driver 0.12.0 supports native Digital Audio sessions and configured shared physical audio sources such as a Sonos Port. Under Listen, **Playing in > Add room** adds another room to the existing audio stream. HA's standard `media_player.join` and `media_player.unjoin` actions are also supported. Membership follows Control4 feedback and each room keeps its own volume.

## Installation

Install the supplied protected Control4 driver first. Add `https://github.com/OneScuzzie2k/dps-control4-bridge` as a custom Integration repository in HACS/Marketplace, install it and restart HA. Keep an existing integration entry to preserve entities and settings.

HA displays a controller request code. Send it to DP-Solutions, then paste the supplied licence into HA. Licences are signed privately and bound to the controller MAC address. HA cannot issue licences. The controller validates the licence before serving AV data or accepting AV commands.

The bundled room card is served at `/dps_control4/room-card.js`. Register that URL as a JavaScript module in dashboard Resources, replacing the older resource for this card. Add `custom:dps-control4-room-card` and choose a room in its editor.

See [setup](docs/SETUP.md) and [migration](docs/MIGRATION.md). Some functions require Composer programming or an optional HA companion integration; unsupported commands are not inferred.

## Development

Use Python 3.13 and Node.js. Install `requirements-dev.txt`, run `python scripts/build.py`, then `python -m pytest -q`. The public build produces HA/card archives in `dist`; it does not build or deploy the private driver. Never commit controller credentials, customer licence records or issuer private keys.

Older unrestricted driver releases remain in Git history. Licensing a new version cannot revoke previously distributed software or guarantee resistance to a determined controller owner.

See [multiroom actions and feedback](docs/MULTIROOM.md) for wall-panel integration.
