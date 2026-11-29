# Migration to 0.13.0

For audio groups, update the existing protected Control4 driver instance to 0.12.0 or newer, then update HA through HACS/Marketplace and restart HA. Refresh the dashboard to load the bundled card. Older drivers keep their existing room controls; audio grouping stays hidden until the bridge reports Digital Audio support. Grouping applies to native Digital Audio sessions and explicitly configured, routed shared physical sources, with Add room and Leave/Remove controls under Listen.

Update the existing Control4 bridge instance with the protected driver and verify its listener before updating HA. The HA integration requires the new licence endpoint and will request reauthentication with older or unlicensed drivers.

Keep the existing HA entry and Composer instance. Room entity identifiers, integration options and Composer programming are preserved. Complete the controller-bound licence activation in HA. Replace the previous dashboard resource for this card with `/dps_control4/room-card.js`, then refresh the browser.

The protected driver automatically exposes AV rooms based on endpoints and source routes. Review Configure > Rooms and source visibility after refreshing Control4. Audio-only cards show Listen, with no Watch tab.

An older unrestricted package may be retained locally for rollback. It cannot be revoked through the new licensing system. Protected driver source and licence issuing tools are maintained in the private repository; only encrypted driver packages should be distributed.
