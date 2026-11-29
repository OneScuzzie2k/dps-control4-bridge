# Multiroom audio and wall-panel actions

Use the Sonos or Music Assistant entity for music selection. Use the Control4 room entities for routing, volume, mute and room power. A shared Sonos Port supplies one stream: every routed room hears that same stream. It cannot play different tracks in different amplifier zones.

Verify the Port output, amplifier input and room endpoints in Composer before configuring **Shared Audio Source IDs** (protected driver 0.12.0). Only rooms whose Listen inventory contains that source can receive it. Driver 0.12.1 also accepts `sourceID|roomID,roomID` records (semicolon-separated), restricting a physical source to the verified rooms when network service proxies advertise additional logical paths. Disable auto-play-on-selection and pause-when-unused in the source driver. Joining selects the source in the destination room without sending play, pause or queue commands to Sonos.

## Actions

Replace the example entity IDs and source label with the installation's actual values.

```yaml
# Route the existing Port stream into the first room.
action: media_player.select_source
target:
  entity_id: media_player.first_room
data:
  source: "Sonos Port"
```

Use the exact label in the room's `source_list`; installations may use another name.

```yaml
# Keep first_room playing and add second_room.
action: media_player.join
target:
  entity_id: media_player.first_room
data:
  group_members:
    - media_player.second_room
```

```yaml
# Remove only first_room, leaving second_room routed.
action: media_player.unjoin
target:
  entity_id: media_player.first_room
```

`media_player.turn_off` also turns off only its target Control4 room. `media_player.volume_set` takes `volume_level` from 0 to 1; `media_player.volume_mute` takes `is_volume_muted`. Send both to a room entity, never to the shared Port when changing one zone.

## Feedback

Each room entity exposes `source`, `source_list`, `group_members`, `volume_level`, `is_volume_muted`, and on/off state. `group_members` contains HA room entity IDs, not Sonos speaker groups. The room's `audio_session` attribute includes `kind` (`shared_source` or `digital_audio`), `session_id`, `source_device_id`, `source_name`, `member_room_ids`, and `can_receive_source_ids`. Use source compatibility to filter destinations; a room supporting Digital Audio does not necessarily have a physical route from the Port.

Membership follows Control4 routing and power feedback. `ROUTED` means a signal path is selected; it does not assert Sonos is playing. Read the Sonos/MA entity for track and transport state. Native Digital Audio membership follows Control4's room map. Command acceptance alone does not prove audible playback.

The bundled room card shows membership, join and remove controls under Listen. Existing Watch controls and audio favourites retain their existing behavior.
