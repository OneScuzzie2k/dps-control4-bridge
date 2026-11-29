# Setup — Control4 v0.8.31 / HA v0.9.6 / card v0.9.8

## Control4

1. In Composer Pro, update the existing driver instance using `control4/dps_control4_bridge.c4z`. Do not rename the archive.
2. Verify **Driver Version = 0.8.31**, **Bridge Enabled = On**, the automatically generated API token/CIDR, and port `8240`.
3. Use **Expose All Rooms** to publish every legitimate discovered Control4 room, or **Expose Rooms With Media** to add only rooms with at least one resolved Watch/Listen source. You can still select **Exposure Room** and use Add/Remove Exposed Room individually. To clear the set, arm **Room Exposure Removal Armed** and run **Remove All Exposed Rooms**. **Bridged Room** is deprecated.
4. To add an existing physical source to another room, select **Assignment Room**, **Assignment Source**, and **Assignment Kind**, then run **Add Source Assignment**. This adds availability and never moves another assignment or selects the source.
5. TuneIn My Favorites are read automatically from the routed TuneIn media-database context. Configure only manual additions or display-name/subtitle overrides using **Favourite Name**, **Favourite Provider**, **Favourite Provider ID**, optional **Favourite Subtitle**, and the Add/Update/Remove Favourite Actions. Existing `Name|Provider|ID` rows remain supported and override a discovered record with the same Provider/ID, for example:

   ```text
   BBC Radio 1Xtra|TuneIn|s20277
   ```

6. Automatically discovered TuneIn favourites require the same Composer programming as manual records. Media IDs remain inventory metadata; the bridge does not issue MSP `SELECT_SOURCE`. Selecting Digital Media proxy `100002` by itself remains intentionally rejected.

## Composer playback for TuneIn records

Every TuneIn favourite reports `control_method=composer_fallback` and needs programming. The bridge raises its event after populating variables, but DriverWorks cannot inspect whether Composer programming is attached. Updating a driver normally retains programming; removing and re-adding its instance does not. In Composer Pro's **Programming** view:

1. Select **DP-Solutions Control4 HA Bridge** in the Events pane and choose **Favourite Requested**.
2. Add conditions against **Provider**, **Favourite ID**, and **Target Room ID/Name**. The current and legacy Favourite variables are all populated before the event fires.
3. In the right-hand Device Actions pane, select **Garage**, choose **Commands > Select Media**, open the media picker, choose **Broadcast Audio > BBC Radio 1Xtra** (`s20277`), click OK, and drag the resulting fixed action into the script. Do not substitute `SELECT_AUDIO_DEVICE`, Digital Media `100002`, or a guessed proxy command.
4. Refresh Navigators, press the manual HA favourite, and confirm subsequent room feedback identifies Digital Media/TuneIn and the requested station. HTTP 202 proves only dispatch. Confirmation requires changed station/media identity within ten seconds; Digital Media routing alone is never sufficient.

Composer conditions can read the driver's variables, but the native Select Media action stores its Broadcast Audio item and destination room as design-time action parameters. Create one conditional branch/action for each favourite-and-room combination.

If the driver was removed and re-added, recreate this programming. The Composer mapping is reported as **SDK cannot determine** because DriverWorks provides no supported introspection API for attached programming.

Use **Refresh Source Topology** after routing changes. With **Diagnostic Level = Normal**, it reports concise graph/source/assignment/infrastructure counts. Set it temporarily to **Verbose** before refresh or Dump Diagnostics only when per-binding and per-edge traces are required.

The normal Composer Properties page shows the operational bridge, room exposure, high-level discovery/source status and favourite status. Set **Diagnostic Level = Verbose** to reveal Diagnostic Source, Discovery Reset Armed, and the manual source-assignment/override selectors. Detailed counters remain available through **Dump Diagnostics**.

**Source Classification Overrides** is an advanced fallback using `proxy ID|classification|watch/listen/both/none|visible/hidden|optional display name`. It is preserved across refresh. Normal HA configuration continues to use readable names; proxy IDs remain an advanced Composer/diagnostic concern.

## Home Assistant

For GitHub updates, add `https://github.com/OneScuzzie2k/dps-control4-bridge` to HACS Custom repositories with type **Integration**, download DP-Solutions Control4, and restart Home Assistant. Keep the existing integration entry to preserve entities and options. The room card is installed separately using the file below.

### Manual installation

Extract `dist/dps_control4.zip` into `/config/custom_components/`, replacing the existing `dps_control4` directory, and restart Home Assistant. Open the existing entry at **Settings → Devices & services → DP-Solutions Control4 → Configure**; do not add a second bridge.

The Configure menu provides:

- **Rooms** — enable/disable discovered rooms by name; disabled-room mappings are retained.
- **Sources & Devices** — choose room → Watch/Listen → source, then set display name, optional HA media player, and visibility.
- **Home Assistant Media Players** — update only the per-room/source companion mapping using HA’s searchable media-player selector.
- **TuneIn Favourites** — inspect the Composer-configured TuneIn My Favourites for a room.
- **Refresh Control4** — rebuild driver topology and snapshots without replacing HA options.
- **Diagnostics** — compare unique physical-source and room-assignment counts.

Control4 remains authoritative for power, selected source, Watch/Listen state, volume, mute, and Room Off. The active companion supplies clean artwork/playback metadata where configured. One action uses exactly one route: supported transport can use the companion; otherwise it uses the Control4 source proxy.

## Room card

The HA integration is v0.9.6 and the room card is v0.9.8. Control4 is v0.8.31 / XML build 43. When bridge exposure changes, HA automatically reloads this config entry and creates the newly exposed room entities without removing/re-adding the integration.

Add **DP-Solutions Control4 Room** through the dashboard card picker and choose a room in its visual editor. YAML remains available:

```yaml
type: custom:dps-control4-room-card
entity: media_player.control4_garage
```

The configured entity is the initial/default room. By default the card discovers the other DP-Solutions Control4 room media players attached to the same Home Assistant config entry and provides a touch-friendly room selector. The last selection is stored locally in that browser. To keep a card permanently fixed to its configured entity, turn off **Room selector** in the visual editor or use:

```yaml
type: custom:dps-control4-room-card
entity: media_player.control4_garage
show_room_selector: false
```

Card v0.9.8 also provides **Rooms shown** checkboxes plus Show All, Hide All and Reset controls in the visual editor. These choices are stored only in the card configuration. The equivalent YAML uses entity IDs:

```yaml
type: custom:dps-control4-room-card
entity: media_player.control4_garage
hidden_rooms:
  - media_player.control4_equipment_room
```

If every room is hidden, the selector is disabled and the card safely continues to control its configured default entity.

The responsive card has one Watch/Listen selector. Listen provider groups open their configured My Favourites; the card does not pretend Digital Media alone starts TuneIn. Directional/channel buttons target the active physical Control4 proxy. Supported transport uses the single companion-or-Control4 routing decision in the media-player entity.

## Live TuneIn verification

After installation, test BBC Radio 1Xtra from Room Off, Sky Q, Sky Q 4K Main, Apple TV, PS5, and another Listen source. A `202` means the project-controlled Composer event was dispatched and confirmation is pending—not that station playback is already proven. Confirm the room changes to Digital Media/TuneIn, media identifies 1Xtra, and SSE updates HA. Until performed on the controller, these cases remain **LIVE TEST PENDING**.
