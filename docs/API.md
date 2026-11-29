# Local API v1 — Control4 driver v0.8.25

Base: `http://CONTROL4_IP:8240/api`. Every route, including SSE, requires `Authorization: Bearer TOKEN`. Use only on a trusted LAN/VLAN; the optional IPv4/CIDR allow-list remains supported.

| Method | Path | Result |
|---|---|---|
| GET | `/rooms` | Every driver-exposed room and current state |
| GET | `/system/rooms` | Every discovered Control4 room with source/favourite assignments and `ha_exposed`; no live-state polling |
| GET | `/rooms/{id-or-slug}` | One room state |
| GET | `/rooms/{id-or-slug}/sources` | That room’s Watch/Listen assignments |
| GET | `/rooms/{id-or-slug}/favourites` | Composer-configured favourites |
| GET | `/favourites` | Global favourite definitions; target room is supplied only by a room-specific POST |
| GET | `/sources` | Effective unique sources plus all routing candidates, reverse assignments, routes, and graph/classification counts |
| GET | `/online-media-services` | Installed media services, real provider proxies, routed room availability, favourites, and control capability boundary |
| GET | `/events` | Authenticated SSE initial snapshot and room updates |
| POST | `/topology/refresh` | Re-enumerate rooms/bindings, rebuild classifications/inventory, and publish snapshots |

Room/source assignments use canonical identity `room_id|source_kind|proxy_id`. Records include the real `device_id`/`proxy_id`, physical source identity, classification, intelligent `default_visible`, origin/provenance, confidence, routability evidence, and `available_rooms`. A single shared Apple TV proxy can therefore appear in several room assignments while `/sources` contains one physical source with a reverse room list.

Classification values are `physical_source`, `logical_source`, `media_service`, `favourite_group`, `infrastructure`, `endpoint`, `receiver_service`, and `unknown`. Routability does not imply source eligibility. `/sources.routing_candidates` retains even ineligible route nodes and advanced route edges; normal room Watch/Listen arrays contain classified/proven sources plus explicit fallbacks.

The physical inventory is keyed by producer/service identity rather than room assignment. `/sources` reports `graph_nodes`, `graph_edges`, `routes`, `infrastructure_nodes`, `ambiguous_candidates`, `unique_physical_logical_sources`, unique Watch/Listen source counts, and room Watch/Listen assignment counts. HA visibility overrides remain presentation-only options.

Commands are POSTs below `/rooms/{id-or-slug}`:

- `/watch` or `/listen`: `{"device_id":2393}` (names remain accepted for compatibility).
- `/volume`: `{"level":34}`.
- `/mute`: `{"mute":true}`.
- `/off`: `{}`.
- `/favourite`: `{"favourite_id":"s20277"}`.
- Remote paths include `/up`, `/down`, `/left`, `/right`, `/select`, `/back`, `/menu`, `/channel_up`, `/channel_down`, `/play`, `/pause`, `/stop`, `/previous`, and `/next` when valid for the active source adapter. Unsupported or unknown command targets return `409 Unsupported Command Target` without dispatch; Generic Media Player proxies are transport-only, while satellite/cable proxies retain navigation.

Digital Media `100002` is classified as infrastructure, not TuneIn. Installed online services are identified from real media-service proxy/device and binding evidence, and room availability requires a routed Listen path. A global favourite can target any requested room, but it is advertised for a room only when the matching service is routable there. Direct `/listen` returns `400 favourite_required`; it is never reported as successful TuneIn playback. A successful favourite dispatch returns HTTP 202 with:

```json
{"accepted":true,"dispatched":true,"dispatch_method":"composer_fallback","confirmation":"pending_room_feedback","playback_confirmed":false,"playback_timed_out":false,"favourite_request_id":"1063-...","confirmation_deadline":"... + 10000ms","room_id":"1063","provider":"TuneIn","favourite_id":"s20277"}
```

Every validated TuneIn favourite commits Target Room, Provider and Favourite variables, then fires the Composer **Favourite Requested** event exactly once. Composer uses a fixed room **Select Media > Broadcast Audio** action for playback. The ten-second transaction confirms only from changed requested provider/station media identity; Digital Media routing alone is insufficient.

Global favourite records expose `provider`, `provider_proxy`, `favourite_id`/`id`, `name`, optional `subtitle`, `control4_media_id`, `origin`, `availability`, `rooms`, and `control_method`. V0.8.25 reports `composer_fallback` for both discovered and manual TuneIn records; media IDs remain inventory metadata.

Remote commands resolve the active room/source assignment and send once to the underlying physical proxy—never to an intermediate matrix/receiver and never to both Control4 and a companion. SSE feedback never causes a command.
