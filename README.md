# VIbe Together

Play together in one world. One player opens a lobby from the VIbe app on
the in-game phone; friends join it from the same app. Each player sees the
others in their own game.

A VISE mod: a plugin (`vibe-together.asi`) that holds the lobby and the
network link, and a script (`vibe_together.luau`) for the phone app and the
other players in the world. It needs VISE; the VIbe launcher's Mod Store
installs both.

## Using it

Open **VIbe Together** on the phone (or press **F8**). With a VIbe that can
draw on the phone (1.0.3 on), the app opens on the phone's own screen and
takes the phone's buttons while it is open: d-pad (or arrows) to move,
left and right to change a setting or the tab, A (Enter) to choose, B
(Backspace) to go back and, from the tabs, to close it. With an older VIbe
it opens beside the phone.

The app has two tabs:

- **Lobby**: create, join and run a lobby (below).
- **Character**: with **Use the preset's look** on, your story character
  (Jason or Lucia) wears the look of a preset - its head, skin, hair and
  body - through the body editor that comes with VIbe Together, in single
  player and in lobbies, kept like a character made on F5. A preset of the
  other sex brings that person's body. Choose body, age and preset (short
  names: $ $$ $$$ are the preset's low, mid and high wealth), or **Surprise
  me**. While the Character tab is open, a camera of the app's own looks at
  you from the front (on foot only; your own camera setting is not changed,
  and closing the tab gives the view back) and the phone's screen shows large
  on the right of the screen. Opened from the phone, the app goes on the
  screen in a phone frame and closes the phone (its EXIT is pressed for you);
  the same keys work (B on the tabs closes the app). **F8** opens it the same
  way. Turn yourself with **Q / E** or
  the right stick. Under the preset, two tabs:
  - **Body**: body fat, muscle, body sliders (breasts for a Woman),
    skin tone, skin warmth, wet look, freckles and moles, **Face shape** (head,
    jaw, chin, cheeks, nose, lips, eyes, ears, teeth, neck), **Bounce** and
    **Clothes fit**, tattoos, and **Hair**: hairstyle (length comes from the
    style), hair colour, facial hair, its colour, eyebrows, and **any colour**
    for the hair and for beard and brows (hue, strength, brightness, tips of
    their own, streaks).
  - **Clothing**: a line for each kind of the body editor's catalog (clothes,
    hats, glasses, jewellery, makeup ...) with what is worn in it, and a
    colour line under it, and **None** (nothing of that kind: a jacket off,
    the shirt under it stays). A Man gets men's and anyone's pieces, a Woman
    women's and anyone's.

  Your character's own F5 choices are kept aside the first time
  (`<character file>.vibe-backup` next to the body editor) and come back when
  **Use the preset's look** goes off.

Another mod that changes the game's dress routine - the Protagonist Swap mod
(`vicky-love.asi`, for one) - keeps the body editor's dress gate out (its log
says "dress gate: not in place"): without the gate the game's own outfit goes
on after cutscenes, sleep and shops, and the look's clothes come back late or
not at all. Use one of them.

VIbe Together comes with its own build of the Modmee Character Editor (the
body editor). If the launcher says plugins/modmee.asi belongs to Modmee
Character Editor, remove that one first, then install or update VIbe Together.

- **Create a lobby**: pick the player limit (2 to 16) and whether it shows on
  your network, then **Start lobby**. **Copy join code** puts the code on the
  clipboard to send to friends. The host can change the limit, remove a player
  and close the lobby.
- **Join a lobby**: pick one found on your network, or copy a friend's code
  and choose **Join with copied code**. **Leave lobby** takes you back to your
  own game.
- **VI:MP servers**: VI:MP's dedicated servers, from its public list, with
  players, ping and whether they need a password. Choose one to join it in
  the game you are playing - no VI:MP launcher, no restart. For a server with
  a password, copy the password (Ctrl+C) first; **Join copied address** joins
  a `host:port` you copied. **Leave server** takes you back to your own game.
  On a VI:MP server, VI:MP shows the other players (with its own voice chat:
  push to talk on **N**) and the app's own lobby is left. It needs **VI:MP for
  VIbe** from the launcher's Mod Store: VI:MP's client built with VIbe
  Together's way in (`vimp/` in this repository), with the ViceHook it is
  built for. Its `vimp.ini` starts with `server=none`: until you pick a
  server, VI:MP does nothing in your game. You join in the game you are in
  (your story, not VI:MP's freeroam start).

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
