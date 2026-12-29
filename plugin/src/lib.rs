//! VIbe Together's plugin (`vibe-together.asi`), for VISE or for ViceHook,
//! which runs VISE's plugins and scripts too (vicehook.rs). It holds the lobby and
//! the network link on a thread of its own, takes the script's commands from
//! the loader's event bus (`vibe_together:cmd`) and sends back the lobby's state,
//! the other players' looks and, every frame, where they should be shown.
//! Two more things the script cannot do itself: the server browser
//! (`vibe_together:servers`) and the app's picture on the phone in hand
//! (`vibe_together:phone`).
//! The script (`scripts/vibe_together.luau`) does the phone and the world.

mod clipboard;
pub mod ffi;
mod mods;
mod phone;
mod screen;
pub mod servers;
pub mod session;
mod vicehook;
mod vimp;
mod win;

use std::{
    ffi::c_void,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread::JoinHandle,
    time::{Duration, Instant},
};

use ffi::{HostApi, PluginInfo, StrView};
use phone::{Phone, EV_PHONE, EV_PHONE_STATE};
use servers::{Get, Servers, World, EV_SERVERS, EV_SERVERS_STATE};
use session::{Clipboard, Command, Out, Session, EV_CMD};
use vicehook::{ViceHook, EV_SPAWN};

const NAME: &str = "VIbe Together";
const VERSION: &str = env!("CARGO_PKG_VERSION");
const AUTHOR: &str = "VIbe";

/// How often VI:MP's client is asked how it is doing.
const VIMP_EVERY: Duration = Duration::from_millis(500);

/// This PC, for the server browser.
struct Pc;

fn saved_file() -> Option<std::path::PathBuf> {
    Some(win::plugin_folder()?.join("vibe-together").join("servers.json"))
}

impl World for Pc {
    fn clipboard(&mut self) -> Option<String> {
        clipboard::System.get()
    }
    fn copy(&mut self, text: &str) -> bool {
        clipboard::System.set(text)
    }
    fn open_link(&mut self, link: &str) -> bool {
        win::open_link(link)
    }
    fn vimp_connect(&mut self, server: &str, password: &str, name: &str) -> Result<(), String> {
        vimp::connect(server, password, name)
    }
    fn vimp_leave(&mut self) -> Result<(), String> {
        vimp::leave()
    }
    fn vimp_version(&mut self) -> Option<String> {
        match vimp::state() {
            ("ready", status) => Some(status["version"].as_str().unwrap_or("0.0.0").to_owned()),
            _ => None,
        }
    }
    fn opens(&mut self, scheme: &str) -> bool {
        win::opens(scheme)
    }
    fn loaded(&mut self, name: &str) -> bool {
        win::module(Some(name)).is_some()
    }
    fn fastermp_here(&mut self) -> bool {
        win::module(Some("sixm.dll")).is_some()
    }
    /// Written beside the old file and put in its place, so a crash leaves one of them whole.
    fn save(&mut self, text: &str) {
        let Some(file) = saved_file() else { return };
        let new = file.with_extension("new");
        let _ = file.parent().map(std::fs::create_dir_all);
        if std::fs::write(&new, text).is_ok() {
            let _ = std::fs::rename(&new, &file);
        }
    }
}

/// PortWatch's list or a server's own info, through Windows' own curl.
fn fetch(get: Get) -> Result<String, String> {
    use std::os::windows::process::CommandExt;
    const NO_WINDOW: u32 = 0x0800_0000;
    let curl = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into()) + "\\System32\\curl.exe";
    // A game server has no certificate: its info is plain http, and nothing is sent to it.
    let (proto, wait, url) = match get {
        Get::List => ("=https", "10", servers::LIST_URL.to_owned()),
        Get::Info(addr) => ("=http", "5", format!("http://{addr}/info.json")),
    };
    let out = std::process::Command::new(curl)
        .args(["-q", "-fsS", "-g", "--compressed", "--proto", proto, "--max-time", wait, "--max-filesize", "4000000"])
        .args(["-A", concat!("VIbe-Together/", env!("CARGO_PKG_VERSION")), &url])
        .stdin(std::process::Stdio::null())
        .creation_flags(NO_WINDOW)
        .output()
        .map_err(|_| "Windows' curl did not start".to_owned())?;
    if !out.status.success() {
        return Err("The server list did not answer".into());
    }
    String::from_utf8(out.stdout).map_err(|_| "The answer could not be read".into())
}

fn vimp_json() -> serde_json::Value {
    let (client, status) = vimp::state();
    serde_json::json!({ "kind": "client", "client": client, "status": status })
}

struct Plugin {
    host: usize,
    session: Arc<Mutex<Session>>,
    servers: Arc<Mutex<Servers>>,
    phone: Arc<Mutex<Phone>>,
    vicehook: Option<Arc<Mutex<ViceHook>>>,
    _claim: win::Named,
    outbox: Arc<Mutex<Vec<Out>>>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    tick: ffi::Handle,
    subs: Vec<ffi::Handle>,
    start: Instant,
}

static PLUGIN: Mutex<Option<Plugin>> = Mutex::new(None);

fn now_us(start: Instant) -> u64 {
    start.elapsed().as_micros() as u64
}

/// # Safety
/// `host` is VISE's table, valid while the plugin is loaded.
unsafe fn log(host: *const HostApi, level: i32, text: &str) {
    if let Some(f) = (*host).log {
        f((*host).ctx, level, StrView::of(text));
    }
}

unsafe fn emit(host: *const HostApi, out: &Out) {
    let Some(f) = (*host).emit_event else { return };
    let payload = out.payload.to_string();
    f((*host).ctx, StrView::of(out.name), StrView::of(&payload), 0);
}

unsafe extern "C" fn on_event(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(text) = payload.as_str() else { return };
        let Ok(cmd) = serde_json::from_str::<Command>(text) else { return };
        let (session, start, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.session.clone(), p.start, p.host as *const HostApi)
        };
        let mut out = Vec::new();
        session.lock().unwrap().command(cmd, now_us(start), &mut clipboard::System, &mut out);
        for o in &out {
            emit(host, o);
        }
    }));
}

unsafe extern "C" fn on_servers(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(Ok(ask)) = payload.as_str().map(serde_json::from_str::<servers::Ask>) else { return };
        let (servers, start, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.servers.clone(), p.start, p.host as *const HostApi)
        };
        // A script that has just started has not heard of VI:MP's client yet.
        let client = matches!(ask, servers::Ask::Browse(_)).then(vimp_json);
        let answers = servers.lock().unwrap().ask(ask, now_us(start), &mut Pc);
        for payload in client.into_iter().chain(answers) {
            emit(host, &Out { name: EV_SERVERS_STATE, payload });
        }
    }));
}

unsafe extern "C" fn on_phone(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(Ok(ask)) = payload.as_str().map(serde_json::from_str::<phone::Ask>) else { return };
        let (phone, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.phone.clone(), p.host as *const HostApi)
        };
        let answer = phone.lock().unwrap().ask(ask);
        if let Some(payload) = answer {
            emit(host, &Out { name: EV_PHONE_STATE, payload });
        }
    }));
}

unsafe extern "C" fn on_spawn(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(Ok(ask)) = payload.as_str().map(serde_json::from_str::<vicehook::Spawn>) else { return };
        let vicehook = PLUGIN.lock().unwrap().as_ref().and_then(|p| p.vicehook.clone());
        if let Some(v) = vicehook {
            v.lock().unwrap().ask(ask);
        }
    }));
}

unsafe extern "C" fn on_tick(_user: *mut c_void, _dt: f64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let (session, outbox, vicehook, start, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.session.clone(), p.outbox.clone(), p.vicehook.clone(), p.start, p.host as *const HostApi)
        };
        // Emit with no lock held: a handler may send a command straight back.
        let pending: Vec<Out> = std::mem::take(&mut *outbox.lock().unwrap());
        for o in &pending {
            emit(host, o);
        }
        let poses = session.lock().unwrap().poses(now_us(start));
        if let Some(o) = poses {
            emit(host, &o);
        }
        // Last: it waits a few frames. One at a time, so the others keep moving in between.
        let make = vicehook.and_then(|v| v.lock().unwrap().next());
        if make.is_some_and(|make| !make()) {
            log(host, ffi::LOG_WARN, "VIbe Together: ViceHook could not make another player's copy");
        }
    }));
}

/// # Safety
/// Called by VISE with its host table and an info block to fill.
#[no_mangle]
pub unsafe extern "C" fn vise_plugin_init(host: *const HostApi, info: *mut PluginInfo) -> i32 {
    if host.is_null() || info.is_null() {
        return ffi::ERR_INVALID_ARG;
    }
    let h = &*host;
    *info = PluginInfo {
        size: std::mem::size_of::<PluginInfo>() as u32,
        abi_major: ffi::ABI_MAJOR,
        abi_minor: ffi::ABI_MINOR,
        name: StrView::of(NAME),
        version: StrView::of(VERSION),
        author: StrView::of(AUTHOR),
    };
    if !ffi::compatible(h) {
        log(host, ffi::LOG_WARN, "VIbe Together: this loader is too old (it needs the event bus, ABI 1.3). Update VISE or ViceHook.");
        return ffi::ERR_ABI_MISMATCH;
    }
    let vicehook = ViceHook::of(h);
    let loader = if vicehook.is_some() { "ViceHook" } else { "VISE" };
    let Some(claim) = vicehook::claim(vicehook.is_some()) else {
        log(host, ffi::LOG_WARN, &format!("VIbe Together already runs in this game through the other loader: this copy ({loader}'s) stays off"));
        return ffi::ERR_INVALID_ARG;
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        let start = Instant::now();
        let session = Arc::new(Mutex::new(Session::new(start.elapsed().as_nanos() as u64 ^ (host as u64))));
        let outbox = Arc::new(Mutex::new(Vec::new()));
        let saved = saved_file().and_then(|f| std::fs::read_to_string(f).ok()).unwrap_or_default();
        // The plugin is in the layer's `plugins` folder with VISE, in its `mods` folder with ViceHook.
        let game_folder = win::plugin_folder().and_then(|p| Some(p.parent()?.to_owned())).unwrap_or_default();
        let servers = Arc::new(Mutex::new(Servers::new(fetch, &saved, game_folder)));
        let phone = Arc::new(Mutex::new(Phone::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let (session, servers, outbox, stop) = (session.clone(), servers.clone(), outbox.clone(), stop.clone());
            std::thread::Builder::new()
                .name("vibe-together-net".into())
                .spawn(move || {
                    let mut vimp_was = None;
                    let mut vimp_next = Instant::now();
                    while !stop.load(Ordering::Relaxed) {
                        let mut out = Vec::new();
                        session.lock().unwrap().poll(now_us(start), &mut out);
                        if let Some(payload) = servers.lock().unwrap().poll(now_us(start)) {
                            out.push(Out { name: EV_SERVERS_STATE, payload });
                        }
                        if let Some(payload) = servers.lock().unwrap().poll_look(&mut Pc) {
                            out.push(Out { name: EV_SERVERS_STATE, payload });
                        }
                        if Instant::now() >= vimp_next {
                            vimp_next = Instant::now() + VIMP_EVERY;
                            let now = Some(vimp_json());
                            if now != vimp_was {
                                out.extend(now.clone().map(|payload| Out { name: EV_SERVERS_STATE, payload }));
                                vimp_was = now;
                            }
                        }
                        if !out.is_empty() {
                            outbox.lock().unwrap().extend(out);
                        }
                        std::thread::sleep(Duration::from_millis(5));
                    }
                })
                .ok()
        };
        let mut subs = Vec::new();
        let mut s = ffi::OK;
        for (name, f) in [(EV_CMD, on_event as ffi::EventFn), (EV_SERVERS, on_servers), (EV_PHONE, on_phone), (EV_SPAWN, on_spawn)] {
            let mut sub = ffi::Handle::default();
            match (h.subscribe_event.unwrap())(h.ctx, StrView::of(name), f, std::ptr::null_mut(), &mut sub) {
                ffi::OK => subs.push(sub),
                e => s = e,
            }
        }
        let mut tick = ffi::Handle::default();
        let t = (h.register_tick.unwrap())(h.ctx, on_tick, std::ptr::null_mut(), &mut tick);
        *PLUGIN.lock().unwrap() =
            Some(Plugin { host: host as usize, session, servers, phone, vicehook: vicehook.map(|v| Arc::new(Mutex::new(v))), _claim: claim, outbox, stop, thread, tick, subs, start });
        (s, t)
    }));
    match result {
        Ok((ffi::OK, ffi::OK)) => {
            log(host, ffi::LOG_INFO, &format!("VIbe Together {VERSION} ready (on {loader})"));
            ffi::OK
        }
        Ok((s, t)) => {
            log(host, ffi::LOG_WARN, &format!("VIbe Together: could not register (event {s}, tick {t})"));
            vise_plugin_shutdown(host);
            ffi::ERR_INVALID_ARG
        }
        Err(_) => ffi::ERR_INVALID_ARG,
    }
}

/// # Safety
/// Called by VISE with the same host table before the plugin is unloaded.
#[no_mangle]
pub unsafe extern "C" fn vise_plugin_shutdown(host: *const HostApi) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(mut p) = PLUGIN.lock().unwrap().take() else { return };
        p.stop.store(true, Ordering::Relaxed);
        if let Some(t) = p.thread.take() {
            let _ = t.join();
        }
        p.session.lock().unwrap().shutdown();
        if !host.is_null() {
            let h = &*host;
            if let Some(f) = h.unregister_tick {
                f(h.ctx, p.tick);
            }
            if let Some(f) = h.unsubscribe_event {
                for sub in p.subs {
                    f(h.ctx, sub);
                }
            }
        }
    }));
}
