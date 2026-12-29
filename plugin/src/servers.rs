//! The phone's Servers tab: PortWatch's public list of every multiplayer
//! server (https://portwatch-vi.xyz/servers/), your favourites and your own
//! servers, and joining one. No VISE or Windows in it: what it needs of them
//! comes through [`World`], so it is tested here.
//!
//! VI:MP's servers are joined in the game you are in, after a look at your mods
//! (mods.rs). A server that wants a newer VI:MP than the one in this game, and
//! the other platforms, need a client of their own that starts with the game:
//! for those the app hands over. It opens their join link, copies what they ask
//! for, or opens the page their client is downloaded from.
//!
//! Everything in the list was written by server owners: text is cleaned before
//! it is shown, and an address or link is used only if it has the exact shape
//! its platform gives it.

use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::mods::{self, Info, Mod};

pub const LIST_URL: &str = "https://portwatch-vi.xyz/api/servers/live";
pub const EV_SERVERS: &str = "vibe_together:servers";
pub const EV_SERVERS_STATE: &str = "vibe_together:servers_state";
pub const PER_PAGE: usize = 10;
/// The list is asked for again when it is this old and someone looks at it.
const FRESH_US: u64 = 30_000_000;
/// "Refresh" asks no more often than this (the site makes a new list every 15 s).
const AGAIN_US: u64 = 10_000_000;
const MAX_SAVED: usize = 200;

/// The platforms, as PortWatch names them, in its order.
pub const PLATFORMS: [(&str, &str); 4] =
    [("fastermp", "FasterMP"), ("vimp", "VI:MP"), ("americasm", "AmericasM"), ("leonidamp", "LeonidaMP")];
/// Where a platform's own client comes from; the page is opened, nothing is downloaded here.
const CLIENTS: [(&str, &str); 2] =
    [("vimp", "https://github.com/VI-MP/VI-MP/releases/latest"), ("americasm", "https://americasm.tech/")];
pub const MODES: [&str; 5] = ["roleplay", "freeroam", "racing", "pvp", "coop"];

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Ask {
    /// What the tab shows from now on.
    Browse(Query),
    Refresh,
    Details { id: String },
    /// For a VI:MP server your mods are looked at first, unless `checked`.
    Join { id: String, #[serde(default)] name: String, #[serde(default)] checked: bool },
    /// The page of the platform's own client.
    Get { id: String },
    /// Turns these mods off (as the check named them), or back on.
    ModsOff { files: Vec<String> },
    ModsOn,
    /// A VI:MP server by the address on the clipboard, kept in My servers.
    JoinCopied,
    Leave,
    Favourite { id: String, on: bool },
    /// Out of My servers.
    Forget { id: String },
    /// The clipboard's text, to name a saved look.
    Clip,
}

#[derive(Debug, Clone, Copy, Default, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum View {
    #[default]
    Browse,
    Favourites,
    Mine,
}

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Sort {
    #[default]
    Players,
    New,
    Name,
}

#[derive(Debug, Clone, Default, Deserialize, PartialEq)]
#[serde(default)]
pub struct Query {
    pub view: View,
    /// "" is every platform.
    pub platform: String,
    /// "" is every mode; "other" is the servers that say none.
    pub mode: String,
    pub sort: Sort,
    /// Only servers without a password or a whitelist.
    pub open: bool,
    pub page: usize,
}

/// What only the game's PC can do.
pub trait World {
    fn clipboard(&mut self) -> Option<String>;
    fn copy(&mut self, text: &str) -> bool;
    fn open_link(&mut self, link: &str) -> bool;
    fn vimp_connect(&mut self, server: &str, password: &str, name: &str) -> Result<(), String>;
    /// The version of the VI:MP client in this game, if it can join from here.
    fn vimp_version(&mut self) -> Option<String>;
    /// A program is registered for links of this kind ("vimp").
    fn opens(&mut self, scheme: &str) -> bool;
    /// This file is loaded in the game now.
    fn loaded(&mut self, name: &str) -> bool;
    fn vimp_leave(&mut self) -> Result<(), String>;
    /// FasterMP runs in this game.
    fn fastermp_here(&mut self) -> bool;
    fn save(&mut self, text: &str);
}

/// A server, cleaned. Also how favourites and My servers are kept.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Server {
    pub id: String,
    pub p: String,
    pub name: String,
    pub addr: String,
    /// The platform's own join link or command, checked; "" when it has none.
    pub join: String,
    #[serde(skip_serializing)]
    pub desc: String,
    #[serde(skip_serializing)]
    pub mode: String,
    #[serde(skip_serializing)]
    pub access: String,
    #[serde(skip_serializing)]
    pub langs: Vec<String>,
    #[serde(skip_serializing)]
    pub version: String,
    /// Players now; `None` when the server is not on the list.
    #[serde(skip_serializing, rename = "n")]
    pub players: Option<u32>,
    #[serde(skip_serializing)]
    pub max: u32,
    #[serde(skip_serializing)]
    pub since: u64,
    #[serde(skip_serializing)]
    pub official: bool,
}

/// One line of plain text: letters drawn as symbols made letters, and what the
/// screen's font cannot draw (and anything that controls text) left out.
pub fn clean(text: &str, max: usize) -> String {
    let plain = text.chars().filter_map(|c| {
        let cp = c as u32;
        let c = match cp {
            0x1D400..=0x1D6A3 => char::from(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"[(cp - 0x1D400) as usize % 52]),
            0x1D7CE..=0x1D7FF => char::from(b'0' + ((cp - 0x1D7CE) % 10) as u8),
            0xFF01..=0xFF5E => char::from_u32(cp - 0xFEE0)?,
            _ if c.is_whitespace() || c.is_control() => ' ',
            0x200B..=0x200F | 0x202A..=0x202E | 0x2060..=0x206F | 0xFE00..=0xFE0F => return None,
            // Pictures and dingbats, some of which the font has: a name reads better without.
            0x2500..=0x2BFF | 0x1F000.. => return None,
            _ => c,
        };
        (c == ' ' || crate::screen::can_draw(c)).then_some(c)
    });
    let line = plain.collect::<String>().split_whitespace().collect::<Vec<_>>().join(" ");
    let line = line.trim_matches(|c: char| c == '|' || c == ' ');
    if line.chars().count() <= max {
        return line.to_owned();
    }
    line.chars().take(max - 1).collect::<String>().trim_end().to_owned() + "…"
}

/// `host:port` with nothing else in it.
pub fn address(text: &str) -> Option<String> {
    let t = text.trim();
    let (host, port) = t.rsplit_once(':')?;
    let port_ok = port.len() <= 5 && port.bytes().all(|b| b.is_ascii_digit()) && port.parse::<u16>().is_ok_and(|p| p > 0);
    let host_ok = match host.strip_prefix('[').and_then(|h| h.strip_suffix(']')) {
        Some(v6) => v6.parse::<std::net::Ipv6Addr>().is_ok(),
        None => {
            !host.is_empty()
                && host.len() <= 200
                && !host.starts_with(['-', '.'])
                && host.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-')
        }
    };
    (port_ok && host_ok).then(|| t.to_owned())
}

/// The platform's join link or command, if it is exactly what that platform uses.
fn checked_join(platform: &str, join: &str, addr: &str) -> String {
    let ok = match platform {
        "vimp" => !addr.is_empty(),
        "americasm" => match (join.strip_prefix("https://americasm.tech/join/"), join.strip_prefix("americasm://connect/")) {
            (Some(code), _) => (4..=64).contains(&code.len()) && code.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'),
            (_, Some(a)) => address(a).is_some(),
            _ => false,
        },
        "fastermp" => join.strip_prefix("mod sixm join ").and_then(|r| r.split_once(' ')).is_some_and(|(a, key)| {
            !addr.is_empty() && a == addr && key.len() == 64 && key.bytes().all(|b| b.is_ascii_hexdigit())
        }),
        _ => false,
    };
    if ok { join.to_owned() } else { String::new() }
}

impl Server {
    /// Cleaned and checked; `None` when it is not one of the known platforms'.
    fn checked(mut self) -> Option<Self> {
        let id_ok = !self.id.is_empty() && self.id.len() <= 280 && !self.id.chars().any(char::is_control);
        if !id_ok || !PLATFORMS.iter().any(|(id, _)| *id == self.p) {
            return None;
        }
        self.addr = address(&self.addr).unwrap_or_default();
        self.join = checked_join(&self.p, &self.join, &self.addr);
        self.name = clean(&self.name, 80);
        if self.name.is_empty() {
            self.name = if self.addr.is_empty() { "(no name)".into() } else { self.addr.clone() };
        }
        self.desc = clean(&self.desc, 280);
        self.version = clean(&self.version, 20);
        self.langs = self.langs.iter().take(4).map(|l| clean(l, 3).to_uppercase()).collect();
        Some(self)
    }

    fn platform_name(&self) -> &'static str {
        PLATFORMS.iter().find(|(id, _)| *id == self.p).map_or("", |(_, name)| name)
    }

    fn locked(&self) -> bool {
        self.access == "password"
    }

    fn row(&self) -> Value {
        json!({
            "id": self.id, "name": self.name, "p": self.p, "platform": self.platform_name(), "mode": self.mode,
            "players": self.players, "max": self.max, "access": self.access,
        })
    }
}

/// PortWatch's list. An entry it cannot read is left out; the others stay.
pub fn parse_list(text: &str) -> Result<Vec<Server>, String> {
    #[derive(Deserialize)]
    struct List {
        servers: Vec<Value>,
    }
    let list: List = serde_json::from_str(text).map_err(|_| "PortWatch's answer could not be read".to_owned())?;
    Ok(list.servers.into_iter().filter_map(|v| serde_json::from_value::<Server>(v).ok()?.checked()).collect())
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    favourites: Vec<Server>,
    mine: Vec<Server>,
}

/// What is fetched, on a thread of its own.
pub enum Get<'a> {
    List,
    /// A VI:MP server's /info.json, by its checked address.
    Info(&'a str),
}
pub type Fetch = fn(Get) -> Result<String, String>;

/// A look at your mods before joining: the server's id, its info, your mods.
type Look = (String, Option<Info>, Vec<Mod>);

pub struct Servers {
    fetch: Fetch,
    coming: Option<Receiver<Result<Vec<Server>, String>>>,
    list: Vec<Server>,
    /// When the last answer came.
    at: Option<u64>,
    error: String,
    query: Query,
    saved: Saved,
    /// The game folder: `mods`, `plugins` and `scripts` are in it.
    root: PathBuf,
    looking: Option<Receiver<Look>>,
    /// The last look, for the answer after mods are turned off.
    look: Option<Look>,
    /// A mod that was turned off is still loaded: the game must start again first.
    restart: bool,
}

impl Servers {
    /// `saved`: what [`World::save`] kept last time.
    pub fn new(fetch: Fetch, saved: &str, root: PathBuf) -> Self {
        let mut saved: Saved = serde_json::from_str(saved).unwrap_or_default();
        for list in [&mut saved.favourites, &mut saved.mine] {
            *list = std::mem::take(list).into_iter().take(MAX_SAVED).filter_map(Server::checked).collect();
        }
        Self { fetch, coming: None, list: Vec::new(), at: None, error: String::new(), query: Query::default(), saved, root, looking: None, look: None, restart: false }
    }

    fn ask_list(&mut self, now_us: u64, older_than: u64) {
        if self.coming.is_some() || self.at.is_some_and(|at| now_us.saturating_sub(at) < older_than) {
            return;
        }
        let (send, coming) = channel();
        let fetch = self.fetch;
        let thread = std::thread::Builder::new().name("vibe-together-servers".into());
        if thread.spawn(move || send.send(fetch(Get::List).and_then(|t| parse_list(&t)))).is_ok() {
            self.coming = Some(coming);
        }
    }

    fn start_look(&mut self, s: &Server) {
        let (send, looking) = channel();
        let (fetch, root, id, addr) = (self.fetch, self.root.clone(), s.id.clone(), s.addr.clone());
        let thread = std::thread::Builder::new().name("vibe-together-mods".into());
        let look = move || {
            let info = fetch(Get::Info(&addr)).ok().and_then(|t| mods::parse_info(&t));
            let found = mods::scan(&root, info.as_ref().map_or(&[], |i| &i.allowed));
            send.send((id, info, found))
        };
        if thread.spawn(look).is_ok() {
            self.looking = Some(looking);
        }
    }

    /// What the look found, and how this server can be joined: "game", "link"
    /// (VI:MP's own launcher) or "get" (its launcher is not here).
    fn checked(&self, world: &mut dyn World) -> Value {
        let Some((id, info, found)) = &self.look else { return note("Choose the server again") };
        let have = world.vimp_version().unwrap_or_default();
        let need = info.as_ref().map_or("", |i| &i.min_client);
        let new_enough = need.is_empty() || mods::version(&have) >= mods::version(need);
        let way = if !have.is_empty() && new_enough {
            "game"
        } else if world.opens("vimp") {
            "link"
        } else {
            "get"
        };
        // VI:MP's own launcher starts its own copy of the game: the mods here do not matter to it.
        let found: &[Mod] = if way == "game" { found } else { &[] };
        json!({
            "kind": "check", "id": id, "way": way, "have": have, "need": need, "said": info.is_some(),
            "resources": info.as_ref().map_or(0, |i| i.resources), "restart": self.restart,
            "count": found.len(), "mods": found.iter().take(40).collect::<Vec<_>>(),
        })
    }

    /// The look at your mods, once it is done.
    pub fn poll_look(&mut self, world: &mut dyn World) -> Option<Value> {
        self.look = Some(self.looking.as_ref()?.try_recv().ok()?);
        self.looking = None;
        Some(self.checked(world))
    }

    /// A new list for the script, once it has come.
    pub fn poll(&mut self, now_us: u64) -> Option<Value> {
        let answer = match self.coming.as_ref()?.try_recv() {
            Ok(answer) => answer,
            Err(std::sync::mpsc::TryRecvError::Empty) => return None,
            Err(_) => Err("The server list could not be asked for".into()),
        };
        self.coming = None;
        self.at = Some(now_us);
        match answer {
            Ok(list) => {
                self.list = list;
                self.error.clear();
            }
            Err(e) => self.error = e, // the list from before stays
        }
        Some(self.page())
    }

    /// The server as it is now, or as it was kept.
    fn find(&self, id: &str) -> Option<&Server> {
        self.list.iter().chain(&self.saved.favourites).chain(&self.saved.mine).find(|s| s.id == id)
    }

    fn page(&self) -> Value {
        let q = &self.query;
        let kept = |list: &'_ [Server]| -> Vec<Server> {
            list.iter().map(|s| self.list.iter().find(|l| l.id == s.id).unwrap_or(s).clone()).collect()
        };
        let mut all = match q.view {
            View::Browse => self.list.clone(),
            View::Favourites => kept(&self.saved.favourites),
            View::Mine => kept(&self.saved.mine),
        };
        // Your own lists are short: shown whole, in the order you made them.
        if q.view == View::Browse {
            all.retain(|s| {
                (q.platform.is_empty() || s.p == q.platform)
                    && match q.mode.as_str() {
                        "" => true,
                        "other" => !MODES.contains(&s.mode.as_str()),
                        mode => s.mode == mode,
                    }
                    && (!q.open || s.access.is_empty() || s.access == "open")
            });
            match q.sort {
                Sort::Players => all.sort_by(|a, b| b.players.cmp(&a.players).then_with(|| a.name.cmp(&b.name))),
                Sort::New => all.sort_by(|a, b| b.since.cmp(&a.since).then_with(|| a.name.cmp(&b.name))),
                Sort::Name => all.sort_by_key(|s| s.name.to_lowercase()),
            }
        }
        let pages = all.len().div_ceil(PER_PAGE).max(1);
        let page = q.page.min(pages - 1);
        let rows: Vec<Value> = all.iter().skip(page * PER_PAGE).take(PER_PAGE).map(Server::row).collect();
        json!({
            "kind": "list", "view": q.view, "page": page, "pages": pages, "total": all.len(),
            "playing": all.iter().filter_map(|s| s.players).map(u64::from).sum::<u64>(),
            "loading": self.coming.is_some(), "loaded": self.at.is_some(), "error": self.error, "rows": rows, "mods_off": mods::count_off(&self.root),
        })
    }

    fn details(&self, id: &str, world: &mut dyn World) -> Value {
        let Some(s) = self.find(id) else { return note("That server is not on the list any more") };
        let mut v = s.row();
        let how = match s.p.as_str() {
            "vimp" if !s.addr.is_empty() => "game",
            "americasm" if !s.join.is_empty() => "link",
            "fastermp" if world.fastermp_here() => "command",
            _ => "copy",
        };
        let more = json!({
            "kind": "details", "desc": s.desc, "langs": s.langs.join(" "), "version": s.version, "addr": s.addr,
            "official": s.official, "how": how,
            "favourite": self.saved.favourites.iter().any(|f| f.id == s.id),
            "mine": self.saved.mine.iter().any(|f| f.id == s.id),
        });
        v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        v
    }

    fn mods_on(&mut self) -> Result<String, String> {
        let (n, failed) = mods::turn_on(&self.root);
        match failed.is_empty() {
            true => Ok(format!("{} back on (those in the mods folder from the next start)", count(n))),
            false => Err(format!("Still off, because another file has its place: {}", failed.join(", "))),
        }
    }

    fn save(&mut self, world: &mut dyn World) {
        world.save(&serde_json::to_string_pretty(&self.saved).unwrap_or_default());
    }

    /// To the front of My servers.
    fn keep(&mut self, s: Server, world: &mut dyn World) {
        self.saved.mine.retain(|m| m.id != s.id);
        self.saved.mine.insert(0, s);
        self.saved.mine.truncate(MAX_SAVED);
        self.save(world);
    }

    fn join(&mut self, s: &Server, name: &str, world: &mut dyn World) -> Result<String, String> {
        let gone = || "This server's address cannot be used".to_owned();
        match s.p.as_str() {
            "vimp" => {
                let addr = address(&s.addr).ok_or_else(gone)?;
                let look = self.look.as_ref().filter(|(id, ..)| *id == s.id).and_then(|(_, info, _)| info.as_ref());
                let need = look.map_or("", |i| &i.min_client).to_owned();
                let have = world.vimp_version();
                if have.is_none() || (!need.is_empty() && have.as_deref().and_then(mods::version) < mods::version(&need)) {
                    // Made from the checked address, never the list's own link.
                    return match world.opens("vimp") && world.open_link(&format!("vimp://connect/{addr}")) {
                        true => Ok("Opened VI:MP. It starts its own copy of the game: close this one first.".into()),
                        false => Err("VI:MP's launcher is not on this PC".into()),
                    };
                }
                if self.restart {
                    return Err("Restart the game first: a mod you turned off is still loaded".into());
                }
                let password = if s.locked() {
                    let text = world.clipboard().unwrap_or_default();
                    let text = text.trim();
                    if text.is_empty() || text.len() > 64 || text.contains(['\n', '\r']) {
                        return Err("Copy the server's password first (Ctrl+C), then choose Join".into());
                    }
                    text.to_owned()
                } else {
                    String::new()
                };
                world.vimp_connect(&addr, &password, name)?;
                Ok(String::new()) // the client's own state says the rest
            }
            "americasm" if !s.join.is_empty() && !world.opens("americasm") => {
                Err("AmericasM is not on this PC. Get it first, then choose Join again.".into())
            }
            "americasm" if !s.join.is_empty() => match world.open_link(&s.join) {
                true => Ok("Opened AmericasM. It starts its own copy of the game: close this one first.".into()),
                false => Err("The AmericasM link did not open. Is AmericasM installed?".into()),
            },
            "fastermp" if !s.join.is_empty() && world.fastermp_here() => match world.copy(&s.join) {
                true => Ok("Join command copied. Paste it into the console and press Enter.".into()),
                false => Err("Could not copy the join command".into()),
            },
            "fastermp" => match world.copy(if s.addr.is_empty() { &s.name } else { &s.addr }) {
                true => Ok("Copied. Start the game with FasterMP, press F8 and paste it there.".into()),
                false => Err("Could not copy the address".into()),
            },
            _ => {
                let what = if s.addr.is_empty() { &s.name } else { &s.addr };
                match world.copy(what) {
                    true => Ok(format!("Copied. Open {}'s launcher and paste it there.", s.platform_name())),
                    false => Err("Could not copy the address".into()),
                }
            }
        }
    }

    /// What the script asked, and the answers for it.
    pub fn ask(&mut self, ask: Ask, now_us: u64, world: &mut dyn World) -> Vec<Value> {
        let said = |r: Result<String, String>| match r {
            Ok(t) => json!({ "kind": "note", "text": t, "ok": true }),
            Err(t) => note(&t),
        };
        match ask {
            Ask::Browse(q) => {
                self.query = q;
                self.ask_list(now_us, FRESH_US);
                vec![self.page()]
            }
            Ask::Refresh => {
                self.ask_list(now_us, AGAIN_US);
                vec![self.page()]
            }
            Ask::Details { id } => vec![self.details(&id, world)],
            Ask::Join { id, name, checked } => {
                let Some(s) = self.find(&id).cloned() else {
                    return vec![note("That server is not on the list any more")];
                };
                if s.p == "vimp" && !s.addr.is_empty() && !checked {
                    self.start_look(&s);
                    return vec![json!({ "kind": "looking", "id": s.id })];
                }
                let r = self.join(&s, &clean(&name, 24), world);
                if r.is_ok() {
                    self.keep(s, world);
                }
                vec![said(r), self.details(&id, world)]
            }
            Ask::JoinCopied => {
                let copied = world.clipboard().unwrap_or_default();
                let Some(addr) = address(copied.trim().trim_start_matches("vimp://connect/")) else {
                    return vec![note("Copy a VI:MP server's address (host:port) first")];
                };
                let s = self.list.iter().find(|s| s.p == "vimp" && s.addr == addr).cloned().unwrap_or_else(|| Server {
                    id: format!("own-{addr}"),
                    p: "vimp".into(),
                    name: addr.clone(),
                    addr,
                    ..Server::default()
                });
                self.start_look(&s);
                let looking = json!({ "kind": "looking", "id": s.id });
                self.keep(s, world); // kept even if it does not answer: it is your server
                vec![looking, self.page()]
            }
            Ask::Get { id } => {
                let page = self.find(&id).and_then(|s| CLIENTS.iter().find(|(p, _)| *p == s.p));
                vec![said(match page {
                    Some((_, url)) if world.open_link(url) => Ok("Opened its download page in your browser".into()),
                    _ => Err("Its download page did not open".into()),
                })]
            }
            Ask::ModsOff { files } => {
                let loaded = files.iter().filter(|f| f.starts_with("mods/")).any(|f| world.loaded(f.rsplit('/').next().unwrap_or(f)));
                let (n, failed) = mods::turn_off(&self.root, &files);
                self.restart |= loaded && n > 0;
                if let Some((_, info, found)) = &mut self.look {
                    *found = mods::scan(&self.root, info.as_ref().map_or(&[], |i| &i.allowed));
                }
                let r = match failed.is_empty() {
                    true if self.restart => Ok(format!("{} off. Restart the game, then join.", count(n))),
                    true => Ok(format!("{} off", count(n))),
                    false => Err(format!("Could not turn off {}", failed.join(", "))),
                };
                vec![said(r), self.checked(world), self.page()]
            }
            Ask::ModsOn => vec![said(self.mods_on()), self.page()],
            Ask::Leave => {
                let r = world.vimp_leave();
                let back = if mods::count_off(&self.root) > 0 { self.mods_on() } else { Ok(String::new()) };
                let r = r.and(back).map(|b| if b.is_empty() { "Left the server".into() } else { format!("Left the server. {b}") });
                vec![said(r), self.page()]
            }
            Ask::Favourite { id, on } => {
                let Some(s) = self.find(&id).cloned() else { return Vec::new() };
                self.saved.favourites.retain(|f| f.id != id);
                if on {
                    self.saved.favourites.insert(0, s);
                    self.saved.favourites.truncate(MAX_SAVED);
                }
                self.save(world);
                vec![self.details(&id, world), self.page()]
            }
            Ask::Forget { id } => {
                self.saved.mine.retain(|m| m.id != id);
                self.save(world);
                vec![self.page()]
            }
            Ask::Clip => vec![json!({ "kind": "clip", "text": clean(&world.clipboard().unwrap_or_default(), 24) })],
        }
    }
}

fn count(n: usize) -> String {
    format!("{n} mod{}", if n == 1 { "" } else { "s" })
}

fn note(text: &str) -> Value {
    json!({ "kind": "note", "text": text, "ok": false })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Pc {
        clip: String,
        opened: Vec<String>,
        joined: Vec<[String; 3]>,
        saved: String,
        fastermp: bool,
        /// "" is 0.4.0.
        vimp: &'static str,
        no_vimp: bool,
        programs: Vec<&'static str>,
        loaded: bool,
    }
    impl World for Pc {
        fn clipboard(&mut self) -> Option<String> {
            Some(self.clip.clone())
        }
        fn copy(&mut self, text: &str) -> bool {
            self.clip = text.into();
            true
        }
        fn open_link(&mut self, link: &str) -> bool {
            self.opened.push(link.into());
            true
        }
        fn vimp_connect(&mut self, server: &str, password: &str, name: &str) -> Result<(), String> {
            self.joined.push([server.into(), password.into(), name.into()]);
            Ok(())
        }
        fn vimp_leave(&mut self) -> Result<(), String> {
            Ok(())
        }
        fn vimp_version(&mut self) -> Option<String> {
            (!self.no_vimp).then(|| if self.vimp.is_empty() { "0.4.0" } else { self.vimp }.into())
        }
        fn opens(&mut self, scheme: &str) -> bool {
            self.programs.contains(&scheme)
        }
        fn loaded(&mut self, _name: &str) -> bool {
            self.loaded
        }
        fn fastermp_here(&mut self) -> bool {
            self.fastermp
        }
        fn save(&mut self, text: &str) {
            self.saved = text.into();
        }
    }

    const LIST: &str = include_str!("../tests/data/servers.json");

    fn ask(json: Value) -> Ask {
        serde_json::from_value(json).unwrap()
    }

    fn site(get: Get) -> Result<String, String> {
        match get {
            Get::List => Ok(LIST.into()),
            Get::Info("203.0.113.5:7788") => Ok(r#"{"minClient":"0.3.9","allowedFiles":["menu.asi"],"resources":["a","b"]}"#.into()),
            Get::Info(_) => Err("no answer".into()),
        }
    }

    fn loaded(saved: &str) -> Servers {
        loaded_in(saved, PathBuf::from("no such folder"))
    }

    /// Asks to join, and waits for the look at the mods.
    fn look(s: &mut Servers, id: &str, pc: &mut Pc) -> Value {
        assert_eq!(s.ask(ask(json!({ "op": "join", "id": id })), 2, pc)[0]["kind"], "looking");
        (0..500)
            .find_map(|_| {
                std::thread::sleep(std::time::Duration::from_millis(2));
                s.poll_look(pc)
            })
            .expect("the look at the mods")
    }

    fn loaded_in(saved: &str, root: PathBuf) -> Servers {
        let mut s = Servers::new(site, saved, root);
        let first = s.ask(ask(json!({ "op": "browse" })), 0, &mut Pc::default());
        assert_eq!(first[0]["loading"], true);
        for _ in 0..500 {
            if s.poll(1).is_some() {
                return s;
            }
            std::thread::sleep(std::time::Duration::from_millis(2));
        }
        panic!("the list did not come");
    }

    fn names(page: &Value) -> Vec<&str> {
        page["rows"].as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap()).collect()
    }

    #[test]
    fn the_list_is_cleaned_filtered_and_sorted() {
        let (mut s, mut pc) = (loaded(""), Pc::default());
        let mut browse = |q: Value| s.ask(ask(q), 2, &mut pc).remove(0);
        let all = browse(json!({ "op": "browse" }));
        assert_eq!(names(&all)[..3], ["RP City", "Drift Club", "Story RP"]);
        assert_eq!(all["total"], 7, "an unknown platform is left out");
        assert_eq!(names(&browse(json!({ "op": "browse", "platform": "americasm" }))), ["Story RP", "Bad link"]);
        assert_eq!(names(&browse(json!({ "op": "browse", "mode": "racing" }))), ["Drift Club"]);
        assert_eq!(browse(json!({ "op": "browse", "mode": "other" }))["total"], 4);
        assert_eq!(names(&browse(json!({ "op": "browse", "open": true, "platform": "vimp", "sort": "name" }))), ["Bad address", "Drift Club"]);
        let far = browse(json!({ "op": "browse", "page": 9 }));
        assert_eq!((far["page"].as_u64(), far["pages"].as_u64()), (Some(0), Some(1)));
    }

    #[test]
    fn a_page_fits_in_a_script_event() {
        // VISE gives a script at most 512 values and 32 KB in one event.
        let one = serde_json::from_str::<Value>(LIST).unwrap()["servers"][0].clone();
        let servers: Vec<Value> = (0..900)
            .map(|i| {
                let mut o = one.clone();
                o["id"] = json!(format!("fm-{i:012}"));
                o["name"] = json!("Ж".repeat(500));
                o
            })
            .collect();
        let mut s = Servers::new(|_| Err(String::new()), "", PathBuf::new());
        s.list = parse_list(&json!({ "servers": servers }).to_string()).unwrap();
        let page = s.page();
        assert_eq!((page["rows"].as_array().unwrap().len(), page["pages"].as_u64()), (PER_PAGE, Some(90)));
        assert!(page.to_string().len() < 8000 && page.to_string().matches(':').count() < 300);
    }

    #[test]
    fn each_platform_is_joined_its_own_way() {
        let (mut s, mut pc) = (loaded(""), Pc::default());
        let mut join = |id: &str, pc: &mut Pc| s.ask(ask(json!({ "op": "join", "id": id, "name": "Ana", "checked": true })), 2, pc).remove(0);
        assert_eq!(join("vi-000000000002", &mut pc)["ok"], true);
        assert_eq!(pc.joined, [["203.0.113.5:7788", "", "Ana"].map(String::from)]);
        assert_eq!(join("vi-000000000003", &mut pc)["ok"], false, "a password is needed");
        pc.clip = "secret\n".into();
        assert_eq!(join("vi-000000000003", &mut pc)["ok"], true);
        assert_eq!(pc.joined[1][1], "secret");
        assert_eq!(join("am-000000000004", &mut pc)["ok"], false, "its launcher is not here");
        pc.programs = vec!["americasm"];
        join("am-000000000004", &mut pc);
        assert_eq!(pc.opened, ["https://americasm.tech/join/abcdefghijklmnop"]);
        join("fm-000000000001", &mut pc);
        assert_eq!(pc.clip, "play.example.com:14684");
        pc.fastermp = true;
        join("fm-000000000001", &mut pc);
        assert!(pc.clip.starts_with("mod sixm join play.example.com:14684 abab"));
        join("lm-000000000006", &mut pc);
        assert_eq!(pc.clip, "203.0.113.7:49251");
    }

    #[test]
    fn a_bad_address_or_link_is_never_used() {
        let (mut s, mut pc) = (loaded(""), Pc::default());
        for id in ["vi-000000000007", "am-000000000005"] {
            s.ask(ask(json!({ "op": "join", "id": id, "checked": true })), 2, &mut pc);
        }
        assert!(pc.joined.is_empty() && pc.opened.is_empty());
        for bad in ["", "host", "host:0", "host:70000", "a b:1", "-x:1", "h:1;x", "h/:1", "[zz]:1", "h:+1", "http://h:1"] {
            assert_eq!(address(bad), None, "{bad}");
        }
        for good in ["host.example:7788", "203.0.113.5:1", "[2001:db8::1]:65535"] {
            assert_eq!(address(good).as_deref(), Some(good));
        }
        assert_eq!(checked_join("americasm", "americasm://connect/h:1\" --x", ""), "");
        assert_eq!(checked_join("fastermp", &format!("mod sixm join h:1; quit {}", "a".repeat(64)), "h:1"), "");
    }

    #[test]
    fn favourites_and_my_servers_are_kept() {
        let (mut s, mut pc) = (loaded(""), Pc::default());
        let d = s.ask(ask(json!({ "op": "favourite", "id": "am-000000000004", "on": true })), 2, &mut pc);
        assert_eq!(d[0]["favourite"], true);
        s.ask(ask(json!({ "op": "join", "id": "vi-000000000002", "checked": true })), 2, &mut pc);
        pc.clip = " my.example.net:7788 ".into();
        let r = s.ask(ask(json!({ "op": "join_copied" })), 2, &mut pc);
        s.ask(ask(json!({ "op": "join", "id": r[0]["id"], "checked": true })), 2, &mut pc);
        assert_eq!(pc.joined[1][0], "my.example.net:7788");

        // Started again, with PortWatch not answering: both are still there.
        let mut s = Servers::new(|_| Err("no answer".into()), &pc.saved, PathBuf::new());
        let mut view = |v: &str, pc: &mut Pc| s.ask(ask(json!({ "op": "browse", "view": v })), 2, pc).remove(0);
        assert_eq!(names(&view("favourites", &mut pc)), ["Story RP"]);
        let mine = view("mine", &mut pc);
        assert_eq!(names(&mine), ["my.example.net:7788", "Drift Club"]);
        assert_eq!(mine["rows"][0]["players"], Value::Null);
        s.ask(ask(json!({ "op": "forget", "id": "own-my.example.net:7788" })), 2, &mut pc);
        assert!(!pc.saved.contains("my.example.net"));
        assert_eq!(s.ask(ask(json!({ "op": "join", "id": "vi-000000000002", "checked": true })), 2, &mut pc)[0]["ok"], true);
    }

    #[test]
    fn a_failed_list_keeps_the_one_before() {
        let (mut s, mut pc) = (loaded(""), Pc::default());
        s.fetch = |_| Err("PortWatch did not answer".into());
        s.ask(ask(json!({ "op": "refresh" })), 3, &mut pc);
        assert!(s.coming.is_none(), "not asked again so soon");
        s.ask(ask(json!({ "op": "refresh" })), AGAIN_US + 2, &mut pc);
        let page = (0..500).find_map(|_| {
            std::thread::sleep(std::time::Duration::from_millis(2));
            s.poll(AGAIN_US + 3)
        });
        let page = page.unwrap();
        assert_eq!((page["error"].as_str(), page["total"].as_u64()), (Some("PortWatch did not answer"), Some(7)));
    }

    #[test]
    fn the_client_a_server_needs_decides_how_it_is_joined() {
        let (mut s, mut pc) = (loaded(""), Pc { no_vimp: true, ..Pc::default() });
        let join = json!({ "op": "join", "id": "vi-000000000002", "checked": true });
        assert_eq!(look(&mut s, "vi-000000000002", &mut pc)["way"], "get");
        let r = s.ask(ask(join.clone()), 2, &mut pc);
        assert_eq!((r[0]["ok"].as_bool(), r[1]["mine"].as_bool()), (Some(false), Some(false)));
        s.ask(ask(json!({ "op": "get", "id": "vi-000000000002" })), 2, &mut pc);
        assert_eq!(pc.opened.pop().unwrap(), "https://github.com/VI-MP/VI-MP/releases/latest");

        // This game's client is older than the server takes: VI:MP's own launcher.
        pc = Pc { vimp: "0.3.1", programs: vec!["vimp"], ..Pc::default() };
        let c = look(&mut s, "vi-000000000002", &mut pc);
        assert_eq!((c["way"].as_str(), c["have"].as_str(), c["need"].as_str()), (Some("link"), Some("0.3.1"), Some("0.3.9")));
        s.ask(ask(join.clone()), 2, &mut pc);
        assert!(pc.joined.is_empty());
        assert_eq!(pc.opened, ["vimp://connect/203.0.113.5:7788"]);

        pc = Pc { vimp: "0.3.9", ..Pc::default() };
        assert_eq!(look(&mut s, "vi-000000000002", &mut pc)["way"], "game");
        s.ask(ask(join), 2, &mut pc);
        assert_eq!(pc.joined.len(), 1);
        // One that does not answer is tried with the client there is.
        let c = look(&mut s, "vi-000000000003", &mut pc);
        assert_eq!((c["way"].as_str(), c["said"].as_bool()), (Some("game"), Some(false)));
    }

    #[test]
    fn mods_the_server_refuses_go_off_for_the_visit() {
        let g = crate::mods::tests::Game::new("visit");
        let (mut s, mut pc) = (loaded_in("", g.0.clone()), Pc { loaded: true, ..Pc::default() });
        let c = look(&mut s, "vi-000000000002", &mut pc);
        assert_eq!((c["count"].as_u64(), c["mods"][0]["file"].as_str()), (Some(4), Some("mods/pack/extra.dll")));
        assert_eq!((c["mods"][0]["refused"].as_bool(), c["mods"][1]["refused"].as_bool()), (Some(true), Some(false)));
        let r = s.ask(ask(json!({ "op": "mods_off", "files": ["mods/pack/extra.dll"] })), 2, &mut pc);
        assert_eq!((r[0]["ok"].as_bool(), r[1]["count"].as_u64(), r[1]["restart"].as_bool()), (Some(true), Some(3), Some(true)));
        assert_eq!(r[2]["mods_off"], 1);
        // It is still loaded, so the server would still see it.
        let join = json!({ "op": "join", "id": "vi-000000000002", "checked": true });
        assert_eq!(s.ask(ask(join.clone()), 2, &mut pc)[0]["ok"], false);

        // The game started again: joined, and the mod is back after leaving.
        let mut s = loaded_in("", g.0.clone());
        assert_eq!(look(&mut s, "vi-000000000002", &mut pc)["restart"], false);
        assert_eq!(s.ask(ask(join), 2, &mut pc)[0]["ok"], true);
        assert!(!g.has("mods/pack/extra.dll"));
        let r = s.ask(ask(json!({ "op": "leave" })), 2, &mut pc);
        assert_eq!((r[0]["ok"].as_bool(), r[1]["mods_off"].as_u64()), (Some(true), Some(0)));
        assert!(g.has("mods/pack/extra.dll"));
    }
}
