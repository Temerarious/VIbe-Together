# VIbe Together

Play together in one world. One player opens a lobby from the VIbe app on
the in-game phone; friends join it from the same app. Each player sees the
others in their own game.

A VISE mod: a plugin (`vibe-together.asi`) that holds the lobby and the
network link, and a script (`vibe_together.luau`) for the phone app and the
other players in the world. It needs VISE; the VIbe launcher's Mod Store
installs both.

## Using it

Open **VIbe Together** on the phone (or press **F7**). With a VIbe that can
draw on the phone (1.0.3 on), the app opens on the phone's own screen and
takes the phone's buttons while it is open: d-pad (or arrows) to move,
left and right to change a setting or the tab, A (Enter) to choose, B
(Backspace) to go back and, from the tabs, to close it. With an older VIbe
it opens beside the phone.

The app has two tabs:

- **Lobby**: create, join and run a lobby (below).
- **Character**: the character you play in lobbies, kept apart from your
  story character (who waits, hidden, where you left them). Choose body,
  age and look; the look stands where the view shows it whole while you
  choose, and (with VIbe 1.0.4 on) shows enlarged, turning, in a window on
  the phone.
  - **Wardrobe**: every piece of the body editor's catalog (clothes, hats,
    glasses, jewellery, hair, beards, makeup ...) on any look: choose the
    kind, then its style and colour.
  - **Body**: height, body fat, muscle, body sliders, skin tone and tattoos,
    through the body editor that comes with VIbe Together. Height only goes
    taller than the look's own; while it is on, other people in the world of
    the same model wear the same body.

- **Create a lobby**: pick the player limit (2 to 16) and whether it shows on
  your network, then **Start lobby**. **Copy join code** puts the code on the
  clipboard to send to friends. The host can change the limit, remove a player
  and close the lobby.
- **Join a lobby**: pick one found on your network, or copy a friend's code
  and choose **Join with copied code**. **Leave lobby** takes you back to your
  own game.

Beside the phone, the app's screens need `enable_overlay = true` in
`vise.ini`.

## What works in this version

- Lobbies on the same network, or over a virtual network that joins your PCs
  (Radmin VPN, ZeroTier, Tailscale). Joining over the internet without one
  needs the host's UDP port (47810 to 47813) forwarded; a relay comes later.
- Players are shown as their character model and follow each other's position
  and facing. Walking animations, vehicles and outfits come next.
- A join code holds the host's address: share it only with people you play with.

## Building

Windows, Rust (stable):

    cargo build --release -p vibe-together

`target\release\vibe_together.dll` is the plugin: install it as
`plugins\vibe-together.asi` beside VISE, and `scripts\vibe_together.luau` with
`scripts\vibe_together\icon.png` into VISE's `scripts` folder.

The body editor (`plugins\modmee.asi`, `plugins\modmee_core\`) is the
Modmee Character Editor at the commit named in
`.github/workflows/release.yml`, with `body/vibe_ext.inc` added and
`body/modmee.patch` applied; it builds with Visual Studio 2022 (C++) and
CMake against VISE's SDK headers. Installed separately from the store,
Modmee would clash with it.

`cargo test` runs the protocol, lobby and plugin tests (real lobbies over
this PC's loopback).

## Licence

GPL-3.0-or-later. Credit for VIbe goes to The VTLE Project Umbrella. See
NOTICE.md for the notices of the work this builds on.
