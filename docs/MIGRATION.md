# Migration to v0.8.25

## Control4 — update in place

1. Record the token, CIDR, port, manual source rows, favourite rows, and Composer event programming.
2. Use Composer Pro **Update Driver** on the existing instance and select `dps_control4_bridge.c4z`.
3. Confirm **Driver Version = 0.8.25** and XML build `37`.
4. Select **Exposure Room** and run **Add Exposed Room** for each room that Home Assistant should expose. V0.8.10 intentionally does not infer this set from the deprecated **Bridged Room** property.
5. Use **Assignment Room**, **Assignment Source**, **Assignment Kind**, and **Add Source Assignment** for topology omissions. Assignments are additive, use real known proxy IDs, persist in **Room Source IDs**, and do not select a source.
6. Run **List Exposed Rooms**, **List Source Assignments**, **Refresh Source Topology**, and **Dump Diagnostics**.

The explicit exposed-room set is stored separately from source ownership. Topology, persisted learned assignments, current live learning, and manual per-room assignments form a union; one physical source may remain assigned to several rooms.

Favourites are global definitions (`Name|Provider|ID`). A legacy four-field row is accepted, but its room prefix is ignored. `/api/rooms/{room}/favourite` supplies the runtime destination. Every validated TuneIn request populates **Target Room ID/Name**, Provider and Favourite variables before firing **Favourite Requested** exactly once. Digital Media `100002` is never commanded as TuneIn.

Composer normally updates additions in place. If Composer caches the previous schema, record settings and programming, remove the old instance, install the v0.8.25 C4Z, re-add it, restore settings, and explicitly choose exposed rooms again. A fresh instance generates and encrypted-persists its API token automatically during late initialization.

V0.8.18 keeps deprecated and low-level properties declared for upgrade compatibility, but hides them from the normal Composer view using `C4:SetPropertyAttribs`. Their values remain readable by migration, source-assignment and diagnostic code. Set **Diagnostic Level = Verbose** to reveal Diagnostic Source, reset arming, and manual source-override controls.

V0.8.19 stores explicit room exposure as a native persisted table under `ExplicitExposedRoomsV1`. Existing JSON-string payloads remain accepted. Add/Remove actions project the authoritative in-memory set immediately and never re-read persistence until driver initialization/reload.

V0.8.20 rejects remote commands before dispatch unless the selected source exposes a documented adapter. Satellite/cable navigation remains enabled. Generic Media Player proxies support playback only; directional, Select, Menu and Back requests return HTTP 409 until a documented device-specific command contract is available.

V0.8.21 changes the static Favourite Requested event call from the mismatched `FireEvent(1)` form to documented `FireEventByID(1)`. Existing global `Name|Provider|ID` rows migrate without loss. The Favourite editor stores multiple global definitions in the Composer property, so they survive Director restarts and in-place driver updates. Confirmation expires after ten seconds and requires changed media/station identity; routing to Digital Media alone remains unconfirmed.

V0.8.23 retains the v0.8.22 Favourite Selection lifecycle and adds read-only TuneIn database inventory. Existing `BBC Radio 1Xtra|TuneIn|s20277` rows require no re-entry: the manual row overrides the matching discovered `TuneIn|s20277` record without creating a duplicate. The `Favourites` property persists only manual additions and overrides; records discovered from TuneIn My Favorites are rebuilt from the Control4 media database after initialization and topology refresh.

V0.8.24 directly selects routed TuneIn database records through the documented Media Service Proxy `SELECT_SOURCE` command. Existing Composer `Favourite Requested` programming is no longer required for records reporting `control_method=direct_msp`; it may be retained for manual records without a Control4 media ID, and the driver never fires both paths.

V0.8.25 removes that live-proven non-functional cross-driver dispatch. Automatic database inventory remains unchanged, but every TuneIn favourite reports `control_method=composer_fallback` and uses the single Composer event path. Existing Favourite Requested programming should be retained.

## Home Assistant and card

The Home Assistant integration remains v0.8.2 and the card remains v0.8.0. No replacement is required for this Control4-only build. The existing Configure flow reads all rooms from `/api/system/rooms`; only explicitly enabled/exposed rooms should be selected.

Live controller validation remains required after installation. Static package tests cannot prove routing, favourite playback, or SSE behavior on the controller.
