# Control4 DriverWorks findings

Research was limited to published Snap One/Control4 DriverWorks documentation and official SDK samples. No private Director REST API or guessed TuneIn command is used.

| Requirement | Supported mechanism | Result |
|---|---|---|
| Local listener | `C4:CreateServer`, `OnServerDataIn`, `C4:ServerSend` | Generic HTTP + SSE is practical |
| Source/client address | `OnServerDataIn(..., strClientAddress, ...)` | Exact IPv4/CIDR restriction is practical |
| Live room feedback | `C4:RegisterVariableListener` + `OnWatchedVariableChanged` | Push is supported |
| Room state | documented room variables beginning at 1000 plus `C4:GetDeviceVariables` | Power, selected devices, media, volume and mute are available |
| Watch source | `SELECT_VIDEO_DEVICE` sent to room with `deviceid` | Supported; official universal-minidriver sample uses it |
| Listen source | `SELECT_AUDIO_DEVICE` sent to room with `deviceid` | Supported; official Media Service Proxy samples use it |
| Volume/mute/off | room commands `SET_VOLUME_LEVEL`, `MUTE_ON`, `MUTE_OFF`, `ROOM_OFF` | Supported room command surface; requires controller validation for project routing |
| Discover project devices | `C4:GetDevices` / `C4:GetDevicesByName` | Project devices can be enumerated |
| Enumerate Control4 rooms | `C4:GetDevicesByC4iName("roomdevice.c4i")` | Supported and used by official Media Service Proxy samples |
| Populate Composer room selector | DYNAMIC_LIST property + `C4:UpdatePropertyList` | Supported; selected room ID/name are persisted with `PersistSetValue` |
| Derive room source topology | `C4:GetDevices`, `C4:GetBindingsByDevice`, `C4:GetBoundConsumerDevices`, `C4:GetBoundProviderDevice` | Traverse documented AV provider/consumer paths in both discoverable directions and retain only sources reaching a device assigned to the room |
| Read exact Navigator Watch/Listen menu | no public, provider-independent API found | Label topology output as derived; retain configured and learned fallbacks |
| Media database | `MediaGetAllBroadcastAudio`, `MediaGetBroadcastAudioInfo` after setting device context | Database entries can be read for a cooperating media proxy |
| Play a routed TuneIn database favourite | Composer room `Select Media` with a synchronized Broadcast Audio item | Bridge fires `Favourite Requested`; Composer owns the fixed room/media action |

## v0.8.20 remote-command safety boundary

The published Generic Media Player proxy protocol documents transport/media commands such as Play, Pause, Stop and Skip, but it does not define directional, Select, Menu or Back navigation. The Satellite proxy protocol does define the TV-style navigation command surface. V0.8.20 therefore chooses an adapter from the active source's driver/proxy capability: satellite/cable navigation remains direct, Generic Media Player is transport-only, and unknown or unsupported combinations return HTTP 409 before `C4:SendToDevice` is called.

`C4:SendToProxy` is not a generic replacement for a device ID: its documented target is a binding ID owned and bound by the calling driver. No documented asynchronous arbitrary-device dispatch or completion receipt was found. The bridge records elapsed call time and `call_returned`, but that result means only that the DriverWorks call returned without a Lua exception; it does not claim the device acted on the command. Apple TV navigation remains disabled until a documented and controller-proven adapter is available.

## v0.8.21 TuneIn favourite dispatch and confirmation

The static XML event is ID `1`, **Favourite Requested**. DriverWorks documents `C4:FireEvent(strEvent)` for an event name and `C4:FireEventByID(num)` for an event ID. The former `C4:FireEvent(1)` mixed those contracts and a protected Lua call returning did not prove Composer received the event. V0.8.21 sets all read-only STRING programming variables first and then calls `C4:FireEventByID(1)`. DriverWorks exposes no API for inspecting whether Composer programming is attached, so the driver reports that mapping as unobservable and event dispatch as pending rather than playback success.

The documented room-variable sequence identifies 1000 as Current Selected Device, 1001 as Current Audio Device and 1031 as Media Info. Variable 1056 is observed in the live project but is not assigned a meaning in the published room-variable list, so diagnostics label it undocumented. Digital Media 100002 remains shared routing infrastructure. Confirmation now expires after ten seconds and requires changed media feedback containing the requested provider favourite ID or name; a route change alone cannot confirm playback.

Media Service Proxy favoriting is a capability implemented by the provider driver for its Navigator experience. Media device context and broadcast-audio APIs can query media records associated with a device, but the public contract does not expose an unrelated driver's private My Favorites collection or a provider-independent command to recall one into an arbitrary room. Consequently automatic TuneIn favourite enumeration, provider-private IDs, subtitles, availability and artwork are not claimed. V0.8.21 retains Composer fallback and adds a global manual multi-favourite editor; room availability remains derived separately from routed TuneIn service topology.

## v0.8.22 Favourite Selection lifecycle

The v0.8.21 list contents were rebuilt, but `UpdatePropertyList` was called without its optional/recommended `strValueDefault`. With an existing global favourite and no previously selected dynamic value, Composer therefore displayed a blank selection and the editor had no stable key. V0.8.22 passes a default that is guaranteed to be present in the comma-delimited list. It retains a valid provider/ID key, otherwise selects the first stored favourite during initialization. CRUD operations pass their affected stable key explicitly; removal selects the real `None` list item and clears the fields. This follows the documented OS 3 `C4:UpdatePropertyList(name, list, default)` contract and does not alter playback dispatch or confirmation.

## v0.8.23 TuneIn database inventory boundary

Live TuneIn context enumeration returned four broadcast-audio records whose `location` values exactly match TuneIn station IDs and whose record names match the four native My Favorites entries. V0.8.23 therefore treats the tuple `TuneIn|location` as stable provider identity while retaining `media_id` separately as the Control4 database-record ID. The read is guarded, scoped to routed TuneIn contexts, rebuilt on configuration refresh, and never persists discovered rows. Manual rows override matching discovered names/subtitles or add independent favourites.

The public media-database API provides retrieval, not a documented provider-independent operation for recalling a record into an arbitrary room. The driver consequently keeps `composer_fallback`, commits all Target Room/Provider/Favourite variables before `FireEventByID(1)`, and retains the bounded feedback transaction. Composer can compare those variables, but the native TuneIn action's station and room are static programming parameters; absent a documented variable-substitution action, one branch/action is required per supported station-and-room combination.

## Runtime correction in v0.2.0

The original archive was called `DP-Solutions_Control4_HA_Bridge.c4z` while its custom proxy identifier was `dps_control4_bridge`. DriverWorks Fundamentals requires a custom proxy name to match the `.c4z` filename. The corrected artifact is therefore `dps_control4_bridge.c4z`; the friendly Composer name remains **DP-Solutions Control4 HA Bridge**.

The public Server Socket Interface explicitly documents that `C4:CreateServer` creates a TCP listener, multiple connections may remain active simultaneously, `OnServerConnectionStatusChanged` reports inbound clients, `OnServerDataIn` receives client data/address, and `C4:ServerSend` writes to that same connection. The official DLNA sample uses these calls to receive and answer inbound HTTP-style traffic. SSE is implemented as a standards-based long-lived HTTP response over the same supported connection; the driver sends 25-second comment heartbeats.

## Runtime correction in v0.3.0

Control4 documents that Composer's Lua command/output panes are locked by default until `C4:AllowExecute(true)` is invoked during early/init. V0.3.0 enables this as the first `OnDriverInit` operation. Every timestamped `[DPS-C4]` line is sent both to `print()` for Composer and `C4:DebugLog()` for `director.log`/`driver.log`; exceptions additionally use `C4:ErrorLog()`.

The earlier `<type>ROOM</type>` was not a supported normal property selector. V0.3.0 exposes a standard DYNAMIC_LIST property called **Bridged Room**, enumerates `roomdevice.c4i` instances, populates the list through `C4:UpdatePropertyList`, and persists the selected room's stable ID and readable name. Dynamic-list items themselves are rebuilt at initialization, as required by DriverWorks.

## Runtime correction in v0.4.0

The room property now follows the documented no-default `DYNAMIC_LIST` XML pattern exactly. Enumeration runs during `OnDriverLateInit`, supports both ID-keyed and array-style tables, logs raw entries safely, sanitizes commas and line breaks, and calls `C4:UpdatePropertyList` only with a non-empty comma-delimited string. The optional default is supplied only when it identifies an item in that exact list. Zero rooms and SDK/property exceptions update visible diagnostic properties and Bridge Status without making an invalid list call.

All five installer Actions are direct children of `<config><actions>`, have unique command values and complete zero-based `sort_order` values, and route through the documented `ExecuteCommand("LUA_ACTION", { ACTION = ... })` workflow. The empty `<commands>` block was removed.

The XML driver version is incremented to 4 and the modification timestamp is updated. DriverWorks documents property additions/removals as generally update-safe but explicitly cautions against retyping properties. Because early development versions changed `Room` into `Bridged Room` and a live v0.3.0 test still reported the retired `Room` name, first attempt Composer's **Update Driver** operation; if stale schema remains, preserve settings and remove/re-add the project instance once.

## Why source lists are configured

`C4:GetDevices` can list devices and filter by project location, but it does not state which proxies Composer has made available under a particular room's Watch or Listen Navigator menus. Treating every device in a room as a source would be inaccurate, and sources can be physically located elsewhere. V1 therefore uses explicit names and proxy IDs.

## Why the favourite event is intentional

The official Media Service Proxy sample demonstrates reading broadcast-audio records and receiving `SELECT_SOURCE` inside the provider's own proxy. It does not document a generic command that a separate bridge can send to TuneIn to start a provider-private station ID. Issuing an invented `SELECT_CHANNEL` payload would violate the requirement to avoid undocumented APIs. The bridge instead fires its own static DriverWorks event, with read-only Last Favourite fields, allowing Composer to invoke the already available native TuneIn action.

## v0.5.0 multi-room and control boundary

`C4:GetDevicesByC4iName("roomdevice.c4i")` supplies room IDs, while documented room variables 1000, 1001 and 1002 provide the selected, audio and video devices. V0.5 subscribes independently to exposed room variables and sends room-tagged SSE. Configured source IDs are accepted only when positive and resolvable through `C4:GetDeviceDisplayName`; current nonzero audio/video IDs are added automatically.

The public `C4:GetDevices` location filter describes physical assignment, not Navigator Watch/Listen membership. Complete automatic menu enumeration therefore remains impossible through the documented SDK; configured real IDs plus active-source learning are the supported design.

Media Player proxy commands support play, pause, stop and skip. TV-style proxies document Back, Menu, directional/Enter and channel pulses. V0.5 sends these to room variable 1000's current selected proxy, so runtime acceptance depends on that proxy. No generic Home command is documented across those proxy types and none is exposed.

The card is a manual local Lovelace resource. Home Assistant supports custom JavaScript resources, but automatic registration is avoided because resource mutation/lazy-load ordering can affect stored-mode resources on current releases.

## v0.5.1 learned labels versus proxy identity

Live testing confirms that a user-visible Listen service such as TuneIn may route through a selected device named Digital Media. The documented room variables identify the control proxy, not a guaranteed Navigator-facing service label. The driver therefore persists `{room, kind, proxy ID, friendly label}` separately. A matching or sole zero-ID legacy placeholder supplies the friendly label; otherwise the actual proxy display name is used. Positive manually configured mappings are never replaced with zero values.

## v0.6.0 TuneIn launch semantics

Live clarification established that TuneIn is a Control4 home-screen favourite/navigation entry. The public SDK documents provider-owned online media selection and custom-select behavior, but not a generic third-party call that makes selecting the shared Digital Media proxy launch TuneIn. V0.6 marks this alias as `favourite_group`, refuses a misleading direct `/listen` success, and invokes the existing room/provider/ID `Favourite Requested` path for station tiles. This event path has no dependency on the previously selected room source.

## v0.6.1 Home Assistant presentation

Source aliases and companion entities are HA presentation options keyed by room ID, Watch/Listen kind and real Control4 proxy ID. They never replace the proxy ID sent to Control4. Control4 `CURRENT_MEDIA_INFO` XML is parsed defensively in HA; markup is never used as a title, artist or album, and a missing clean title falls back to the room-specific source alias.

## v0.7.0 topology and remote routing

The public API defines video input/output bindings as 1000–1099/2000–2999 and audio input/output bindings as 3000–3099/4000–4999. V0.7 enumerates project devices and proxies, reads their binding descriptors, and follows provider outputs through `C4:GetBoundConsumerDevices`. A source is published for a room only when that documented path reaches a device assigned to the room. This is a best topology-derived inventory: the SDK still does not expose the dealer-customized Navigator menu, and `OnBindingChanged` does not notify protocol drivers about AV/Room binding changes. Refresh therefore runs at initialization, relevant reconfiguration, the Composer action, and the HA Refresh Sources command.

Remote routing no longer assumes room variable 1000 is always the command target. The last confirmed active source kind and ID are combined with the selected video/audio variables: Watch navigation goes to the selected Watch proxy; Listen transport goes to the selected audio/media proxy. Directional, Menu, Back and channel commands are rejected while a Listen source is active. Every dispatch logs room, friendly source, source kind, real target proxy and command.

## v0.7.1 live topology correction

Live v0.7.0 diagnostics proved that walking only provider outputs forward was incomplete: Garage resolved Network File Storage but none of its known Watch proxies. V0.7.1 also queries every AV input with the documented `C4:GetBoundProviderDevice`, building the same directed producer-to-consumer graph from both directions. Root providers are tested against room-assigned endpoints, and every effective fallback is traced separately with binding, producer, consumer, next-hop and endpoint logs. Existence in the project is never sufficient for `routable=true`.

The public SDK still does not promise that this graph is identical to the dealer-defined Navigator menu. Topology is therefore an evidence-producing enhancement. `live_learned` sources remain routable based on observed room feedback; `manual` and `legacy` sources remain commandable but explicitly topology-unverified. Versioned learned-source decoding accepts the old list/envelope/delimited shapes and backs up malformed persisted data before a one-time rewrite.

## v0.8.0 whole-home model and TuneIn boundary

The topology graph represents routes, not a count of distinct source appliances. V0.8 keeps the original producer proxy as physical identity and groups assignments by Watch/Listen kind plus proxy ID. Intermediate matrix, receiver and endpoint hops remain route evidence rather than automatically becoming user-facing sources. Each physical record carries a reverse list of rooms reached; each room assignment retains `room_id|kind|proxy_id`, provenance and route evidence. This model is statically verified, while the exact shared-cabinet Apple TV paths and unique live counts remain controller-runtime tests.

DriverWorks publishes generic media database access such as `MediaSetDeviceContext` and `MediaGetAllBroadcastAudio`. These calls can inspect records exposed by a cooperating media proxy, so v0.8 performs a guarded diagnostic probe for configured online-media contexts. The documentation does not establish that returned media IDs are TuneIn provider-private My Favorites identifiers, nor does it document a provider-independent command that starts such an ID from this bridge. Probe entries are therefore logged as non-actionable. The existing Composer `Favourite Requested` mapping remains the only project-supported station-start path; HTTP 202 now means event dispatch succeeded and room-feedback confirmation is pending.

Home Assistant custom cards are registered with `window.customCards` for the card picker and may implement `getConfigElement` for a visual editor. Official frontend guidance still requires the JavaScript to be served as a Lovelace resource (for example `/local/...`). No documented custom-integration API safely auto-registers a bundled card resource, so v0.8 retains the explicit one-file local resource installation instead of mutating Lovelace storage.

## v0.8.1 source eligibility correction

Live v0.8.0 output demonstrated that a valid producer-to-room AV path is routing evidence, not proof of membership in the room's dealer-defined Navigator Watch/Listen menu. V0.8.1 therefore retains the complete documented binding graph and routes while applying a separate classifier before topology candidates enter the effective inventory. The classifier combines proxy/device metadata, driver/model text, binding names/classes, graph role, known proxy behavior, live selection, explicit mappings, and overrides. Matrix/switching, receivers, room/display endpoints, controllers, storage, and Digital Media are ineligible by default even when routable. Unknown topology roots remain diagnostic candidates instead of being guessed into the menu.

The public SDK still provides no authoritative API for reading the customized Navigator menu. Live room audio/video selection variables are consequently treated as strong selectable-source evidence, while manual and legacy mappings remain supported fallbacks. Neither route discovery nor automatic refresh removes those records.

Digital Media proxy `100002` is modeled as Control4 routing infrastructure. A TuneIn-specific proxy detected from device, driver, or binding context is a separate `media_service`. For a room with configured TuneIn favourites, its visible TuneIn entry becomes a `favourite_group` linked to that room's routed service proxy when available; selected Digital Media feedback can resolve back to the group without rebranding `100002` as TuneIn. The actual start operation remains the documented project event boundary: variables are prepared, `Favourite Requested` is dispatched, route change is observed separately, and playback is confirmed only from later media feedback.

## v0.8.2 whole-home and stability boundary

The project device/binding catalogue is now constructed once per guarded refresh. Each root source is walked once per Watch/Listen signal kind and the resulting room endpoints are assigned across all discovered rooms. Driver exposure is not used as a topology filter. `/api/rooms` remains the backward-compatible HA exposure list, while `/api/system/rooms` publishes the complete lightweight relationship inventory. HA creates entities only for explicitly enabled rooms.

The public DriverWorks surface does not expose Composer programming attached to a driver instance and does not identify a provider-private TuneIn proxy or command in this project. Therefore `Favourite Requested` variables are set before `C4:FireEvent`, event dispatch is observable, later room/media feedback is the only playback confirmation, and mapping presence is reported as `SDK cannot determine`. Normal diagnostics skip the generic media database probe; verbose diagnostics may inspect it but never use its IDs as commands.

## v0.8.3 reconciliation and hydration correction

Whole-home topology remains one cached graph. Effective room inventories are a union keyed by room, signal kind and proxy ID: topology evidence strengthens an assignment but never moves that physical source away from other persisted, learned, manual or legacy rooms. Verbose `SOURCE RECONCILE` records show topology, current-session learned, persisted, manual/legacy and final room sets for each effective proxy.

Variable-listener registration runs with runtime storm accounting paused; a one-shot timer enables monitoring after initial hydration.

## v0.8.4 deterministic primary-room migration

The migration snapshot is taken in `OnDriverInit`, before `UpdatePropertyList` can rebuild or default the dynamic room list. On the first v0.8.4 run, the legacy persisted `BridgedRoomID` is authoritative, followed by the captured selected-room ID, persisted room name and captured Bridged Room name. This prevents a generated first-list display value from winning. No learned assignment, topology result, current media value, favourite, room ordering or named-room heuristic participates. The resolved stable ID is persisted with a v0.8.4 completion marker for subsequent reloads.

## v0.8.6 explicit exposure and ownership boundary

Live upgrades proved that legacy primary-room state could already be contaminated before a new package loaded. V0.8.6 therefore stops using any default/primary room for exposure, source ownership, favourites, or TuneIn. A separate persisted exposed-room set is changed only through explicit Composer Actions. Per-room manual source assignments select only project devices classified as actual sources and are additive to topology and learned evidence. Favourites are global definitions; the room-specific API request supplies Target Room ID/Name before the documented Composer event fires.

## v0.8.7 non-root sources and online media services

The v0.8.6 root-only candidate rule was invalid. Live bindings proved that legitimate selectable proxies can have both an incoming AV binding and a downstream route to the same endpoint used by accepted sources. Discovery now traverses every AV provider for each signal kind and computes all reachable room endpoints. Source classification is applied independently after reachability, so intermediate receivers, matrices, endpoints and transport proxies remain route hops rather than source buttons.

Digital Media `100002` remains shared routing infrastructure. TuneIn and other installed online services are identified from their own media-service device/proxy and binding context; a service is associated with a room only when that real proxy has a routed Listen path. A project-level MediaService device such as Amazon Music is still reported as installed even when no safe room route is proven. The public SDK exposes media database context and Media Service Proxy interfaces, but it does not establish one provider-independent method for invoking arbitrary provider content. The Composer `Favourite Requested` adapter therefore remains the safe fallback for configured TuneIn favourites.

## v0.8.8 fresh-instance lifecycle

V0.8.7 crossed the Lua runtime's 200-local chunk limit, so the script could fail compilation before either lifecycle callback existed. The driver now places lifecycle/action helpers in one runtime namespace, leaving headroom below that limit. A second defect was that visible properties were updated during `OnDriverInit`, despite the public DriverWorks API explicitly prohibiting `C4:UpdateProperty` at that stage. `OnDriverInit` is now limited to logging and variable registration; token and property initialization happen first in `OnDriverLateInit`.

Token generation uses two documented random UUID4 values, whose generator is backed by operating-system entropy. The resulting 64-character token is kept in memory for immediate authentication, stored using encrypted `PersistSetValue`, and reflected to the API Token property. Startup prefers an existing valid property token, then an encrypted persisted token, and generates only when neither exists. No token value is logged.

## v0.8.9 source identity at helper handoffs

The v0.8.8 classifier used one combined text context and tested familiar source-family labels before explicit media-service role. A MediaService/channel-list helper could therefore inherit a source-like driver description and become a Watch source, while the downstream selectable proxy could be rejected as an intermediate graph node. V0.8.9 gives explicit proxy role precedence: media-service, channel-list and content-provider proxies remain traversable but are non-selectable for Watch. A downstream AV provider fed by such a helper is treated as the selectable source boundary and retains its own proxy ID. Infrastructure/endpoint filtering still runs before this boundary rule, and no project IDs or device names are encoded.

## v0.8.10 two-pass provider boundaries

V0.8.9 still derived helper relationships from `topology_devices` only and required the downstream record's locally counted `av_outputs` to be positive. Providers discovered from the consumer-binding direction may be present only in the complete provider set, and their valid outgoing graph edge may exist even when that local counter is zero. In that case the helper flag/output test failed and a node with incoming plus outgoing edges fell through to the intermediate-infrastructure rejection.

V0.8.10 first classifies every provider after the complete graph has been built. The second pass resolves upstream helpers from both the project catalogue and binding-discovered providers, uses per-kind graph edges as output evidence, then classifies the downstream boundary before room assignments are emitted. This retains the downstream proxy's identity while suppressing the helper and later routing nodes.

## Primary references

## v0.8.24 documented TuneIn MSP playback boundary

Live comparison showed that native selection of TuneIn record `12926302` for room `1063` routes Digital Media while Media Info identifies provider proxy `849` and provider location `s20277`. Snap One's official Media Service Proxy favourite sample documents the corresponding provider boundary as `SELECT_SOURCE` with `MEDIA_ID` and `ROOM_ID`, and the DriverWorks API documents `C4:SendToDevice(deviceId, command, params)` for sending that command message.

V0.8.24 therefore sends `SELECT_SOURCE` only to a routed TuneIn media-service proxy and only with the existing numeric Control4 media-database record ID and target room ID. It does not call provider-private functions, convert `sNNNN` into a media ID, or command Digital Media `100002`. Manual favourites without a provider proxy or Control4 media ID retain the Composer event fallback. A synchronous direct dispatch error is returned without firing the fallback, so the two paths cannot duplicate playback.

Live validation subsequently proved that this generic command reaches neither the provider's MSP callback nor its private favourite-selection path: Garage remained on Sky Q with no queue or station feedback. V0.8.25 removes the experiment. The supported project mechanism is Composer Programming: select the target room in Device Actions, choose **Select Media**, and bind a synchronized **Broadcast Audio** item. The bridge supplies Target Room, Provider and Favourite variables before firing **Favourite Requested** exactly once; the Composer action itself remains fixed per room and media item.

- [Snap One DriverWorks SDK repository](https://github.com/snap-one/docs-driverworks)
- [DriverWorks API reference](https://snap-one.github.io/docs-driverworks-api/)
- [DriverWorks fundamentals](https://snap-one.github.io/docs-driverworks-fundamentals/)
- [DriverWorks XML reference](https://snap-one.github.io/docs-driverworks-xml/)
- Official repository samples: `sample_drivers/dlna_example`, `media_service_proxy/MSP driver suite`, `universal_minidrivers/um_driver2.lua`, and `media_service_proxy/sample favorite save-recall.lua`
