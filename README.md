<p align="center">
  <img src="logo.png" alt="VIbe Together logo" width="320">
</p>

# VIbe Together

Play together in one world, in a newer title. One player opens a lobby from
the VIbe app on the in-game phone; friends join it from the same app. Each
player sees the others in their own game. The app also lists the public
multiplayer servers of every platform and joins them, or hands over to the
client that does, and it changes your character: body, face, hair, clothes,
and looks you can save.

**One download has everything**: the mod, its body editor, its VI:MP client,
the script libraries and both mod loaders. You choose the loader, **VISE** or
**ViceHook**.

You need Windows x64 and your own copy of the title, already running. This
repository contains none of its files.

> **Status of 1.6.0:** the character app runs in the title on VISE, with
> VIbe-Roster's slots. Changes to a slot's body, face and clothes are new and
> have had little testing there. Lobbies and ViceHook are tested outside the
> title only. Please report what you find.

## Installing

Get `VIbe-Together-<version>.zip` from
[Releases](https://github.com/Temerarious/VIbe-Together/releases) and extract
it. Close the game first. Then pick **one** way:

### With VISE

1. No VISE yet? Extract `loaders/VISE/VISE-Runner-Bundle-1.2.1-windows-x64.zip`
   and run its `Install-VISE.cmd`, or copy its files beside the program that
   runs the game. (VIbe has VISE built in: skip this step.)
2. Copy `plugins` and `scripts` from the zip into the folder that has VISE's
   own `plugins` and `scripts`, beside `vise_core.dll`.
3. In `vise.ini`, `enable_overlay = true` lets the app open beside the phone.

### With ViceHook

1. No ViceHook, or one older than **0.37.0**? Copy `ViceHook.dll` and
   `ViceLuau.asi` from `loaders/ViceHook` into your launcher's `mods` folder.
   Keep your own if they are 0.37.0 or newer.
2. Copy everything **inside** the zip's `ViceHook` folder into that same `mods`
   folder, so that `vibe-together.asi` is beside `ViceHook.dll`.

Use one loader for it, not both: if both have the mod, the one that starts
first runs it and the other leaves it alone.

| | VISE | ViceHook |
|---|---|---|
| Lobbies, servers, character, saved looks | Yes | Yes |
| The app on the phone's own screen | With a VIbe that can draw there | No: beside the phone |
| The tile on the phone | With its icon and name | A plain icon with no name |
| Look of the app's panel | Rounded, in the Inter font | Square corners, in a Windows font |

To take it out, delete the files you copied: `vibe-together.asi`,
`modmee*`, `vimp.asi`, `vimp.ini` and the script `vibe_together`.

## Using it

Open **VIbe Together** on the phone (or press **F8**). With a VIbe that can
draw on the phone (1.0.3 on), the app opens on the phone's own screen and
takes the phone's buttons while it is open: d-pad (or arrows) to move,
left and right to change a setting or the tab, A (Enter) to choose, B
(Backspace) to go back and, from the tabs, to close it. With an older VIbe
it opens beside the phone.

The app has three tabs:

- **Servers**: every multiplayer server on PortWatch's public list (below).
- **Lobby**: create, join and run a small lobby of your own (below).
- **Character**: with **Use the preset's look** on, your story character
  wears the look of a preset - its head, skin, hair and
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
  the right stick. It has three tabs of its own:
  - **Character**: the preset, and **Saved looks**: up to 24, each with its
    preset, body, skin, face, hair, tattoos and clothes. **Save this look**
    keeps what you wear; then wear it again, replace it, rename it (copy a name
    first, Ctrl+C) or delete it. With VIbe-Roster, also which slot you edit
    (below).
  - **Body**: body fat, muscle, body sliders (breasts for a Woman),
    skin tone, skin warmth, wet look, freckles and moles, **Face shape** (head,
    jaw, chin, cheeks, nose, lips, eyes, ears, teeth, neck), **Bounce**,
    tattoos, and **Hair**: hairstyle (length comes from the
    style), hair colour, facial hair, its colour, eyebrows, and **any colour**
    for the hair and for beard and brows (hue, strength, brightness, tips of
    their own, streaks), and makeup, nails, piercings and chest hair.
  - **Clothing**: a line for each kind of the body editor's catalog (clothes,
    hats, glasses, jewellery ...) with what is worn in it, and a colour line
    under it, **None** (nothing of that kind: a jacket off, the shirt under it
    stays), and **Clothes fit**. A Man gets men's and anyone's pieces, a Woman
    women's and anyone's.

  Your character's own F5 choices are kept aside the first time
  (`<character file>.vibe-backup` next to the body editor) and come back when
  **Use the preset's look** goes off.

**Character slots.** [VIbe-Roster](https://github.com/Temerarious/VIbe-Roster)
(experimental, for VISE) adds two playable characters of your own. With it, the
Character tab has a **Character slot** line: Slot 3, Slot 4 or Story. Each keeps
a character of its own, and your story character never takes a slot's look.
Jaw, chin, cheek, nose and lip changes, **Bounce** and **Clothes fit** show only
while you play that slot, and may not show on every preset. Passers-by of the
same preset wear a slot's changes too while it is in the world.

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

### Servers

The list is [PortWatch](https://portwatch-vi.xyz/servers/)'s, with its names:
**Browse**, **Favourites** and **My servers** (those you joined, or added with
**Join copied address**). **Filters** choose the platform, the mode (roleplay,
freeroam, racing, PvP, co-op), the order, and only servers open to all. A
server's page shows its players, mode, language and description.

Each platform has its own way in, because each has a client of its own:

| Platform | Join does this |
|---|---|
| VI:MP | Joins in the game you are in, when the VI:MP client that comes with VIbe Together is new enough for the server. Otherwise it opens VI:MP's own launcher, or its download page |
| AmericasM | Opens the server in AmericasM's own launcher |
| FasterMP | Copies the join command (or the address) to paste into its F8 console |
| The fourth client on the list | Copies the address to paste into its launcher |

The launchers of the other platforms start their own copy of the game, not
VIbe. Most VI:MP servers take only a recent client: at the end of December 2026
that is newer than the 0.3.1 the included client is built from, so many servers
go to VI:MP's launcher.

The VI:MP client is `vimp.asi`, with its settings in `vimp.ini` beside it.
It does nothing until you pick a server
(`server=none`). The body editor does not need it: either works without the
other.

**Your other mods.** Before a VI:MP server is joined in your game, the app asks
the server which mod files it takes and looks at yours. Those it does not list
are already chosen to turn off; your other plugins and scripts can be turned off
too, as they may get in the way of the server's own. Nothing is deleted: the
files are moved (`vibe-together/mods-off.json` beside the mod says where from) and come
back when you choose **Leave server** or **Turn my mods back on**. A mod from
the `mods` folder that is already loaded needs a restart of the game. The
server's own mods are sent by the server; there is nothing to download by hand.
The other platforms do not say which mods they take.

For a server with a password, copy the password (Ctrl+C) before **Join now**.

## What works in this version

- Lobbies on the same network, or over a virtual network that joins your PCs
  (Radmin VPN, ZeroTier, Tailscale). Joining over the internet without one
  needs the host's UDP port (47810 to 47813) forwarded; a relay comes later.
- Players are shown as their character model and follow each other's position
  and facing. Walking animations, vehicles and outfits come next.
- A join code holds the host's address: share it only with people you play with.

## Building

Windows, Rust (the version in `rust-toolchain.toml`), Node, git, CMake and
Visual Studio 2022 or newer (C++):

    cargo build --release -p vibe-together
    powershell -File tools/build-parts.ps1
    powershell -File tools/package.ps1

- `target\release\vibe_together.dll` is the plugin (`vibe-together.asi`). The
  same file runs on both loaders.
- `tools/build-parts.ps1` gets the body editor (`body/`) and the VI:MP client
  (`vimp/`) from their own projects at a fixed commit, adds this repository's
  changes, builds them, and fetches both loaders' official releases, checked
  by SHA-256.
- `tools/package.ps1` puts the release zip in `dist`.

A tag `v<version>` does all of this on GitHub and publishes the release.

`cargo test` runs the protocol, lobby and plugin tests (real lobbies over this
PC's loopback). `vise-mod-test scripts --tests tests --lib <VISE's scripts/lib>`
runs the phone app's.

## Licence

GPL-3.0-or-later. Credit for VIbe goes to The VTLE Project Umbrella. See
NOTICE.md for the notices of the work this builds on.
