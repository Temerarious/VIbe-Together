//! VI:MP's servers from VIbe Together's app: the public list (VI:MP's
//! masterlist), and joining one in the running game through the VI:MP client
//! built for VIbe (`vimp.asi` with `vimp_vibe.inc`: its `vimp_vibe_*`
//! exports). The script sends `vibe_together:vimp` (`{"op":"list"}`,
//! `{"op":"connect","server":"ip:port","name":"..."}`, with
//! `"password_copied":true` for a locked one, `"server_copied":true` for an
//! address the player copied, and `{"op":"leave"}`) and
//! gets `vibe_together:vimp_state` back: the list, what a request did, and,
//! once a second while it changes, the client's own state.

use std::{
    net::{SocketAddr, TcpStream, ToSocketAddrs},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

use serde::Deserialize;
use serde_json::{json, Value};

use crate::session::{Clipboard, Out};

pub const EV_VIMP: &str = "vibe_together:vimp";
pub const EV_VIMP_STATE: &str = "vibe_together:vimp_state";
/// VI:MP's public list: the servers that announce themselves.
const MASTERLIST: &str = "https://masterlist.vimp.app/servers";
/// More are not shown (nor pinged).
const MOST: usize = 200;
const PINGED: usize = 40;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Ask {
    List,
    Connect {
        #[serde(default)]
        server: String,
        #[serde(default)]
        name: String,
        /// The password is what the player copied (Ctrl+C) before.
        #[serde(default)]
        password_copied: bool,
        /// The address too.
        #[serde(default)]
        server_copied: bool,
    },
    Leave,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Listed {
    pub name: String,
    pub addr: String,
    pub players: u32,
    pub max: u32,
    pub locked: bool,
    pub official: bool,
    pub version: String,
}

/// `{"servers":[...]}` (or a bare array) from the masterlist: the entries
/// with an address and a port, once each, official ones first.
pub fn parse_list(text: &str) -> Result<Vec<Listed>, String> {
    let value: Value = serde_json::from_str(text.trim_start_matches('\u{feff}')).map_err(|_| "the list is not JSON".to_string())?;
    let list = value
        .get("servers")
        .and_then(Value::as_array)
        .or_else(|| value.as_array())
        .ok_or("the list has no servers")?;
    let mut out: Vec<Listed> = Vec::new();
    for e in list {
        let ip = e.get("ip").and_then(Value::as_str).unwrap_or_default().trim();
        let port = e.get("port").and_then(Value::as_u64).unwrap_or(0);
        if ip.is_empty() || port == 0 || port > u16::MAX as u64 || ip.contains(['/', ' ', '\\']) {
            continue;
        }
        let addr = format!("{ip}:{port}");
        if out.iter().any(|o| o.addr.eq_ignore_ascii_case(&addr)) {
            continue;
        }
        let text = |k: &str| e.get(k).and_then(Value::as_str).unwrap_or_default().chars().take(64).collect::<String>();
        let num = |k: &str| e.get(k).and_then(Value::as_u64).unwrap_or(0).min(10_000) as u32;
        let flag = |k: &str| e.get(k).and_then(Value::as_bool).unwrap_or(false);
        out.push(Listed {
            name: { let n = text("name"); if n.trim().is_empty() { addr.clone() } else { n } },
            addr,
            players: num("players"),
            max: num("max_players"),
            locked: flag("locked"),
            official: flag("official"),
            version: text("version"),
        });
        if out.len() >= MOST {
            break;
        }
    }
    out.sort_by(|a, b| b.official.cmp(&a.official).then(b.players.cmp(&a.players)));
    Ok(out)
}

/// The list, read with Windows' own curl.exe (as VI:MP's launcher does): no
/// HTTP library in the plugin.
fn fetch_list() -> Result<Vec<Listed>, String> {
    let mut cmd = std::process::Command::new("curl.exe");
    cmd.args(["-fsSL", "--proto", "=https", "--max-time", "8", "-A"])
        .arg(concat!("VIbe-Together/", env!("CARGO_PKG_VERSION")))
        .arg(MASTERLIST);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    let out = cmd.output().map_err(|e| format!("cannot run curl.exe ({e})"))?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr).trim().trim_start_matches("curl: ").to_string();
        return Err(if err.is_empty() { "VI:MP's server list did not answer".into() } else { err });
    }
    parse_list(&String::from_utf8_lossy(&out.stdout))
}

/// How long a TCP connect to the server's port takes (VI:MP answers its info
/// there), in ms; None when it does not answer in 500 ms.
fn ping(addr: &str) -> Option<u32> {
    let target: SocketAddr = addr.to_socket_addrs().ok()?.next()?;
    let began = Instant::now();
    TcpStream::connect_timeout(&target, Duration::from_millis(500)).ok()?;
    Some(began.elapsed().as_millis().min(9_999) as u32)
}

/// A `host:port` the client can be given.
pub fn valid_server(s: &str) -> bool {
    let Some((host, port)) = s.rsplit_once(':') else { return false };
    !host.is_empty()
        && host.len() <= 253
        && host.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-'))
        && port.parse::<u16>().is_ok_and(|p| p != 0)
}

// ---------------------------------------------------------------------------
// The VI:MP client in this game
// ---------------------------------------------------------------------------

#[cfg(windows)]
mod client {
    use std::ffi::{c_char, c_void, CString};

    #[link(name = "kernel32")]
    extern "system" {
        fn GetModuleHandleW(name: *const u16) -> *mut c_void;
        fn GetProcAddress(module: *mut c_void, name: *const c_char) -> *mut c_void;
    }

    type Connect = unsafe extern "C" fn(*const c_char, *const c_char, *const c_char) -> i32;
    type Leave = unsafe extern "C" fn() -> i32;
    type Status = unsafe extern "C" fn(*mut c_char, i32) -> i32;

    pub enum Found {
        /// No vimp.asi in the game.
        Missing,
        /// A vimp.asi without VIbe's way in (VI:MP's own build).
        Old,
        Ready { connect: Connect, leave: Leave, status: Status },
    }

    pub fn find() -> Found {
        let name: Vec<u16> = "vimp.asi\0".encode_utf16().collect();
        // SAFETY: a module of this process by name; its exports by name, used
        // with the signatures vimp_vibe.inc declares (vimp_vibe_api 1).
        unsafe {
            let module = GetModuleHandleW(name.as_ptr());
            if module.is_null() {
                return Found::Missing;
            }
            let get = |n: &[u8]| GetProcAddress(module, n.as_ptr().cast());
            let (api, c, l, s) =
                (get(b"vimp_vibe_api\0"), get(b"vimp_vibe_connect\0"), get(b"vimp_vibe_leave\0"), get(b"vimp_vibe_status\0"));
            if api.is_null() || c.is_null() || l.is_null() || s.is_null() {
                return Found::Old;
            }
            let api: unsafe extern "C" fn() -> i32 = std::mem::transmute(api);
            if api() != 1 {
                return Found::Old;
            }
            Found::Ready {
                connect: std::mem::transmute::<*mut c_void, Connect>(c),
                leave: std::mem::transmute::<*mut c_void, Leave>(l),
                status: std::mem::transmute::<*mut c_void, Status>(s),
            }
        }
    }

    pub fn connect(f: Connect, server: &str, password: &str, name: &str) -> bool {
        let (Ok(s), Ok(p), Ok(n)) = (CString::new(server), CString::new(password), CString::new(name)) else { return false };
        // SAFETY: three terminated strings, copied by the client before it returns.
        unsafe { f(s.as_ptr(), p.as_ptr(), n.as_ptr()) == 0 }
    }

    pub fn leave(f: Leave) -> bool {
        // SAFETY: no arguments; the client only notes the ask.
        unsafe { f() == 0 }
    }

    pub fn status(f: Status) -> Option<String> {
        let mut buf = vec![0u8; 1024];
        // SAFETY: the buffer's own length; the client copies only when it fits.
        let need = unsafe { f(buf.as_mut_ptr().cast(), buf.len() as i32) };
        if need <= 0 || need as usize > buf.len() {
            return None;
        }
        buf.truncate(need as usize - 1);
        String::from_utf8(buf).ok()
    }
}

#[cfg(not(windows))]
mod client {
    pub enum Found {
        Missing,
    }
    pub fn find() -> Found {
        Found::Missing
    }
}

/// What the app shows of the client: not there, too old, or its state.
fn client_state() -> Value {
    match client::find() {
        client::Found::Missing => json!({ "client": "missing" }),
        #[cfg(windows)]
        client::Found::Old => json!({ "client": "old" }),
        #[cfg(windows)]
        client::Found::Ready { status, .. } => {
            let state = client::status(status).and_then(|s| serde_json::from_str::<Value>(&s).ok()).unwrap_or(Value::Null);
            json!({ "client": "ready", "status": state })
        }
    }
}

pub struct Vimp {
    listing: Arc<AtomicBool>,
    shown: Value,
    next: Instant,
}

impl Vimp {
    pub fn new() -> Self {
        Self { listing: Arc::new(AtomicBool::new(false)), shown: Value::Null, next: Instant::now() }
    }

    /// One of the script's asks. The list is read on a thread of its own and
    /// comes back through `outbox`.
    pub fn handle(&mut self, text: &str, outbox: &Arc<Mutex<Vec<Out>>>) -> Vec<Out> {
        let Ok(ask) = serde_json::from_str::<Ask>(text) else { return Vec::new() };
        match ask {
            Ask::List => {
                if self.listing.swap(true, Ordering::SeqCst) {
                    return Vec::new();
                }
                let (listing, outbox) = (self.listing.clone(), outbox.clone());
                let started = std::thread::Builder::new().name("vibe-together-vimp-list".into()).spawn(move || {
                    let payload = match fetch_list() {
                        Ok(list) => {
                            let pings: Vec<Option<u32>> = std::thread::scope(|scope| {
                                let handles: Vec<_> = list
                                    .iter()
                                    .take(PINGED)
                                    .map(|s| scope.spawn(move || ping(&s.addr)))
                                    .collect();
                                handles.into_iter().map(|h| h.join().ok().flatten()).collect()
                            });
                            let servers: Vec<Value> = list
                                .iter()
                                .enumerate()
                                .map(|(i, s)| {
                                    json!({
                                        "name": s.name, "addr": s.addr, "players": s.players, "max": s.max,
                                        "locked": s.locked, "official": s.official, "version": s.version,
                                        "ping": pings.get(i).copied().flatten(),
                                    })
                                })
                                .collect();
                            json!({ "kind": "list", "servers": servers })
                        }
                        Err(e) => json!({ "kind": "list", "servers": [], "error": e }),
                    };
                    outbox.lock().unwrap().push(Out { name: EV_VIMP_STATE, payload });
                    listing.store(false, Ordering::SeqCst);
                });
                if started.is_err() {
                    self.listing.store(false, Ordering::SeqCst);
                }
                Vec::new()
            }
            Ask::Connect { server, name, password_copied, server_copied } => {
                let copied = (password_copied || server_copied).then(|| crate::clipboard::System.get()).flatten();
                let server = if server_copied { copied.clone().unwrap_or_default() } else { server }.trim().to_string();
                let password = if password_copied { copied.unwrap_or_default().trim().to_string() } else { String::new() };
                let name: String = name.chars().filter(|c| !c.is_control()).take(32).collect();
                let result = if !valid_server(&server) {
                    Err(if server_copied {
                        "Copy a server address (host:port) first."
                    } else {
                        "That is not a server address (host:port)."
                    })
                } else if password_copied && (password.is_empty() || password.len() > 64) {
                    Err("Copy the server's password first.")
                } else {
                    self.ask(|f| match f {
                        #[cfg(windows)]
                        client::Found::Ready { connect, .. } => client::connect(connect, &server, &password, &name),
                        _ => false,
                    })
                };
                self.next = Instant::now();
                vec![self.result("connect", result)]
            }
            Ask::Leave => {
                let result = self.ask(|f| match f {
                    #[cfg(windows)]
                    client::Found::Ready { leave, .. } => client::leave(leave),
                    _ => false,
                });
                self.next = Instant::now();
                vec![self.result("leave", result)]
            }
        }
    }

    fn ask(&self, call: impl FnOnce(client::Found) -> bool) -> Result<(), &'static str> {
        match client::find() {
            client::Found::Missing => Err("VI:MP is not in this game. Install VI:MP for VIbe from the launcher's Mod Store."),
            #[cfg(windows)]
            client::Found::Old => Err("This VI:MP cannot join from the game. Install VI:MP for VIbe from the launcher's Mod Store."),
            #[cfg(windows)]
            found => {
                if call(found) {
                    Ok(())
                } else {
                    Err("VI:MP did not take the request.")
                }
            }
        }
    }

    fn result(&self, op: &str, result: Result<(), &str>) -> Out {
        Out {
            name: EV_VIMP_STATE,
            payload: match result {
                Ok(()) => json!({ "kind": "result", "op": op, "ok": true }),
                Err(e) => json!({ "kind": "result", "op": op, "ok": false, "error": e }),
            },
        }
    }

    /// Once a frame: the client's state, once a second, when it changed.
    pub fn tick(&mut self) -> Option<Out> {
        let now = Instant::now();
        if now < self.next {
            return None;
        }
        self.next = now + Duration::from_secs(1);
        let state = client_state();
        if state == self.shown {
            return None;
        }
        self.shown = state.clone();
        let mut payload = state;
        payload["kind"] = json!("client");
        Some(Out { name: EV_VIMP_STATE, payload })
    }
}

impl Default for Vimp {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_masterlist_is_read_once_per_address_official_first() {
        let list = parse_list(
            r#"{"servers":[
                {"name":"A","ip":"1.2.3.4","port":7788,"players":3,"max_players":32,"version":"0.3.1","locked":false},
                {"name":"B","ip":"5.6.7.8","port":30120,"players":1,"max_players":null,"official":true},
                {"name":"dup","ip":"1.2.3.4","port":7788},
                {"name":"no port","ip":"9.9.9.9"},
                {"name":"bad","ip":"a/b","port":1}
            ]}"#,
        )
        .unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].name, "B");
        assert_eq!(list[0].max, 0);
        assert_eq!(list[1].addr, "1.2.3.4:7788");
        assert_eq!(list[1].players, 3);
        assert!(parse_list("nope").is_err());
    }

    #[test]
    fn only_host_and_port_are_servers() {
        assert!(valid_server("1.2.3.4:7788"));
        assert!(valid_server("play.example.com:30120"));
        assert!(!valid_server("1.2.3.4"));
        assert!(!valid_server("1.2.3.4:0"));
        assert!(!valid_server("a b:1"));
        assert!(!valid_server(":7788"));
    }
}
