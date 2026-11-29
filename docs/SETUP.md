# Setup for HA/card 0.10.0

1. Update the existing bridge instance in Composer with the protected driver supplied by DP-Solutions. Preserve the instance to retain programming and settings. Confirm the listener is running before updating HA.
2. Install the public HA integration from `OneScuzzie2k/dps-control4-bridge` using HACS/Marketplace and restart HA.
3. Open setup or reauthentication. Copy the controller request code to DP-Solutions and paste the licence they issue. A key for another controller is rejected. The API bearer token is separate from the licence.
4. Use Configure > Rooms to choose which discovered rooms HA enables. The driver automatically discovers rooms with AV endpoints or available sources. Use Refresh Control4 after project routing changes.
5. Use Configure > Source mapping to associate optional HA companions, choose control adapters and adjust source visibility. Control4 remains authoritative for routing, volume, mute and power.
6. Register `/dps_control4/room-card.js` as a dashboard JavaScript module, replacing the previous resource registration for this card. Select `custom:dps-control4-room-card` in the card editor.

Audio-only rooms display Listen without a Watch tab. Video-only rooms display Watch. Rooms with both expose both choices. Transport and remote controls come from reported source capabilities or a configured HA companion. This does not add commands the source driver cannot perform.

TuneIn favourites using `composer_fallback` still require the Favourite Requested event programmed in Composer for the requested room and station. A dispatch acknowledgement does not prove playback; verify room feedback. Keep the same driver instance during updates to retain programming.

For manual installation, extract `dist/dps_control4.zip` into `/config/custom_components/` and restart HA. The archive contains the `dps_control4` directory. The card is bundled and also supplied separately in `dist`.
