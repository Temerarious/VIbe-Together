//! Running on ViceHook instead of VISE. ViceHook starts VISE plugins and
//! scripts itself, so the rest of this plugin is the same on both. Two things
//! differ: ViceHook has no `VISE::_CREATE_PED` for the script, so the other
//! players' copies are made here, with ViceHook's own `spawnPed`; and only one
//! of the two loaders may run this mod in a game that has both.

use std::collections::VecDeque;
use std::ffi::c_void;

use serde::Deserialize;

use crate::{ffi::HostApi, win};

pub const EV_SPAWN: &str = "vibe_together:spawn";
/// More than a full lobby asks for at once.
const MOST_WAITING: usize = 32;

#[repr(C, align(16))]
#[derive(Clone, Copy)]
struct Vector3 {
    x: f32,
    y: f32,
    z: f32,
    w: f32,
}

/// `BOOL spawnPed(uint64_t model, Vector3 pos, float heading, Ped* out)`: on the script thread; it waits a few frames.
type SpawnPed = unsafe extern "C" fn(u64, Vector3, f32, *mut [u64; 2]) -> i32;

/// A copy the script asks for. The script finds it by its place and model.
#[derive(Debug, Clone, Deserialize, PartialEq)]
pub struct Spawn {
    /// The model's 64-bit key, in hex: a script's numbers do not hold it whole.
    model: String,
    x: f32,
    y: f32,
    z: f32,
    h: f32,
}

impl Spawn {
    fn key(&self) -> Option<u64> {
        let hex = self.model.trim_start_matches("0x").trim_start_matches("0X");
        u64::from_str_radix(hex, 16).ok().filter(|k| *k != 0)
    }
    fn valid(&self) -> bool {
        self.key().is_some() && [self.x, self.y, self.z, self.h].iter().all(|n| n.is_finite())
    }
}

/// `None` when VISE runs this plugin.
pub struct ViceHook {
    spawn_ped: SpawnPed,
    waiting: VecDeque<Spawn>,
}

impl ViceHook {
    /// # Safety
    /// `host` is the table this plugin was started with.
    pub unsafe fn of(host: &HostApi) -> Option<Self> {
        // The module the table's own functions are in: a game may have both loaders,
        // and VISE brings a ViceHook.dll of its own.
        let owner = win::module_of(host.log? as *const c_void)?;
        Some(Self { spawn_ped: owner.find("spawnPed\0")?, waiting: VecDeque::new() })
    }

    pub fn ask(&mut self, s: Spawn) {
        if s.valid() && self.waiting.len() < MOST_WAITING {
            self.waiting.push_back(s);
        }
    }

    /// The next copy to make. Call what it gives with no lock held.
    pub fn next(&mut self) -> Option<impl FnOnce() -> bool> {
        let s = self.waiting.pop_front()?;
        let (make, key) = (self.spawn_ped, s.key()?);
        Some(move || {
            let mut ped = [0u64; 2];
            // SAFETY: ViceHook's own function, on its script thread (a plugin's tick).
            unsafe { make(key, Vector3 { x: s.x, y: s.y, z: s.z, w: 0.0 }, s.h, &mut ped) != 0 }
        })
    }
}

/// Says that this loader runs the mod in this game. `None`: the other one does.
pub fn claim(on_vicehook: bool) -> Option<win::Named> {
    let name = |v: bool| format!("Local\\vibe-together-{}-{}", std::process::id(), if v { "vicehook" } else { "vise" });
    let mine = win::Named::new(&name(on_vicehook));
    (!win::Named::exists(&name(!on_vicehook))).then_some(mine)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    static MADE: Mutex<Vec<(u64, [f32; 4])>> = Mutex::new(Vec::new());
    unsafe extern "C" fn fake(model: u64, pos: Vector3, h: f32, out: *mut [u64; 2]) -> i32 {
        MADE.lock().unwrap().push((model, [pos.x, pos.y, pos.z, h]));
        *out = [1, 2];
        1
    }
    fn spawn(text: &str) -> Spawn {
        serde_json::from_str(text).unwrap()
    }

    #[test]
    fn copies_are_made_in_order_and_bad_asks_are_dropped() {
        let mut v = ViceHook { spawn_ped: fake, waiting: VecDeque::new() };
        v.ask(spawn(r#"{"model":"0xD0E1F2A3B4C5D6E7","x":1.5,"y":-2,"z":3,"h":0.5}"#));
        v.ask(spawn(r#"{"model":"no","x":1,"y":2,"z":3,"h":0}"#));
        v.ask(spawn(r#"{"model":"0x0","x":1,"y":2,"z":3,"h":0}"#));
        v.ask(spawn(r#"{"model":"0000000000000009","x":4,"y":5,"z":6,"h":0}"#));
        assert!(v.next().unwrap()() && v.next().unwrap()() && v.next().is_none());
        assert_eq!(*MADE.lock().unwrap(), [(0xD0E1_F2A3_B4C5_D6E7, [1.5, -2.0, 3.0, 0.5]), (9, [4.0, 5.0, 6.0, 0.0])]);
    }

    #[test]
    fn one_loader_runs_the_mod() {
        let vise = claim(false).expect("the first");
        assert!(claim(true).is_none(), "the other loader stands down");
        assert!(claim(false).is_some(), "a reload by the same loader does not");
        drop(vise);
        assert!(claim(true).is_some());
    }
}
