//! The Windows clipboard, as text, for join codes.

use crate::session::Clipboard;

pub struct System;

#[cfg(windows)]
mod win {
    use std::ffi::c_void;
    pub const CF_UNICODETEXT: u32 = 13;
    pub const GMEM_MOVEABLE: u32 = 2;
    #[link(name = "user32")]
    extern "system" {
        pub fn OpenClipboard(owner: *mut c_void) -> i32;
        pub fn CloseClipboard() -> i32;
        pub fn EmptyClipboard() -> i32;
        pub fn GetClipboardData(format: u32) -> *mut c_void;
        pub fn SetClipboardData(format: u32, mem: *mut c_void) -> *mut c_void;
    }
    #[link(name = "kernel32")]
    extern "system" {
        pub fn GlobalAlloc(flags: u32, bytes: usize) -> *mut c_void;
        pub fn GlobalFree(mem: *mut c_void) -> *mut c_void;
        pub fn GlobalLock(mem: *mut c_void) -> *mut c_void;
        pub fn GlobalUnlock(mem: *mut c_void) -> i32;
        pub fn GlobalSize(mem: *mut c_void) -> usize;
    }
}

#[cfg(windows)]
impl Clipboard for System {
    fn get(&mut self) -> Option<String> {
        use win::*;
        // SAFETY: the clipboard is opened and closed here; the locked block
        // is read within its GlobalSize and unlocked before closing.
        unsafe {
            if OpenClipboard(std::ptr::null_mut()) == 0 {
                return None;
            }
            let mut text = None;
            let mem = GetClipboardData(CF_UNICODETEXT);
            if !mem.is_null() {
                let ptr = GlobalLock(mem) as *const u16;
                if !ptr.is_null() {
                    let max = (GlobalSize(mem) / 2).min(256);
                    let units = std::slice::from_raw_parts(ptr, max);
                    let end = units.iter().position(|u| *u == 0).unwrap_or(max);
                    text = String::from_utf16(&units[..end]).ok();
                    GlobalUnlock(mem);
                }
            }
            CloseClipboard();
            text
        }
    }

    fn set(&mut self, text: &str) -> bool {
        use win::*;
        let wide: Vec<u16> = text.encode_utf16().chain([0]).collect();
        // SAFETY: the block is allocated with room for `wide`, written while
        // locked, and owned by the clipboard once SetClipboardData succeeds.
        unsafe {
            let mem = GlobalAlloc(GMEM_MOVEABLE, wide.len() * 2);
            if mem.is_null() {
                return false;
            }
            let ptr = GlobalLock(mem) as *mut u16;
            if ptr.is_null() {
                GlobalFree(mem);
                return false;
            }
            std::ptr::copy_nonoverlapping(wide.as_ptr(), ptr, wide.len());
            GlobalUnlock(mem);
            if OpenClipboard(std::ptr::null_mut()) == 0 {
                GlobalFree(mem);
                return false;
            }
            EmptyClipboard();
            let ok = !SetClipboardData(CF_UNICODETEXT, mem).is_null();
            if !ok {
                GlobalFree(mem);
            }
            CloseClipboard();
            ok
        }
    }
}

#[cfg(not(windows))]
impl Clipboard for System {
    fn get(&mut self) -> Option<String> {
        None
    }
    fn set(&mut self, _: &str) -> bool {
        false
    }
}
