//! VIbe Together's VISE plugin (`vibe-together.asi`). It holds the lobby and
//! the network link on a thread of its own, takes the script's commands from
//! VISE's event bus (`vibe_together:cmd`) and sends back the lobby's state,
//! the other players' looks and, every frame, where they should be shown.
//! The script (`scripts/vibe_together.luau`) does the phone and the world.

mod clipboard;
mod ffi;
pub mod phone;
pub mod screen;
pub mod session;
pub mod vimp;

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
use session::{Command, Out, Session, EV_CMD};
use vimp::{Vimp, EV_VIMP};

const NAME: &str = "VIbe Together";
const VERSION: &str = env!("CARGO_PKG_VERSION");
const AUTHOR: &str = "VIbe";

struct Plugin {
    host: usize,
    session: Arc<Mutex<Session>>,
    outbox: Arc<Mutex<Vec<Out>>>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    tick: ffi::Handle,
    sub: ffi::Handle,
    phone_sub: ffi::Handle,
    phone: Arc<Mutex<Phone>>,
    vimp_sub: ffi::Handle,
    vimp: Arc<Mutex<Vimp>>,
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

unsafe extern "C" fn on_phone(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(text) = payload.as_str() else { return };
        let (phone, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.phone.clone(), p.host as *const HostApi)
        };
        let reply = {
            let mut phone = phone.lock().unwrap();
            phone.handle(text).then(|| phone.state())
        };
        if let Some(state) = reply {
            emit(host, &Out { name: EV_PHONE_STATE, payload: state });
        }
    }));
}

unsafe extern "C" fn on_vimp(_user: *mut c_void, _name: StrView, payload: StrView) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let Some(text) = payload.as_str() else { return };
        let (vimp, outbox, host) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            (p.vimp.clone(), p.outbox.clone(), p.host as *const HostApi)
        };
        let out = vimp.lock().unwrap().handle(text, &outbox);
        for o in &out {
            emit(host, o);
        }
    }));
}

unsafe extern "C" fn on_tick(_user: *mut c_void, _dt: f64) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let (session, outbox, start, host, vimp) = {
            let guard = PLUGIN.lock().unwrap();
            let Some(p) = guard.as_ref() else { return };
            p.phone.lock().unwrap().tick();
            (p.session.clone(), p.outbox.clone(), p.start, p.host as *const HostApi, p.vimp.clone())
        };
        let client = vimp.lock().unwrap().tick();
        if let Some(o) = client {
            emit(host, &o);
        }
        // Emit with no lock held: a handler may send a command straight back.
        let pending: Vec<Out> = std::mem::take(&mut *outbox.lock().unwrap());
        for o in &pending {
            emit(host, o);
        }
        let poses = session.lock().unwrap().poses(now_us(start));
        if let Some(o) = poses {
            emit(host, &o);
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
        log(host, ffi::LOG_WARN, "VIbe Together: this VISE is too old (it needs the event bus, ABI 1.3). Update VISE.");
        return ffi::ERR_ABI_MISMATCH;
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let start = Instant::now();
        let session = Arc::new(Mutex::new(Session::new(start.elapsed().as_nanos() as u64 ^ (host as u64))));
        let outbox = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let (session, outbox, stop) = (session.clone(), outbox.clone(), stop.clone());
            std::thread::Builder::new()
                .name("vibe-together-net".into())
                .spawn(move || {
                    while !stop.load(Ordering::Relaxed) {
                        let mut out = Vec::new();
                        session.lock().unwrap().poll(now_us(start), &mut out);
                        if !out.is_empty() {
                            outbox.lock().unwrap().extend(out);
                        }
                        std::thread::sleep(Duration::from_millis(5));
                    }
                })
                .ok()
        };
        let mut sub = ffi::Handle::default();
        let mut phone_sub = ffi::Handle::default();
        let mut vimp_sub = ffi::Handle::default();
        let mut tick = ffi::Handle::default();
        let s = (h.subscribe_event.unwrap())(h.ctx, StrView::of(EV_CMD), on_event, std::ptr::null_mut(), &mut sub);
        let _ = (h.subscribe_event.unwrap())(h.ctx, StrView::of(EV_PHONE), on_phone, std::ptr::null_mut(), &mut phone_sub);
        let _ = (h.subscribe_event.unwrap())(h.ctx, StrView::of(EV_VIMP), on_vimp, std::ptr::null_mut(), &mut vimp_sub);
        let phone = Arc::new(Mutex::new(Phone::new()));
        let vimp = Arc::new(Mutex::new(Vimp::new()));
        let t = (h.register_tick.unwrap())(h.ctx, on_tick, std::ptr::null_mut(), &mut tick);
        *PLUGIN.lock().unwrap() =
            Some(Plugin { host: host as usize, session, outbox, stop, thread, tick, sub, phone_sub, phone, vimp_sub, vimp, start });
        (s, t)
    }));
    match result {
        Ok((ffi::OK, ffi::OK)) => {
            log(host, ffi::LOG_INFO, &format!("VIbe Together {VERSION} ready"));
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
        p.phone.lock().unwrap().stop();
        if !host.is_null() {
            let h = &*host;
            if let Some(f) = h.unregister_tick {
                f(h.ctx, p.tick);
            }
            if let Some(f) = h.unsubscribe_event {
                f(h.ctx, p.sub);
                f(h.ctx, p.phone_sub);
                f(h.ctx, p.vimp_sub);
            }
        }
    }));
}
