//! The phone in the player's hand: hands VIbe the app's picture, when this
//! VIbe can draw on the phone (its `VIbe_phone_*` functions).

use serde::Deserialize;
use serde_json::{json, Value};

use crate::{screen, win};

pub const EV_PHONE: &str = "vibe_together:phone";
pub const EV_PHONE_STATE: &str = "vibe_together:phone_state";
/// The picture stays this long after the script last asked for it.
const HOLD_MS: u32 = 500;

#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Ask {
    Ask,
    Show { screen: screen::Screen },
    Keep,
    Hide,
}

struct Vibe {
    give: unsafe extern "C" fn(*const u8, usize) -> u64,
    hold: unsafe extern "C" fn(u32),
    painted: unsafe extern "C" fn() -> u64,
}

pub struct Phone {
    vibe: Option<Vibe>,
    scroll: usize,
}

impl Phone {
    pub fn new() -> Self {
        // SAFETY: the types are VIbe's own (its apps/VIbe/src/phone.rs).
        let vibe = win::module(None).and_then(|m| unsafe {
            Some(Vibe { give: m.find("VIbe_phone_give\0")?, hold: m.find("VIbe_phone_hold\0")?, painted: m.find("VIbe_phone_painted\0")? })
        });
        Self { vibe, scroll: 0 }
    }

    /// The answer for the script, if the ask has one.
    pub fn ask(&mut self, ask: Ask) -> Option<Value> {
        let Some(v) = &self.vibe else {
            return matches!(ask, Ask::Ask).then(|| json!({ "available": false }));
        };
        // SAFETY: VIbe's functions, with a picture of the size they take.
        unsafe {
            match ask {
                Ask::Ask => return Some(json!({ "available": true, "painted": (v.painted)() })),
                Ask::Show { screen } => {
                    let picture = screen::draw(&screen, &mut self.scroll);
                    (v.give)(picture.as_ptr(), picture.len());
                }
                Ask::Keep => (v.hold)(HOLD_MS),
                Ask::Hide => (v.hold)(0),
            }
        }
        None
    }
}
