# Setup for HA/card 0.13.0

1. Update the existing bridge instance in Composer with the protected driver supplied by DP-Solutions. Preserve the instance to retain programming and settings. Confirm the listener is running before updating HA.
2. Install the public HA integration from `OneScuzzie2k/dps-control4-bridge` using HACS/Marketplace and restart HA.
3. Open setup or reauthentication. Copy the controller request code to DP-Solutions and paste the licence they issue. A key for another controller is rejected. The API bearer token is separate from the licence.
4. Use Configure > Rooms to choose which discovered rooms HA enables. The driver automatically discovers rooms with AV endpoints or available sources. Use Refresh Control4 after project routing changes.
5. Use Configure > Source mapping to associate optional HA companions, choose control adapters and adjust source visibility. Control4 remains authoritative for routing, volume, mute and power.
6. Register `/dps_control4/room-card.js` as a dashboard JavaScript module, replacing the previous resource registration for this card. Select `custom:dps-control4-room-card` in the card editor.

Audio-only rooms display Listen without a Watch tab. Video-only rooms display Watch. Rooms with both expose both choices. Transport and remote controls come from reported source capabilities or a configured HA companion. This does not add commands the source driver cannot perform.

With protected driver 0.11.0 or newer, native Control4 Digital Audio rooms also expose audio groups. Under Listen, start music in one room, choose another room in **Playing in**, and press **Add room**. An idle room can instead choose a playing room under **Join audio** and press **Join**. **Leave/Remove** stops audio in the selected room while the other members continue. Room volumes remain independent.

HA also exposes the standard `media_player.join` action: target the room whose audio should continue and supply the additional rooms as `group_members`. `media_player.unjoin` removes its target room. Membership comes from Control4 feedback. Grouping is available for native Digital Audio sessions and verified shared physical sources; destination rooms must have the corresponding Control4 route; selecting the same TuneIn favourite separately does not create a group. Rooms must belong to the same enabled bridge entry. The join/leave controls appear only under Listen.

TuneIn favourites using `composer_fallback` still require the Favourite Requested event programmed in Composer for the requested room and station. A dispatch acknowledgement does not prove playback; verify room feedback. Keep the same driver instance during updates to retain programming.

For manual installation, extract `dist/dps_control4.zip` into `/config/custom_components/` and restart HA. The archive contains the `dps_control4` directory. The card is bundled and also supplied separately in `dist`.

For a Sonos Port or another shared line-level source, driver 0.12.0 adds **Shared Audio Source IDs**. Enter the verified source proxy ID only after checking its physical amplifier connections. Disable source-driver auto-play-on-selection and pause-when-unused. HA/Music Assistant selects music on the source; Control4 selects amplifier routes and controls each zone. Unwired rooms cannot join this source. See [multiroom actions](MULTIROOM.md).
