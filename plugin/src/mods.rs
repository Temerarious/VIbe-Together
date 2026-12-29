//! Your other mods, before a VI:MP server is joined: which ones the server
//! would not take, turning mods off for the visit, and putting them back.
//!
//! A VI:MP server looks at the program files (.asi, .dll, .exe) in the game's
//! `mods` folder and one folder down, and takes only VI:MP's own and those in
//! its `allowedFiles` (names or SHA-256 hashes, in its /info.json). Plugins in
//! VISE's own folder and scripts are not looked at, but can still get in the
//! way of a server's scripts, so those are offered too.
//!
//! Turning a mod off moves its file, and `mods-off.json` remembers from where.
//! Nothing is ever deleted or written over.

use std::io::Read;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

/// What the loader, this mod and VI:MP themselves need: never offered.
const OURS: [&str; 10] = [
    "vibe-together", "vibe_together", "modmee", "vimp", "vicehook.dll", "viceluau", "xinput1_4.dll", "vise-luau", "vise-vfs", "vise-textures",
];

/// What a server says of itself, as far as it matters here.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Info {
    pub min_client: String,
    /// Lower case: file names and hashes.
    pub allowed: Vec<String>,
    /// The server's own mods; the client gets them by itself.
    pub resources: usize,
}

pub fn parse_info(text: &str) -> Option<Info> {
    let v: Value = serde_json::from_str(text).ok()?;
    let v = v.as_object()?;
    let list = |k: &str| v.get(k).and_then(Value::as_array).cloned().unwrap_or_default();
    Some(Info {
        min_client: v.get("minClient").and_then(Value::as_str).filter(|m| version(m).is_some()).unwrap_or("").to_owned(),
        allowed: list("allowedFiles").iter().take(512).filter_map(Value::as_str).map(str::to_lowercase).collect(),
        resources: list("resources").len(),
    })
}

/// "0.4.0-beta.2" in an order: a beta comes before its release.
pub fn version(text: &str) -> Option<([u32; 3], u32)> {
    let (core, beta) = text.split_once('-').map_or((text, None), |(c, b)| (c, Some(b)));
    let mut n = core.split('.').map(|p| p.parse::<u32>().ok());
    let core = [n.next()??, n.next()??, n.next()??];
    if n.next().is_some() {
        return None;
    }
    let beta = beta.map_or(u32::MAX, |b| b.rsplit('.').next().and_then(|n| n.parse().ok()).unwrap_or(0));
    Some((core, beta))
}

/// A mod file that is on.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Mod {
    /// From the game folder, with `/`: "mods/menu.asi".
    pub file: String,
    pub name: String,
    /// The server would not take it.
    pub refused: bool,
}

fn has_ext(name: &str, exts: &[&str]) -> bool {
    Path::new(name).extension().and_then(|e| e.to_str()).is_some_and(|e| exts.iter().any(|x| e.eq_ignore_ascii_case(x)))
}

fn sha256(file: &Path) -> Option<String> {
    let mut f = std::fs::File::open(file).ok()?;
    let (mut hash, mut buf) = (Sha256::new(), vec![0u8; 1 << 16]);
    loop {
        match f.read(&mut buf).ok()? {
            0 => return Some(hash.finalize().iter().map(|b| format!("{b:02x}")).collect()),
            n => hash.update(&buf[..n]),
        }
    }
}

/// Files directly in `dir`, by name (folders if `folders`).
fn entries(dir: &Path, folders: bool) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| if folders { t.is_dir() } else { t.is_file() }))
        .filter_map(|e| e.file_name().into_string().ok())
        .collect();
    names.sort_by_key(|n| n.to_lowercase());
    names
}

/// The mods that are on in the game folder `root`, those the server would refuse first.
pub fn scan(root: &Path, allowed: &[String]) -> Vec<Mod> {
    let mut found = Vec::new();
    let mut look = |folder: &str, exts: &[&str], checked: bool| {
        for name in entries(&root.join(folder), false) {
            let low = name.to_lowercase();
            if !has_ext(&name, exts) || OURS.iter().any(|o| low.starts_with(o)) {
                continue;
            }
            let file = format!("{folder}/{name}");
            let refused = checked
                && !allowed.contains(&low)
                && !(allowed.iter().any(|a| a.len() == 64) && sha256(&root.join(&file)).is_some_and(|h| allowed.contains(&h)));
            found.push(Mod { file, name, refused });
        }
    };
    const PROGRAMS: [&str; 3] = ["asi", "dll", "exe"];
    look("mods", &PROGRAMS, true);
    for folder in entries(&root.join("mods"), true) {
        look(&format!("mods/{folder}"), &PROGRAMS, true);
    }
    look("plugins", &["asi"], false);
    look("scripts", &["luau"], false);
    look("mods/scripts", &["luau"], false); // ViceHook's
    found.sort_by_key(|m| !m.refused);
    found
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
struct Off {
    /// Both from the game folder.
    from: String,
    to: String,
}

/// This mod's own folder: beside its plugin, in VISE's `plugins` or ViceHook's `mods`.
fn home(root: &Path) -> &'static str {
    match root.join("plugins/vibe-together.asi").is_file() {
        true => "plugins/vibe-together",
        false => "mods/vibe-together",
    }
}

fn note_file(root: &Path) -> PathBuf {
    root.join(home(root)).join("mods-off.json")
}

fn read_off(root: &Path) -> Vec<Off> {
    std::fs::read_to_string(note_file(root)).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

fn write_off(root: &Path, off: &[Off]) -> bool {
    let (file, new) = (note_file(root), note_file(root).with_extension("new"));
    let _ = std::fs::create_dir_all(file.parent().unwrap());
    std::fs::write(&new, serde_json::to_string_pretty(off).unwrap_or_default()).is_ok() && std::fs::rename(&new, &file).is_ok()
}

/// How many mods are off because of [`turn_off`].
pub fn count_off(root: &Path) -> usize {
    read_off(root).len()
}

/// Moves without writing over anything.
fn put(from: &Path, to: &Path) -> bool {
    let _ = to.parent().map(std::fs::create_dir_all);
    !to.exists() && std::fs::rename(from, to).is_ok()
}

/// Turns these off (as [`scan`] names them): how many were, and those that could not be.
pub fn turn_off(root: &Path, files: &[String]) -> (usize, Vec<String>) {
    let on = scan(root, &[]);
    let (mut off, mut done, mut failed) = (read_off(root), 0, Vec::new());
    for file in files {
        // Only what the scan finds: a name from anywhere else cannot move a file.
        let Some(m) = on.iter().find(|m| m.file == *file) else { continue };
        // VISE's own way of turning off, which the launcher shows too; `mods` has none.
        let to = match file.split_once('/') {
            Some((folder @ ("plugins" | "scripts"), name)) => format!("{folder}/.disabled/{name}"),
            _ => format!("{}/off/{file}", home(root)),
        };
        off.push(Off { from: file.clone(), to: to.clone() });
        // Noted first: if the game stops here, it is still known where the file belongs.
        if write_off(root, &off) && put(&root.join(file), &root.join(&to)) {
            done += 1;
        } else {
            off.pop();
            write_off(root, &off);
            failed.push(m.name.clone());
        }
    }
    (done, failed)
}

/// Puts back what [`turn_off`] moved: how many, and those that stay off
/// because something else has their place now.
pub fn turn_on(root: &Path) -> (usize, Vec<String>) {
    let (mut done, mut kept, mut failed) = (0, Vec::new(), Vec::new());
    for o in read_off(root) {
        let (from, to) = (root.join(&o.from), root.join(&o.to));
        if !to.exists() {
            continue; // put back or removed by hand
        }
        if put(&to, &from) {
            done += 1;
        } else {
            failed.push(o.from.rsplit('/').next().unwrap_or_default().to_owned());
            kept.push(o);
        }
    }
    write_off(root, &kept);
    (done, failed)
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// A made-up game folder, gone when dropped.
    pub struct Game(pub PathBuf);
    impl Game {
        pub fn new(name: &str) -> Self {
            let root = std::env::temp_dir().join(format!("vibe-together-test-{}-{name}", std::process::id()));
            let game = Self(root);
            for f in [
                "mods/Menu.asi", "mods/pack/extra.dll", "mods/pack/deep/far.dll", "mods/textures/a.png", "mods/vimp.asi",
                "mods/ViceHook.dll", "plugins/vise-luau.asi", "plugins/vibe-together.asi", "plugins/map.asi",
                "plugins/.disabled/old.asi", "scripts/vibe_together.luau", "scripts/cars.luau", "scripts/lib/x.luau",
            ] {
                let p = game.0.join(f);
                std::fs::create_dir_all(p.parent().unwrap()).unwrap();
                std::fs::write(p, f).unwrap();
            }
            game
        }
        pub fn has(&self, f: &str) -> bool {
            self.0.join(f).is_file()
        }
    }
    impl Drop for Game {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn files(mods: &[Mod], refused: bool) -> Vec<&str> {
        mods.iter().filter(|m| m.refused == refused).map(|m| m.file.as_str()).collect()
    }

    #[test]
    fn finds_what_a_server_looks_at() {
        let g = Game::new("scan");
        let all = scan(&g.0, &[]);
        assert_eq!(files(&all, true), ["mods/Menu.asi", "mods/pack/extra.dll"]);
        assert_eq!(files(&all, false), ["plugins/map.asi", "scripts/cars.luau"]);
        let by_name = scan(&g.0, &["menu.asi".into()]);
        assert_eq!(files(&by_name, true), ["mods/pack/extra.dll"]);
        let hash = sha256(&g.0.join("mods/pack/extra.dll")).unwrap();
        assert_eq!(files(&scan(&g.0, &[hash]), true), ["mods/Menu.asi"]);
    }

    #[test]
    fn mods_go_off_and_come_back() {
        let g = Game::new("move");
        let files = ["mods/Menu.asi", "mods/pack/extra.dll", "plugins/map.asi", "plugins/vise-luau.asi", "../x", "mods/../plugins/map.asi"];
        assert_eq!(turn_off(&g.0, &files.map(String::from)), (3, vec![]));
        assert!(!g.has("mods/Menu.asi") && g.has("plugins/.disabled/map.asi") && g.has("plugins/vise-luau.asi"));
        assert!(files_left(&g).is_empty() && count_off(&g.0) == 3);
        // One of them was installed again meanwhile: neither copy is lost.
        std::fs::write(g.0.join("mods/Menu.asi"), "newer").unwrap();
        assert_eq!(turn_on(&g.0), (2, vec!["Menu.asi".into()]));
        assert_eq!(std::fs::read_to_string(g.0.join("mods/Menu.asi")).unwrap(), "newer");
        assert!(g.has("plugins/vibe-together/off/mods/Menu.asi") && g.has("mods/pack/extra.dll") && g.has("plugins/map.asi"));
        assert_eq!(count_off(&g.0), 1);
    }

    #[test]
    fn on_vicehook_everything_is_in_the_mods_folder() {
        let g = Game::new("vicehook");
        std::fs::remove_dir_all(g.0.join("plugins")).unwrap();
        std::fs::remove_dir_all(g.0.join("scripts")).unwrap();
        for f in ["mods/vibe-together.asi", "mods/ViceLuau.asi", "mods/scripts/vibe_together.luau", "mods/scripts/cars.luau", "mods/scripts/lib/x.luau"] {
            std::fs::create_dir_all(g.0.join(f).parent().unwrap()).unwrap();
            std::fs::write(g.0.join(f), f).unwrap();
        }
        let all = scan(&g.0, &[]);
        assert_eq!(files(&all, true), ["mods/Menu.asi", "mods/pack/extra.dll"]);
        assert_eq!(files(&all, false), ["mods/scripts/cars.luau"]);
        let every: Vec<String> = all.into_iter().map(|m| m.file).collect();
        assert_eq!(turn_off(&g.0, &every), (3, vec![]));
        assert!(g.has("mods/vibe-together/mods-off.json") && !g.0.join("plugins").exists());
        // Not where a server or ViceHook would still find them.
        assert!(scan(&g.0, &[]).is_empty() && g.has("mods/vibe-together/off/mods/Menu.asi"));
        assert_eq!(turn_on(&g.0), (3, vec![]));
        assert!(g.has("mods/Menu.asi") && g.has("mods/scripts/cars.luau"));
    }

    fn files_left(g: &Game) -> Vec<Mod> {
        scan(&g.0, &[]).into_iter().filter(|m| m.refused).collect()
    }

    #[test]
    fn a_mod_already_parked_under_that_name_is_not_written_over() {
        let g = Game::new("clash");
        std::fs::write(g.0.join("plugins/.disabled/map.asi"), "other").unwrap();
        assert_eq!(turn_off(&g.0, &["plugins/map.asi".into()]), (0, vec!["map.asi".into()]));
        assert!(g.has("plugins/map.asi") && count_off(&g.0) == 0);
    }

    #[test]
    fn versions_are_in_order() {
        let order = ["0.3.1", "0.3.10-beta.2", "0.3.10", "0.4.0-beta.1", "0.4.0-beta.3", "0.4.0"].map(|v| version(v).unwrap());
        assert!(order.windows(2).all(|w| w[0] < w[1]));
        assert!(version("x").is_none() && version("1.2").is_none() && version("1.2.3.4").is_none());
    }

    #[test]
    fn a_servers_info_is_read_with_care() {
        let i = parse_info(r#"{"minClient":"0.4.0","allowedFiles":["Menu.asi",7],"resources":["a","b"],"vars":{}}"#).unwrap();
        assert_eq!(i, Info { min_client: "0.4.0".into(), allowed: vec!["menu.asi".into()], resources: 2 });
        assert_eq!(parse_info(r#"{"minClient":"<b>"}"#), Some(Info::default()));
        assert!(parse_info("[]").is_none() && parse_info("no").is_none());
    }
}
