# Notices

VIbe Together is part of VIbe, a VTLE Project Umbrella project, and is
licensed under the GNU General Public License, version 3 or later (LICENSE).

The licences of the work below require their notices to stay with it.

## ReVIvedMP (GPL-3.0-or-later)

Copyright (c) the ReVIvedMP contributors.

`crates/vt-net/src/seq.rs`, `clock.rs` and `conn.rs` are adapted from
ReVIvedMP's `crates/revived-net` (commit 60ea182). The packet header and
reliable-part layout in `crates/vt-net/src/proto.rs` follow ReVIvedMP's
protocol v0 design. Each file says what was changed.

## Modmee Character Editor (GPL-3.0-or-later)

The body editor in the release (`plugins/modmee.asi`,
`plugins/modmee_core/`) is the Modmee Character Editor built from its source
at commit `adf2ce2b02f45a3603e844e7bc25e98005114464`
(https://github.com/Modmee/modmee-character-editor), modified: this
repository adds `body/vibe_ext.inc` and applies `body/modmee.patch`
(changed 13 Dec 2026), so VIbe Together's phone app can ask it for a body.
Its licence and its own notices, which carry the notices of the work it
builds on, are in `licences/body-editor/` in the release. The interface
follows the design of the modmee-vimp fork's `vimp_ext.inc`
(GPL-3.0-or-later).

## VI:MP (GPL-3.0-or-later)

Copyright (c) the VI:MP contributors.

`VI-MP-for-VIbe-<version>.zip` in the release is VI:MP's client
(`mods/vimp.asi`) built from its source at commit
`6c962b44f683a419cb31d599f465f973ae53bb3c` (v0.3.1,
https://github.com/bcortezf/VI-MP), modified: this repository adds
`vimp/vimp_vibe.inc` and applies `vimp/vimp-vibe.patch` (changed 14 Dec
2026), so VIbe Together's app can join, leave and change servers while the
game runs. The ViceHook beside it (`mods/ViceHook.dll`) is built as that
commit's release workflow builds it. VI:MP's licence and third-party notices
are in `licences/vi-mp/` in that zip.

## Inter (SIL Open Font License 1.1)

Copyright 2020 The Inter Project Authors (https://github.com/rsms/inter)

The phone app's screens are drawn in Inter, built into the plugin from
`plugin/assets/Inter.ttf`. Its licence is `plugin/assets/Inter-OFL.txt`
(`Inter-OFL.txt` in the release).

## VISE (MIT)

Copyright (c) 2026 letilav0

`plugin/src/ffi.rs` declares the parts of VISE's plugin ABI
(`sdk/include/vise.h`) this plugin uses.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
