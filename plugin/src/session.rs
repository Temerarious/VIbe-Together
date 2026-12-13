//! What the plugin does, with no VISE in it (so it is tested here): takes the
//! script's commands as JSON, runs the lobby, and answers with the events the
//! script shows on the phone and in the world.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use vt_lobby::{local_ipv4, Client, ClientEvent, FoundLobby, Host, HostEvent, JoinCode, Remote, Scanner, HOST_ID};
use vt_net::proto::MAX_PLAYERS;
use vt_net::{Look, Pose};

pub const EV_CMD: &str = "vibe_together:cmd";
pub const EV_STATE: &str = "vibe_together:state";
pub const EV_POSES: &str = "vibe_together:poses";
pub const EV_LOOK: &str = "vibe_together:look";
pub const EV_LEFT: &str = "vibe_together:left";

/// Commands from the script.
#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Command {
    SetName { name: String },
    Host { lobby: String, max: u8, visible: bool },
    Join { code: String },
    JoinFound { index: usize },
    PasteJoin,
    CopyCode,
    Scan,
    Leave,
    Kick { id: u8 },
    Close,
    SetMax { max: u8 },
    Me(MeState),
    Look { model: String, #[serde(default)] items: Vec<(u32, u32)> },
}

/// The player's own state, 20 a second, from the script.
#[derive(Debug, Deserialize, Serialize, Clone, Default, PartialEq)]
pub struct MeState {
    pub x: f32,
    pub y: f32,
    pub z: f32,
    /// Degrees.
    pub h: f32,
    #[serde(default)]
    pub vx: f32,
    #[serde(default)]
    pub vy: f32,
    #[serde(default)]
    pub vz: f32,
    #[serde(default)]
    pub flags: u8,
    #[serde(default)]
    pub vehicle: String,
    #[serde(default)]
    pub seat: u8,
}

/// Something for the script.
#[derive(Debug, Clone, PartialEq)]
pub struct Out {
    pub name: &'static str,
    pub payload: Value,
}

enum Mode {
    Off,
    Hosting(Host),
    Joined(Client),
}

/// The clipboard, given by the plugin (tests use a string).
pub trait Clipboard {
    fn get(&mut self) -> Option<String>;
    fn set(&mut self, text: &str) -> bool;
}

pub struct Session {
    mode: Mode,
    name: String,
    scanner: Option<Scanner>,
    found: Vec<FoundLobby>,
    message: String,
    last_state: String,
    next_state_us: u64,
    scan_until_us: u64,
    seed: u64,
}

fn parse_model(text: &str) -> Option<u64> {
    let t = text.trim();
    match t.strip_prefix("0x").or_else(|| t.strip_prefix("0X")) {
        Some(hex) => u64::from_str_radix(hex, 16).ok(),
        None => t.parse().ok(),
    }
}

fn model_text(model: u64) -> String {
    format!("0x{model:016X}")
}

impl MeState {
    fn pose(&self) -> Option<Pose> {
        let all = [self.x, self.y, self.z, self.h, self.vx, self.vy, self.vz];
        all.iter().all(|v| v.is_finite()).then(|| Pose {
            pos: [self.x, self.y, self.z],
            heading: self.h.rem_euclid(360.0),
            vel: [self.vx, self.vy, self.vz],
            flags: self.flags,
            vehicle: parse_model(&self.vehicle).unwrap_or(0),
            seat: self.seat,
        })
    }
}

fn pose_json(id: u8, p: &Pose) -> Value {
    json!({
        "id": id, "x": p.pos[0], "y": p.pos[1], "z": p.pos[2], "h": p.heading,
        "vx": p.vel[0], "vy": p.vel[1], "vz": p.vel[2], "flags": p.flags,
        "vehicle": if p.vehicle == 0 { String::new() } else { model_text(p.vehicle) }, "seat": p.seat,
    })
}

fn look_json(id: u8, look: &Look) -> Value {
    json!({ "id": id, "model": model_text(look.model), "items": look.items })
}

impl Session {
    pub fn new(seed: u64) -> Self {
        Self {
            mode: Mode::Off,
            name: "Player".into(),
            scanner: None,
            found: Vec::new(),
            message: String::new(),
            last_state: String::new(),
            next_state_us: 0,
            scan_until_us: 0,
            seed,
        }
    }

    pub fn is_active(&self) -> bool {
        !matches!(self.mode, Mode::Off)
    }

    fn code(&self) -> Option<JoinCode> {
        let Mode::Hosting(host) = &self.mode else { return None };
        let ip = local_ipv4()?;
        Some(JoinCode { addr: std::net::SocketAddrV4::new(ip, host.port()), secret: host.secret() })
    }

    fn join(&mut self, code: JoinCode, now_us: u64) {
        self.leave_quietly();
        match Client::join(code.addr.into(), code.secret, &self.name, now_us) {
            Ok(c) => {
                self.mode = Mode::Joined(c);
                self.message = "Joining…".into();
            }
            Err(e) => self.message = format!("Could not join: {e}"),
        }
    }

    fn leave_quietly(&mut self) {
        match std::mem::replace(&mut self.mode, Mode::Off) {
            Mode::Hosting(mut h) => h.close(),
            Mode::Joined(mut c) => c.leave(),
            Mode::Off => {}
        }
    }

    pub fn command(&mut self, cmd: Command, now_us: u64, clip: &mut dyn Clipboard, out: &mut Vec<Out>) {
        match cmd {
            Command::SetName { name } => {
                let name: String = name.chars().filter(|c| !c.is_control()).take(24).collect();
                if !name.trim().is_empty() {
                    self.name = name.trim().to_owned();
                }
            }
            Command::Host { lobby, max, visible } => {
                self.leave_quietly();
                let lobby = if lobby.trim().is_empty() { format!("{}'s lobby", self.name) } else { lobby };
                self.seed = self.seed.wrapping_add(now_us).wrapping_mul(6364136223846793005).wrapping_add(1);
                match Host::open(&self.name, &lobby, max.clamp(2, MAX_PLAYERS), visible, None, self.seed) {
                    Ok(h) => {
                        self.mode = Mode::Hosting(h);
                        self.message = "Lobby open".into();
                    }
                    Err(e) => self.message = format!("Could not open a lobby: {e}"),
                }
            }
            Command::Join { code } => match JoinCode::parse(&code) {
                Some(code) => self.join(code, now_us),
                None => self.message = "That is not a join code".into(),
            },
            Command::PasteJoin => match clip.get().as_deref().and_then(JoinCode::parse) {
                Some(code) => self.join(code, now_us),
                None => self.message = "Copy a join code first".into(),
            },
            Command::JoinFound { index } => match self.found.get(index).cloned() {
                Some(l) if l.compatible && l.players < l.max => self.join(l.code, now_us),
                Some(l) if !l.compatible => self.message = "That lobby runs another version".into(),
                Some(_) => self.message = "That lobby is full".into(),
                None => self.message = "That lobby is gone; scan again".into(),
            },
            Command::CopyCode => match self.code() {
                Some(code) if clip.set(&code.to_text()) => self.message = "Code copied".into(),
                Some(_) => self.message = "Could not copy the code".into(),
                None => self.message = "No lobby to copy a code from".into(),
            },
            Command::Scan => match Scanner::new() {
                Ok(mut s) => {
                    s.ask(now_us, &local_ipv4().into_iter().collect::<Vec<_>>());
                    self.scanner = Some(s);
                    self.found.clear();
                    self.scan_until_us = now_us + 2_000_000;
                    self.message = "Looking for lobbies…".into();
                }
                Err(e) => self.message = format!("Could not look for lobbies: {e}"),
            },
            Command::Leave => {
                let was = self.is_active();
                self.leave_quietly();
                if was {
                    self.message = "You left the lobby".into();
                    out.push(Out { name: EV_LEFT, payload: json!({ "all": true }) });
                }
            }
            Command::Close => {
                if let Mode::Hosting(_) = self.mode {
                    self.leave_quietly();
                    self.message = "Lobby closed".into();
                    out.push(Out { name: EV_LEFT, payload: json!({ "all": true }) });
                }
            }
            Command::Kick { id } => {
                if let Mode::Hosting(h) = &mut self.mode {
                    if h.kick(id, now_us) {
                        out.push(Out { name: EV_LEFT, payload: json!({ "id": id }) });
                    }
                }
            }
            Command::SetMax { max } => {
                if let Mode::Hosting(h) = &mut self.mode {
                    h.set_max(max);
                }
            }
            Command::Me(me) => {
                if let Some(pose) = me.pose() {
                    match &mut self.mode {
                        Mode::Hosting(h) => h.set_pose(pose),
                        Mode::Joined(c) => c.set_pose(pose),
                        Mode::Off => {}
                    }
                }
            }
            Command::Look { model, items } => {
                let Some(model) = parse_model(&model) else { return };
                let look = Look { model, items: items.into_iter().take(vt_net::proto::MAX_LOOK_ITEMS).collect() };
                match &mut self.mode {
                    Mode::Hosting(h) => h.set_look(look),
                    Mode::Joined(c) => c.set_look(look),
                    Mode::Off => {}
                }
            }
        }
        self.next_state_us = 0;
    }

    /// Network work and what the script should hear about it.
    pub fn poll(&mut self, now_us: u64, out: &mut Vec<Out>) {
        match &mut self.mode {
            Mode::Hosting(h) => {
                for ev in h.poll(now_us) {
                    match ev {
                        HostEvent::Look { id, look } => out.push(Out { name: EV_LOOK, payload: look_json(id, &look) }),
                        HostEvent::Left { id, reason } => {
                            out.push(Out { name: EV_LEFT, payload: json!({ "id": id, "reason": reason }) })
                        }
                        HostEvent::Joined { .. } => self.next_state_us = 0,
                    }
                }
            }
            Mode::Joined(c) => {
                for ev in c.poll(now_us) {
                    match ev {
                        ClientEvent::Joined { .. } => self.message = String::new(),
                        ClientEvent::Look { id, look } => out.push(Out { name: EV_LOOK, payload: look_json(id, &look) }),
                        ClientEvent::PlayerLeft { id, reason } => {
                            out.push(Out { name: EV_LEFT, payload: json!({ "id": id, "reason": reason }) })
                        }
                        ClientEvent::Ended { reason } => {
                            self.message = reason;
                            out.push(Out { name: EV_LEFT, payload: json!({ "all": true }) });
                        }
                        ClientEvent::PlayerJoined { .. } | ClientEvent::Settings { .. } => {}
                    }
                    self.next_state_us = 0;
                }
                if c.is_ended() {
                    self.mode = Mode::Off;
                }
            }
            Mode::Off => {}
        }
        if let Some(scan) = &mut self.scanner {
            let found: Vec<FoundLobby> = scan.poll().values().cloned().collect();
            if found != self.found {
                self.found = found;
                self.next_state_us = 0;
            }
            if now_us >= self.scan_until_us {
                self.scanner = None;
                if self.message.starts_with("Looking") {
                    self.message = if self.found.is_empty() { "No lobbies found".into() } else { String::new() };
                }
                self.next_state_us = 0;
            }
        }
        if now_us >= self.next_state_us {
            self.next_state_us = now_us + 1_000_000;
            let state = self.state_json();
            let text = state.to_string();
            if text != self.last_state {
                self.last_state = text;
                out.push(Out { name: EV_STATE, payload: state });
            }
        }
    }

    fn players_json(list: Vec<Remote>) -> Vec<Value> {
        list.into_iter().map(|r| json!({ "id": r.id, "name": r.name, "ping": r.rtt_ms })).collect()
    }

    pub fn state_json(&self) -> Value {
        let found: Vec<Value> = self
            .found
            .iter()
            .enumerate()
            .map(|(i, l)| json!({ "index": i, "name": l.name, "players": l.players, "max": l.max, "ok": l.compatible }))
            .collect();
        let base = json!({ "name": self.name, "message": self.message, "found": found, "scanning": self.scanner.is_some() });
        let mut v = match &self.mode {
            Mode::Off => json!({ "mode": "off" }),
            Mode::Hosting(h) => {
                let mut players = vec![json!({ "id": HOST_ID, "name": h.name, "ping": null, "me": true })];
                players.extend(Self::players_json(h.players()));
                json!({
                    "mode": "hosting", "me": HOST_ID, "lobby": h.lobby, "max": h.max, "visible": h.visible,
                    "code": self.code().map(|c| c.to_text()), "players": players,
                })
            }
            Mode::Joined(c) => {
                let mut players = Self::players_json(c.players());
                if let Some(id) = c.id() {
                    players.push(json!({ "id": id, "name": self.name, "ping": c.rtt_ms(), "me": true }));
                    players.sort_by_key(|p| p["id"].as_u64());
                }
                json!({
                    "mode": if c.id().is_some() { "joined" } else { "joining" },
                    "me": c.id(), "lobby": c.lobby, "max": c.max, "players": players,
                })
            }
        };
        if let (Value::Object(m), Value::Object(b)) = (&mut v, base) {
            m.extend(b);
        }
        v
    }

    /// Where each other player should be shown now, for this frame.
    pub fn poses(&mut self, now_us: u64) -> Option<Out> {
        let list = match &mut self.mode {
            Mode::Hosting(h) => h.poses(now_us),
            Mode::Joined(c) => c.poses(now_us),
            Mode::Off => return None,
        };
        let list: Vec<Value> = list.iter().map(|(id, p)| pose_json(*id, p)).collect();
        Some(Out { name: EV_POSES, payload: json!({ "list": list }) })
    }

    pub fn shutdown(&mut self) {
        self.leave_quietly();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{thread::sleep, time::Duration};

    #[derive(Default)]
    struct Clip(Option<String>);
    impl Clipboard for Clip {
        fn get(&mut self) -> Option<String> {
            self.0.clone()
        }
        fn set(&mut self, text: &str) -> bool {
            self.0 = Some(text.to_owned());
            true
        }
    }

    fn cmd(json: &str) -> Command {
        serde_json::from_str(json).unwrap()
    }

    fn run(sessions: &mut [&mut Session], now: &mut u64, ms: u64) -> Vec<Vec<Out>> {
        let mut outs = vec![Vec::new(); sessions.len()];
        for _ in 0..ms / 10 {
            *now += 10_000;
            for (s, out) in sessions.iter_mut().zip(outs.iter_mut()) {
                s.poll(*now, out);
            }
            sleep(Duration::from_micros(300));
        }
        outs
    }

    #[test]
    fn commands_parse_as_the_script_sends_them() {
        assert!(matches!(cmd(r#"{"op":"host","lobby":"","max":8,"visible":true}"#), Command::Host { max: 8, .. }));
        assert!(matches!(cmd(r#"{"op":"kick","id":3}"#), Command::Kick { id: 3 }));
        let me = cmd(r#"{"op":"me","x":1,"y":2,"z":3,"h":370}"#);
        let Command::Me(me) = me else { panic!() };
        assert_eq!(me.pose().unwrap().heading, 10.0);
        assert!(matches!(cmd(r#"{"op":"look","model":"0x00000000000000FF"}"#), Command::Look { .. }));
    }

    #[test]
    fn a_host_and_a_player_through_the_script_commands() {
        let (mut clip_a, mut clip_b) = (Clip::default(), Clip::default());
        let (mut a, mut b) = (Session::new(1), Session::new(2));
        let mut now = 1_000_000;
        let mut out = Vec::new();
        a.command(cmd(r#"{"op":"set_name","name":"Ana"}"#), now, &mut clip_a, &mut out);
        b.command(cmd(r#"{"op":"set_name","name":"Bo"}"#), now, &mut clip_b, &mut out);
        a.command(cmd(r#"{"op":"host","lobby":"Beach","max":4,"visible":false}"#), now, &mut clip_a, &mut out);
        a.command(cmd(r#"{"op":"copy_code"}"#), now, &mut clip_a, &mut out);
        let Some(code) = clip_a.0.clone() else {
            eprintln!("no network address here: skipped");
            return;
        };
        clip_b.0 = Some(code);
        b.command(cmd(r#"{"op":"paste_join"}"#), now, &mut clip_b, &mut out);
        a.command(cmd(r#"{"op":"me","x":10,"y":0,"z":0,"h":90}"#), now, &mut clip_a, &mut out);
        a.command(cmd(r#"{"op":"look","model":"0x0000000000000042"}"#), now, &mut clip_a, &mut out);
        let outs = run(&mut [&mut a, &mut b], &mut now, 800);
        let state = b.state_json();
        assert_eq!(state["mode"], "joined", "{state}");
        assert_eq!(state["lobby"], "Beach");
        assert_eq!(a.state_json()["players"].as_array().unwrap().len(), 2);
        assert!(outs[1].iter().any(|o| o.name == EV_LOOK && o.payload["model"] == "0x0000000000000042"));
        let poses = b.poses(now).unwrap();
        assert_eq!(poses.payload["list"][0]["id"], 1);
        assert_eq!(poses.payload["list"][0]["x"], 10.0);

        a.command(cmd(r#"{"op":"kick","id":2}"#), now, &mut clip_a, &mut out);
        let outs = run(&mut [&mut a, &mut b], &mut now, 300);
        assert_eq!(b.state_json()["mode"], "off");
        assert_eq!(b.state_json()["message"], "The host removed you from the lobby.");
        assert!(outs[1].iter().any(|o| o.name == EV_LEFT && o.payload["all"] == true));
    }
}
