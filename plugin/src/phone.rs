//! The app on the phone in the player's hand: the script says what is on
//! the screen (`vibe_together:phone`), this draws it (`crate::screen`) and
//! hands the picture to VIbe, which puts it on the phone's screen and keeps
//! the phone's buttons from the title while it shows. VIbe's three
//! functions are found in the executable (`VIbe_phone_*`); without them
//! (an older VIbe) the script draws its app beside the phone as before.

use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::json;

use crate::screen::{Painter, Screen};

/// The event the script sends, and the one this answers with.
pub const EV_PHONE: &str = "vibe_together:phone";
pub const EV_PHONE_STATE: &str = "vibe_together:phone_state";

/// How long the picture stays after the script last kept it: the script
/// keeps it every frame, so a stopped script lets go of the phone quickly.
const KEEP: Duration = Duration::from_millis(400);
/// What each hold asks of VIbe (renewed every frame while kept).
const HOLD_MS: u32 = 500;

#[cfg_attr(not(windows), allow(dead_code))]
type Give = unsafe extern "C" fn(*const u8, usize) -> u64;
type Hold = unsafe extern "C" fn(u32);
type Painted = unsafe extern "C" fn() -> u64;
type ViewAsk = unsafe extern "C" fn(f32, f32, f32, f32, u32);
type ViewRead = unsafe extern "C" fn(*mut u8, usize, *mut u32) -> u64;

struct Exports {
    give: Give,
    hold: Hold,
    painted: Painted,
    /// A part of the game's picture (VIbe 1.0.4 on).
    view: Option<(ViewAsk, ViewRead)>,
}

#[cfg(windows)]
fn exports() -> Option<Exports> {
    use std::ffi::c_void;
    unsafe extern "system" {
        fn GetModuleHandleW(name: *const u16) -> *mut c_void;
        fn GetProcAddress(module: *mut c_void, name: *const u8) -> *mut c_void;
    }
    // SAFETY: the executable's own module, and names ending in NUL.
    unsafe {
        let exe = GetModuleHandleW(std::ptr::null());
        if exe.is_null() {
            return None;
        }
        let find = |name: &[u8]| {
            let f = GetProcAddress(exe, name.as_ptr());
            (!f.is_null()).then_some(f)
        };
        Some(Exports {
            give: std::mem::transmute::<*mut c_void, Give>(find(b"VIbe_phone_give\0")?),
            hold: std::mem::transmute::<*mut c_void, Hold>(find(b"VIbe_phone_hold\0")?),
            painted: std::mem::transmute::<*mut c_void, Painted>(find(b"VIbe_phone_painted\0")?),
            view: match (find(b"VIbe_phone_view_ask\0"), find(b"VIbe_phone_view_read\0")) {
                (Some(ask), Some(read)) => Some((
                    std::mem::transmute::<*mut c_void, ViewAsk>(ask),
                    std::mem::transmute::<*mut c_void, ViewRead>(read),
                )),
                _ => None,
            },
        })
    }
}

#[cfg(not(windows))]
fn exports() -> Option<Exports> {
    None
}

/// What the script sends.
#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Ask {
    /// Draw this and show it.
    Show { screen: Screen },
    /// Keep showing it (every frame while the app is open).
    Keep,
    /// Let go of the phone.
    Hide,
    /// Say whether the phone screen can be used.
    Ask,
    /// Show this part of the game's picture (0 to 1) in the screen's window.
    View { x: f32, y: f32, w: f32, h: f32 },
}

/// The largest part of the picture read (a side).
const VIEW_MAX: usize = 1024;

pub struct Phone {
    exports: Option<Exports>,
    painter: Option<Painter>,
    kept: Option<Instant>,
    holding: bool,
    /// The last part of the picture shown, by its number, and room for it.
    view_serial: u64,
    view: Vec<u8>,
}

impl Phone {
    pub fn new() -> Self {
        Phone { exports: exports(), painter: None, kept: None, holding: false, view_serial: 0, view: Vec::new() }
    }

    /// Whether VIbe can put the app on the phone.
    pub fn available(&self) -> bool {
        self.exports.is_some()
    }

    /// The state the script is told.
    pub fn state(&self) -> serde_json::Value {
        let painted = self.exports.as_ref().map_or(0, |e| {
            // SAFETY: VIbe's export, no arguments.
            unsafe { (e.painted)() }
        });
        let view = self.exports.as_ref().is_some_and(|e| e.view.is_some());
        json!({ "available": self.available(), "painted": painted, "view": view })
    }

    /// A message from the script; true when it asked for the state.
    pub fn handle(&mut self, payload: &str) -> bool {
        let Ok(ask) = serde_json::from_str::<Ask>(payload) else { return false };
        match ask {
            Ask::Show { screen } => {
                let Some(e) = &self.exports else { return false };
                let painter = self.painter.get_or_insert_with(Painter::new);
                painter.paint(&screen);
                if painter.has_window() && e.view.is_none() {
                    painter.window_note("Update VIbe to see the look here");
                }
                // The window's part of the picture again (it is redrawn
                // when the next part comes).
                self.view_serial = 0;
                let pixels = painter.pixels();
                // SAFETY: VIbe's export; it copies the picture.
                unsafe { (e.give)(pixels.as_ptr(), pixels.len()) };
                self.kept = Some(Instant::now());
                false
            }
            Ask::View { x, y, w, h } => {
                if let Some((ask, _)) = self.exports.as_ref().and_then(|e| e.view) {
                    // SAFETY: VIbe's export.
                    unsafe { ask(x, y, w, h, 500) };
                }
                false
            }
            Ask::Keep => {
                self.kept = Some(Instant::now());
                false
            }
            Ask::Hide => {
                self.kept = None;
                false
            }
            Ask::Ask => true,
        }
    }

    /// Every frame: holds the picture while the script keeps it.
    pub fn tick(&mut self) {
        let Some(e) = &self.exports else { return };
        let keep = self.kept.is_some_and(|at| at.elapsed() < KEEP);
        let view_read = e.view.map(|(_, read)| read);
        if let (true, Some(read), Some(painter)) = (keep, view_read, self.painter.as_mut()) {
            if !painter.has_window() {
                return self.hold_tick(keep);
            }
            self.view.resize(VIEW_MAX * VIEW_MAX * 4, 0);
            let mut size = [0u32; 2];
            // SAFETY: VIbe's export; the buffer and size are ours.
            let serial = unsafe { read(self.view.as_mut_ptr(), self.view.len(), size.as_mut_ptr()) };
            let (w, h) = (size[0] as usize, size[1] as usize);
            if serial != 0 && serial != self.view_serial && w * h * 4 <= self.view.len() {
                self.view_serial = serial;
                let pixels = painter.show_in_window(&self.view, w, h);
                // SAFETY: as above.
                unsafe { (e.give)(pixels.as_ptr(), pixels.len()) };
            }
        }
        self.hold_tick(keep);
    }

    fn hold_tick(&mut self, keep: bool) {
        let Some(e) = &self.exports else { return };
        if keep {
            // SAFETY: VIbe's export.
            unsafe { (e.hold)(HOLD_MS) };
            self.holding = true;
        } else if self.holding {
            // SAFETY: as above.
            unsafe { (e.hold)(0) };
            self.holding = false;
            self.kept = None;
        }
    }

    /// The plugin is going: let go of the phone.
    pub fn stop(&mut self) {
        if let (Some(e), true) = (&self.exports, self.holding) {
            // SAFETY: VIbe's export.
            unsafe { (e.hold)(0) };
        }
        self.holding = false;
    }
}

impl Default for Phone {
    fn default() -> Self {
        Self::new()
    }
}
