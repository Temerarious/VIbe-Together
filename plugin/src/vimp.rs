//! The VI:MP client in this game, built with VIbe Together's way in
//! (`vimp/vimp_vibe.inc`): joins and leaves its servers while you play.

use std::ffi::{c_char, CString};

use serde_json::{json, Value};

use crate::win;

struct Client {
    connect: unsafe extern "C" fn(*const c_char, *const c_char, *const c_char) -> i32,
    leave: unsafe extern "C" fn() -> i32,
    status: unsafe extern "C" fn(*mut u8, i32) -> i32,
}

/// Looked up each time: VI:MP may load after this plugin.
fn client() -> Result<Client, &'static str> {
    let m = win::module(Some("vimp.asi")).ok_or("missing")?;
    // SAFETY: the types are vimp_vibe.inc's own, version 1.
    unsafe {
        let api: unsafe extern "C" fn() -> i32 = m.find("vimp_vibe_api\0").ok_or("old")?;
        if api() != 1 {
            return Err("old");
        }
        (|| Some(Client { connect: m.find("vimp_vibe_connect\0")?, leave: m.find("vimp_vibe_leave\0")?, status: m.find("vimp_vibe_status\0")? }))()
            .ok_or("old")
    }
}

/// "ready", "missing" or "old" (VI:MP's own build), and what the client says.
pub fn state() -> (&'static str, Value) {
    let c = match client() {
        Ok(c) => c,
        Err(why) => return (why, Value::Null),
    };
    let mut text = vec![0u8; 2048];
    // SAFETY: a buffer with its length; the client writes only when it fits.
    let need = unsafe { (c.status)(text.as_mut_ptr(), text.len() as i32) };
    let len = usize::try_from(need - 1).unwrap_or(0).min(text.len());
    ("ready", if need as usize > text.len() { json!({}) } else { serde_json::from_slice(&text[..len]).unwrap_or(json!({})) })
}

pub fn connect(server: &str, password: &str, name: &str) -> Result<(), String> {
    let c = client().map_err(|why| {
        match why {
            "missing" => "VI:MP is not in this game. Install VI:MP for VIbe Together first.",
            _ => "This VI:MP cannot join from the phone. Install VI:MP for VIbe Together.",
        }
        .to_owned()
    })?;
    let text = |s: &str| CString::new(s).map_err(|_| "That cannot be sent to VI:MP".to_owned());
    let (server, password, name) = (text(server)?, text(password)?, text(name)?);
    // SAFETY: 0-terminated strings; the client copies them.
    match unsafe { (c.connect)(server.as_ptr(), password.as_ptr(), name.as_ptr()) } {
        0 => Ok(()),
        _ => Err("VI:MP did not take the request".into()),
    }
}

pub fn leave() -> Result<(), String> {
    let c = client().map_err(|_| "VI:MP is not in this game".to_owned())?;
    // SAFETY: no arguments.
    unsafe { (c.leave)() };
    Ok(())
}
