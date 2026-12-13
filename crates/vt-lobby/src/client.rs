//! A player in someone else's lobby: asks to join, sends where they are 20 a
//! second, and shows the others smoothed on the host's clock.

use std::{
    collections::BTreeMap,
    io,
    net::{SocketAddr, UdpSocket},
};

use vt_net::proto::refuse;
use vt_net::{ClockSync, Connection, Event, Interp, Look, Message, Packet, Pose, PROTO};

use crate::{Remote, PING_EVERY_US, SEND_EVERY_US, TIMEOUT_US};

const HELLO_EVERY_US: u64 = 1_000_000;
/// Giving up on a host that never answers.
const JOIN_TIMEOUT_US: u64 = 10_000_000;

#[derive(Clone, Debug, PartialEq)]
pub enum ClientEvent {
    Joined { id: u8, lobby: String, max: u8 },
    PlayerJoined { id: u8, name: String },
    PlayerLeft { id: u8, reason: u8 },
    Look { id: u8, look: Look },
    Settings { lobby: String, max: u8 },
    /// The link ended: why, in words for the phone.
    Ended { reason: String },
}

struct Other {
    name: String,
    interp: Interp,
}

enum Phase {
    Joining { next_hello_us: u64, since_us: u64 },
    Joined { id: u8 },
    Ended,
}

pub struct Client {
    socket: UdpSocket,
    host: SocketAddr,
    secret: u32,
    name: String,
    phase: Phase,
    conn: Connection,
    clock: ClockSync,
    /// The host's clock from the Welcome, until the first Pong.
    welcome_offset: Option<i64>,
    heard_us: u64,
    others: BTreeMap<u8, Other>,
    pub lobby: String,
    pub max: u8,
    me: Option<Pose>,
    look: Option<Look>,
    next_send_us: u64,
    next_ping_us: u64,
}

impl Client {
    pub fn join(host: SocketAddr, secret: u32, name: &str, now_us: u64) -> io::Result<Self> {
        let socket = UdpSocket::bind(("0.0.0.0", 0))?;
        socket.set_nonblocking(true)?;
        Ok(Self {
            socket,
            host,
            secret,
            name: name.to_owned(),
            phase: Phase::Joining { next_hello_us: 0, since_us: now_us },
            conn: Connection::new(0),
            clock: ClockSync::new(),
            welcome_offset: None,
            heard_us: now_us,
            others: BTreeMap::new(),
            lobby: String::new(),
            max: 0,
            me: None,
            look: None,
            next_send_us: 0,
            next_ping_us: 0,
        })
    }

    pub fn id(&self) -> Option<u8> {
        match self.phase {
            Phase::Joined { id } => Some(id),
            _ => None,
        }
    }

    pub fn is_joining(&self) -> bool {
        matches!(self.phase, Phase::Joining { .. })
    }

    pub fn is_ended(&self) -> bool {
        matches!(self.phase, Phase::Ended)
    }

    pub fn rtt_ms(&self) -> Option<u32> {
        self.clock.best().map(|s| (s.rtt_us / 1000) as u32)
    }

    pub fn players(&self) -> Vec<Remote> {
        self.others.iter().map(|(id, o)| Remote { id: *id, name: o.name.clone(), rtt_ms: None }).collect()
    }

    pub fn set_pose(&mut self, pose: Pose) {
        self.me = Some(pose);
    }

    pub fn set_look(&mut self, look: Look) {
        if self.look.as_ref() == Some(&look) {
            return;
        }
        if self.id().is_some() {
            self.conn.send_event(Event::Look { id: 0, look: look.clone() });
        }
        self.look = Some(look);
    }

    /// Leaves the lobby, telling the host.
    pub fn leave(&mut self) {
        if let Phase::Joined { .. } = self.phase {
            let bye = self.conn.build_detached(Message::Bye, 2);
            for _ in 0..3 {
                self.send(&bye);
            }
        }
        self.phase = Phase::Ended;
    }

    fn send(&self, packet: &Packet) {
        if let Ok(bytes) = packet.encode() {
            let _ = self.socket.send_to(&bytes, self.host);
        }
    }

    fn end(&mut self, reason: &str, out: &mut Vec<ClientEvent>) {
        self.phase = Phase::Ended;
        out.push(ClientEvent::Ended { reason: reason.to_owned() });
    }

    /// The host's clock now, as far as this player can tell.
    pub fn host_time(&self, now_us: u64) -> Option<u64> {
        self.clock
            .server_time(now_us)
            .or_else(|| self.welcome_offset.map(|o| (now_us as i64).saturating_add(o).max(0) as u64))
    }

    pub fn poll(&mut self, now_us: u64) -> Vec<ClientEvent> {
        let mut out = Vec::new();
        if self.is_ended() {
            return out;
        }
        let mut buf = [0u8; 1500];
        loop {
            let n = match self.socket.recv_from(&mut buf) {
                Ok((n, from)) if from == self.host => n,
                Ok(_) => continue,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(e) if e.kind() == io::ErrorKind::ConnectionReset => continue,
                Err(_) => break,
            };
            self.take(&buf[..n], now_us, &mut out);
            if self.is_ended() {
                return out;
            }
        }
        match self.phase {
            Phase::Joining { next_hello_us, since_us } => {
                if now_us.saturating_sub(since_us) > JOIN_TIMEOUT_US {
                    self.end("The lobby did not answer. Check the code, or that you are on the same network.", &mut out);
                } else if now_us >= next_hello_us {
                    let hello = Message::Hello { version: PROTO, name: self.name.clone(), secret: self.secret };
                    let packet = Packet { header: Default::default(), events: Vec::new(), msg: hello };
                    self.send(&packet);
                    self.phase = Phase::Joining { next_hello_us: now_us + HELLO_EVERY_US, since_us };
                }
            }
            Phase::Joined { .. } => {
                if now_us.saturating_sub(self.heard_us) > TIMEOUT_US {
                    self.end("Lost the connection to the lobby.", &mut out);
                    return out;
                }
                if now_us >= self.next_ping_us {
                    self.next_ping_us = now_us + PING_EVERY_US;
                    let packet = self.conn.build(Message::Ping { t0: now_us });
                    self.send(&packet);
                }
                if now_us >= self.next_send_us {
                    self.next_send_us = now_us + SEND_EVERY_US;
                    let msg = match (self.me, self.host_time(now_us)) {
                        (Some(pose), Some(t_us)) => Message::State { t_us, pose },
                        _ => Message::Events,
                    };
                    let packet = self.conn.build(msg);
                    self.send(&packet);
                }
            }
            Phase::Ended => {}
        }
        out
    }

    fn take(&mut self, data: &[u8], now_us: u64, out: &mut Vec<ClientEvent>) {
        let Some(packet) = Packet::decode(data) else { return };
        if let Message::Refuse { reason, text } = &packet.msg {
            if self.is_joining() {
                let text = if text.is_empty() || *reason == refuse::VERSION {
                    match *reason {
                        refuse::VERSION => "The lobby runs another version of VIbe Together.".to_owned(),
                        _ => text.clone(),
                    }
                } else {
                    text.clone()
                };
                self.end(&text, out);
            }
            return;
        }
        if let Phase::Joining { .. } = self.phase {
            let session = packet.header.session;
            let mut conn = Connection::new(session);
            let Some(got) = conn.receive(packet) else { return };
            let Message::Welcome { id, host_us, lobby, max, players } = got.msg else { return };
            self.conn = conn;
            // The host's clock from the Welcome, until the first Pong.
            self.welcome_offset = Some(host_us as i64 - now_us as i64);
            self.phase = Phase::Joined { id };
            self.lobby = lobby.clone();
            self.max = max;
            self.heard_us = now_us;
            out.push(ClientEvent::Joined { id, lobby, max });
            for (pid, name) in players {
                if pid != id {
                    self.others.insert(pid, Other { name: name.clone(), interp: Interp::new() });
                    out.push(ClientEvent::PlayerJoined { id: pid, name });
                }
            }
            if let Some(look) = self.look.clone() {
                self.conn.send_event(Event::Look { id: 0, look });
            }
            return;
        }
        if packet.header.session != self.conn.session {
            return;
        }
        let Some(got) = self.conn.receive(packet) else { return };
        self.heard_us = now_us;
        match got.msg {
            Message::Snapshot { t_us, entries } => {
                for (id, age_ms, pose) in entries {
                    if let Some(o) = self.others.get_mut(&id) {
                        o.interp.push(t_us.saturating_sub(age_ms as u64 * 1000), pose);
                    }
                }
            }
            Message::Ping { t0 } => {
                let t1 = self.host_time(now_us).unwrap_or(now_us);
                let packet = self.conn.build(Message::Pong { t0, t1 });
                self.send(&packet);
            }
            Message::Pong { t0, t1 } => self.clock.add(t0, t1, now_us),
            _ => {}
        }
        for ev in got.events {
            match ev {
                Event::Joined { id, name } => {
                    self.others.insert(id, Other { name: name.clone(), interp: Interp::new() });
                    out.push(ClientEvent::PlayerJoined { id, name });
                }
                Event::Left { id, reason } => {
                    self.others.remove(&id);
                    out.push(ClientEvent::PlayerLeft { id, reason });
                }
                Event::Look { id, look } => out.push(ClientEvent::Look { id, look }),
                Event::Settings { name, max } => {
                    self.lobby = name.clone();
                    self.max = max;
                    out.push(ClientEvent::Settings { lobby: name, max });
                }
                Event::Closed => {
                    self.end("The host closed the lobby.", out);
                    return;
                }
                Event::Kicked => {
                    self.end("The host removed you from the lobby.", out);
                    return;
                }
            }
        }
    }

    /// Where each other player should be shown now.
    pub fn poses(&mut self, now_us: u64) -> Vec<(u8, Pose)> {
        let Some(t) = self.host_time(now_us) else { return Vec::new() };
        self.others.iter_mut().filter_map(|(id, o)| Some((*id, o.interp.sample(t)?))).collect()
    }
}
