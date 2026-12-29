//! Runs a built plugin without the title.
//!
//!     vt-harness screen <plugin> <screen.json> <out.rgba>   the picture it draws for the phone (512 x 1024 RGBA8)
//!     vt-harness lobby <plugin> <plugin>                    one hosts, the other joins; both see each other
//!     vt-harness events <plugin> <seconds> <event> <json>   what it answers to one event

use std::{
    ffi::{c_void, CString},
    path::Path,
    sync::Mutex,
    time::{Duration, Instant},
};

use serde_json::{json, Value};
use vibe_together::ffi::{EventFn, Handle, HostApi, PluginInfo, StrView, TickFn};

static PICTURE: Mutex<Vec<u8>> = Mutex::new(Vec::new());
static GIVEN: Mutex<u64> = Mutex::new(0);

/// # Safety
/// `pixels` points at `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn VIbe_phone_give(pixels: *const u8, len: usize) -> u64 {
    if pixels.is_null() || len != 512 * 1024 * 4 {
        return 0;
    }
    *PICTURE.lock().unwrap() = std::slice::from_raw_parts(pixels, len).to_vec();
    let mut n = GIVEN.lock().unwrap();
    *n += 1;
    *n
}
#[no_mangle]
pub extern "C" fn VIbe_phone_hold(_ms: u32) {}
#[no_mangle]
pub extern "C" fn VIbe_phone_painted() -> u64 {
    *GIVEN.lock().unwrap()
}
#[no_mangle]
pub extern "C" fn VIbe_phone_view_ask(_x: f32, _y: f32, _w: f32, _h: f32, _ms: u32) {}
#[no_mangle]
pub extern "C" fn VIbe_phone_view_read(_out: *mut u8, _len: usize, _size: *mut u32) -> u64 {
    0
}

#[link(name = "kernel32")]
extern "system" {
    fn LoadLibraryW(name: *const u16) -> *mut c_void;
    fn GetProcAddress(module: *mut c_void, name: *const i8) -> *mut c_void;
}

/// What a plugin asked of the host.
#[derive(Default)]
struct Seen {
    ticks: Vec<(TickFn, usize)>,
    subs: Vec<(String, EventFn, usize)>,
    out: Vec<(String, Value)>,
}

struct Loaded {
    host: Box<HostApi>,
    seen: Box<Mutex<Seen>>,
    shutdown: unsafe extern "C" fn(*const HostApi),
}

unsafe fn seen<'a>(ctx: *mut c_void) -> &'a Mutex<Seen> {
    &*(ctx as *const Mutex<Seen>)
}
unsafe extern "C" fn h_log(_: *mut c_void, _level: i32, text: StrView) {
    eprintln!("  log: {}", text.as_str().unwrap_or("?"));
}
unsafe extern "C" fn h_tick(ctx: *mut c_void, f: TickFn, user: *mut c_void, out: *mut Handle) -> i32 {
    seen(ctx).lock().unwrap().ticks.push((f, user as usize));
    *out = Handle { id: 1, generation: 1 };
    0
}
unsafe extern "C" fn h_untick(_: *mut c_void, _: Handle) -> i32 {
    0
}
unsafe extern "C" fn h_sub(ctx: *mut c_void, name: StrView, f: EventFn, user: *mut c_void, out: *mut Handle) -> i32 {
    let mut s = seen(ctx).lock().unwrap();
    s.subs.push((name.as_str().unwrap_or("").to_owned(), f, user as usize));
    *out = Handle { id: 10 + s.subs.len() as u32, generation: 1 };
    0
}
unsafe extern "C" fn h_emit(ctx: *mut c_void, name: StrView, payload: StrView, _flags: u32) -> i32 {
    let text = payload.as_str().unwrap_or("null");
    let value = serde_json::from_str(text).expect("the plugin sent JSON");
    // VISE's own limit; a script would never see a longer one.
    assert!(text.len() <= 32 * 1024, "{} bytes in one event", text.len());
    seen(ctx).lock().unwrap().out.push((name.as_str().unwrap_or("").to_owned(), value));
    0
}

impl Loaded {
    fn new(path: &str) -> Self {
        let full = std::fs::canonicalize(Path::new(path)).expect("the plugin file");
        let wide: Vec<u16> = full.to_string_lossy().encode_utf16().chain([0]).collect();
        let seen = Box::new(Mutex::new(Seen::default()));
        let host = Box::new(HostApi {
            size: std::mem::size_of::<HostApi>() as u32,
            abi_major: 1,
            abi_minor: 3,
            ctx: &*seen as *const _ as *mut c_void,
            log: Some(h_log),
            register_tick: Some(h_tick),
            unregister_tick: Some(h_untick),
            query_capability: None,
            register_ui: None,
            unregister_ui: None,
            invoke_native: None,
            invoke_interface: None,
            resolve_native_name: None,
            is_menu_open: None,
            target_image: None,
            subscribe_event: Some(h_sub),
            unsubscribe_event: Some(h_untick),
            emit_event: Some(h_emit),
        });
        // SAFETY: a VISE plugin, called as VISE does.
        unsafe {
            let lib = LoadLibraryW(wide.as_ptr());
            assert!(!lib.is_null(), "could not load {path}");
            let find = |name: &str| {
                let name = CString::new(name).unwrap();
                let p = GetProcAddress(lib, name.as_ptr().cast());
                assert!(!p.is_null(), "{path} is not a VISE plugin");
                p
            };
            let init: unsafe extern "C" fn(*const HostApi, *mut PluginInfo) -> i32 = std::mem::transmute(find("vise_plugin_init"));
            let shutdown = std::mem::transmute::<*mut c_void, unsafe extern "C" fn(*const HostApi)>(find("vise_plugin_shutdown"));
            let empty = StrView::of("");
            let mut info = PluginInfo { size: 0, abi_major: 0, abi_minor: 0, name: empty, version: empty, author: empty };
            assert_eq!(init(&*host, &mut info), 0, "{path} did not start");
            Self { host, seen, shutdown }
        }
    }

    fn send(&self, name: &str, payload: Value) {
        let subs: Vec<_> = self.seen.lock().unwrap().subs.iter().filter(|s| s.0 == name).map(|s| (s.1, s.2)).collect();
        let text = payload.to_string();
        for (f, user) in subs {
            // SAFETY: the plugin's own callback, with views alive for the call.
            unsafe { f(user as *mut c_void, StrView::of(name), StrView::of(&text)) };
        }
    }

    fn tick(&self) {
        let ticks: Vec<_> = self.seen.lock().unwrap().ticks.clone();
        for (f, user) in ticks {
            // SAFETY: as above.
            unsafe { f(user as *mut c_void, 0.016) };
        }
    }

    fn take(&self) -> Vec<(String, Value)> {
        std::mem::take(&mut self.seen.lock().unwrap().out)
    }
}

impl Drop for Loaded {
    fn drop(&mut self) {
        // SAFETY: once, with the table it was started with.
        unsafe { (self.shutdown)(&*self.host) };
    }
}

fn screen(plugin: &str, file: &str, out: &str) {
    let p = Loaded::new(plugin);
    let screen: Value = serde_json::from_str(&std::fs::read_to_string(file).unwrap()).unwrap();
    p.send("vibe_together:phone", json!({ "op": "show", "screen": screen }));
    for _ in 0..40 {
        p.tick();
        std::thread::sleep(Duration::from_millis(10));
    }
    let picture = PICTURE.lock().unwrap().clone();
    assert!(!picture.is_empty(), "no picture was drawn");
    std::fs::write(out, picture).unwrap();
    println!("drawn; answers: {:?}", p.take());
}

fn lobby(host: &str, player: &str) {
    const CMD: &str = "vibe_together:cmd";
    let (a, b) = (Loaded::new(host), Loaded::new(player));
    a.send(CMD, json!({ "op": "set_name", "name": "Ana" }));
    b.send(CMD, json!({ "op": "set_name", "name": "Bo" }));
    a.send(CMD, json!({ "op": "host", "lobby": "Beach", "max": 4, "visible": false }));
    let (mut joined, mut pose, mut look, mut sent) = (false, [false; 2], [false; 2], false);
    let end = Instant::now() + Duration::from_secs(8);
    while Instant::now() < end && !(joined && pose == [true; 2] && look == [true; 2]) {
        for (i, p) in [&a, &b].into_iter().enumerate() {
            p.tick();
            for (name, v) in p.take() {
                if let ("vibe_together:state", Some(code), false) = (name.as_str(), v["code"].as_str(), sent) {
                    b.send(CMD, json!({ "op": "join", "code": code }));
                    sent = true;
                }
                joined |= i == 1 && v["mode"] == "joined";
                pose[i] |= name == "vibe_together:poses" && v["list"][0]["x"] == json!(if i == 0 { 20.0 } else { 10.0 });
                look[i] |= name == "vibe_together:look" && v["model"] == json!(format!("0x{:016X}", 0x42 + (1 - i)));
            }
            p.send(CMD, json!({ "op": "me", "x": 10 + 10 * i, "y": 0, "z": 0, "h": 90 }));
            p.send(CMD, json!({ "op": "look", "model": format!("0x{:016X}", 0x42 + i), "items": [] }));
        }
        std::thread::sleep(Duration::from_millis(16));
    }
    println!("joined {joined}, positions seen {pose:?}, looks seen {look:?}");
    assert!(joined && pose == [true; 2] && look == [true; 2], "they did not see each other");
}

fn events(plugin: &str, seconds: f32, name: &str, payload: &str) {
    let p = Loaded::new(plugin);
    p.send(name, serde_json::from_str(payload).expect("JSON"));
    let end = Instant::now() + Duration::from_secs_f32(seconds);
    while Instant::now() < end {
        p.tick();
        for (name, v) in p.take() {
            println!("{name} {v}");
        }
        std::thread::sleep(Duration::from_millis(16));
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["screen", plugin, file, out] => screen(plugin, file, out),
        ["lobby", host, player] => lobby(host, player),
        ["events", plugin, seconds, name, payload] => events(plugin, seconds.parse().expect("seconds"), name, payload),
        _ => eprintln!("see the top of main.rs"),
    }
}
