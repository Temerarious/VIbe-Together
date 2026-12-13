# VIbe Together

Play together in one world. One player opens a lobby from the VIbe app on
the in-game phone; friends join it from the same app. Each player sees the
others in their own game.

A VISE mod: a plugin (`vibe-together.asi`) that holds the lobby and the
network link, and a script (`vibe_together.luau`) for the phone app and the
other players in the world. It needs VISE; the VIbe launcher's Mod Store
installs both.

## Using it

Open **VIbe Together** on the phone (or press **F7**).

- **Create a lobby**: pick the player limit (2 to 16) and whether it shows on
  your network, then **Start lobby**. **Copy join code** puts the code on the
  clipboard to send to friends. The host can change the limit, remove a player
  and close the lobby.
- **Join a lobby**: pick one found on your network, or copy a friend's code
  and choose **Join with copied code**. **Leave lobby** takes you back to your
  own game.

The app's screens need `enable_overlay = true` in `vise.ini`.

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

`cargo test` runs the protocol, lobby and plugin tests (real lobbies over
this PC's loopback).

## Licence

GPL-3.0-or-later. Credit for VIbe goes to The VTLE Project Umbrella. See
NOTICE.md for the notices of the work this builds on.
