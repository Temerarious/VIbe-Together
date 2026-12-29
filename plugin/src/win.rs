//! The few Windows calls the plugin makes besides the clipboard: finding a
//! function in a loaded program or mod, this plugin's folder, and opening a link.

use std::{ffi::c_void, path::PathBuf};

#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleW(name: *const u16) -> *mut c_void;
    fn GetModuleHandleExW(flags: u32, address: *const u16, module: *mut *mut c_void) -> i32;
    fn GetModuleFileNameW(module: *mut c_void, name: *mut u16, len: u32) -> u32;
    fn GetProcAddress(module: *mut c_void, name: *const u8) -> *mut c_void;
    fn CreateMutexW(security: *const c_void, own: i32, name: *const u16) -> *mut c_void;
    fn OpenMutexW(access: u32, inherit: i32, name: *const u16) -> *mut c_void;
    fn CloseHandle(handle: *mut c_void) -> i32;
}
#[link(name = "advapi32")]
extern "system" {
    fn RegGetValueW(key: isize, sub: *const u16, value: *const u16, flags: u32, kind: *mut u32, data: *mut c_void, len: *mut u32) -> i32;
}
#[link(name = "shell32")]
extern "system" {
    fn ShellExecuteW(window: *mut c_void, verb: *const u16, file: *const u16, args: *const u16, dir: *const u16, show: i32) -> isize;
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// A loaded module; `None` is the program itself.
#[derive(Clone, Copy)]
pub struct Module(*mut c_void);

pub fn module(name: Option<&str>) -> Option<Module> {
    let name = name.map(wide);
    // SAFETY: a null or 0-terminated name.
    let m = unsafe { GetModuleHandleW(name.as_ref().map_or(std::ptr::null(), |n| n.as_ptr())) };
    (!m.is_null()).then_some(Module(m))
}

impl Module {
    /// # Safety
    /// `F` is the function's own type; `name` ends in a 0.
    pub unsafe fn find<F: Copy>(self, name: &str) -> Option<F> {
        assert!(name.ends_with('\0') && size_of::<F>() == size_of::<usize>());
        let p = GetProcAddress(self.0, name.as_ptr());
        (!p.is_null()).then(|| std::mem::transmute_copy(&p))
    }
}

/// The loaded module that `address` is in.
pub fn module_of(address: *const c_void) -> Option<Module> {
    const FROM_ADDRESS_NO_REF: u32 = 4 | 2;
    let mut module = std::ptr::null_mut();
    // SAFETY: only looks the address up.
    let found = unsafe { GetModuleHandleExW(FROM_ADDRESS_NO_REF, address as *const u16, &mut module) };
    (found != 0 && !module.is_null()).then_some(Module(module))
}

/// A name this program holds until it is dropped.
pub struct Named(*mut c_void);
// SAFETY: a handle, only closed.
unsafe impl Send for Named {}
impl Named {
    pub fn new(name: &str) -> Self {
        // SAFETY: a 0-terminated name.
        Self(unsafe { CreateMutexW(std::ptr::null(), 0, wide(name).as_ptr()) })
    }
    pub fn exists(name: &str) -> bool {
        const SYNCHRONIZE: u32 = 0x0010_0000;
        // SAFETY: a 0-terminated name; the handle is closed again.
        unsafe {
            let h = OpenMutexW(SYNCHRONIZE, 0, wide(name).as_ptr());
            !h.is_null() && CloseHandle(h) != 0
        }
    }
}
impl Drop for Named {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: this handle's only close.
            unsafe { CloseHandle(self.0) };
        }
    }
}

/// The folder this plugin was loaded from.
pub fn plugin_folder() -> Option<PathBuf> {
    const FROM_ADDRESS_NO_REF: u32 = 4 | 2;
    let mut module = std::ptr::null_mut();
    let mut name = vec![0u16; 4096];
    // SAFETY: an address inside this plugin, and a buffer with its length.
    let len = unsafe {
        if GetModuleHandleExW(FROM_ADDRESS_NO_REF, plugin_folder as *const () as *const u16, &mut module) == 0 {
            return None;
        }
        GetModuleFileNameW(module, name.as_mut_ptr(), name.len() as u32) as usize
    };
    if len == 0 || len >= name.len() {
        return None;
    }
    PathBuf::from(String::from_utf16(&name[..len]).ok()?).parent().map(PathBuf::from)
}

/// A program is registered for `scheme:` links (its class has a "URL Protocol").
pub fn opens(scheme: &str) -> bool {
    const CLASSES_ROOT: isize = 0x8000_0000_u32 as i32 as isize;
    const ANY_TYPE: u32 = 0xFFFF;
    let (class, value) = (wide(scheme), wide("URL Protocol"));
    // SAFETY: 0-terminated strings, and nothing asked back.
    unsafe {
        RegGetValueW(CLASSES_ROOT, class.as_ptr(), value.as_ptr(), ANY_TYPE, std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) == 0
    }
}

/// Opens a link with the program registered for it. Only call with a link
/// this plugin has checked.
pub fn open_link(link: &str) -> bool {
    let (verb, link) = (wide("open"), wide(link));
    // SAFETY: 0-terminated strings that outlive the call.
    unsafe { ShellExecuteW(std::ptr::null_mut(), verb.as_ptr(), link.as_ptr(), std::ptr::null(), std::ptr::null(), 1) > 32 }
}
