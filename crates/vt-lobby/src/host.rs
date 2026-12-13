//! The host: the player whose game holds the lobby. It lets players in (with
//! the right code, while there is room), passes each player's movement and
//! look on to the others, and is the only one who can change the player
//! limit, remove a player or close the lobby. The host plays too, as player 1.

use std::{
    collections::{HashMap, HashSet},
    io,
    net::{SocketAddr, UdpSocket},
};

use vt_net::proto::{left, refuse, MAX_PLAYERS};
use vt_net::{Connection, Event, Interp, Look, Message, Packet, Pose, PROTO};

use crate::{Remote, HELLO_LIMIT_PER_ADDR, PING_EVERY_US, SEND_EVERY_US, TIMEOUT_US};

pub const HOST_ID: u8 = 1;
/// The ports a host tries, in order, and a scan asks.
pub const PORTS: std::ops::RangeInclusive<u16> = 47810..=47813;

struct Peer {
    addr: SocketAddr,
    name: String,
    conn: Connection,
    heard_us: u64,
    pose: Option<(u64, Pose)>,
    look: Option<Look>,
    interp: Interp,
    rtt_us: Option<u64>,
}

/// What happened, for the game and the phone.
#[derive(Clone, Debug, PartialEq)]
pub enum HostEvent {
    Joined { id: u8, name: String },
    Left { id: u8, reason: u8 },
    Look { id: u8, look: Look },
}

pub struct Host {
    socket: UdpSocket,
    session: u32,
    secret: u32,
    pub name: String,
    pub lobby: String,
    pub max: u8,
    /// Shown to scans on the local network; otherwise only a code gets in.
    pub visible: bool,
    peers: HashMap<u8, Peer>,
    by_addr: HashMap<SocketAddr, u8>,
    removed: HashSet<SocketAddr>,
    hellos: HashMap<SocketAddr, (u64, u32)>,
    me: Option<Pose>,
    my_look: Option<Look>,
    next_send_us: u64,
    closed: bool,
}

impl Host {
    /// Opens a lobby on the first free port of `PORTS` (or `port`, if given).
    pub fn open(name: &str, lobby: &str, max: u8, visible: bool, port: Option<u16>, seed: u64) -> io::Result<Self> {
        let socket = match port {
            Some(p) => UdpSocket::bind(("0.0.0.0", p))?,
            None => PORTS
                .clone()
                .find_map(|p| UdpSocket::bind(("0.0.0.0", p)).ok())
                .ok_or_else(|| io::Error::new(io::ErrorKind::AddrInUse, "No free lobby port"))?,
        };
        socket.set_nonblocking(true)?;
        let mix = |x: u64| {
            let mut z = x.wrapping_add(0x9E37_79B9_7F4A_7C15);
            z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
            z ^ (z >> 31)
        };
        let r = mix(seed);
        Ok(Self {
            socket,
            session: (r as u32) | 1,
            secret: (r >> 32) as u32,
            name: name.to_owned(),
            lobby: lobby.to_owned(),
            max: max.clamp(2, MAX_PLAYERS),
            visible,
            peers: HashMap::new(),
            by_addr: HashMap::new(),
            removed: HashSet::new(),
            hellos: HashMap::new(),
            me: None,
            my_look: None,
            next_send_us: 0,
            closed: false,
        })
    }

    pub fn port(&self) -> u16 {
        self.socket.local_addr().map(|a| a.port()).unwrap_or(0)
    }

    pub fn secret(&self) -> u32 {
        self.secret
    }

    pub fn players(&self) -> Vec<Remote> {
        let mut list: Vec<Remote> = self
            .peers
            .iter()
            .map(|(id, p)| Remote { id: *id, name: p.name.clone(), rtt_ms: p.rtt_us.map(|r| (r / 1000) as u32) })
            .collect();
        list.sort_by_key(|r| r.id);
        list
    }

    pub fn set_pose(&mut self, pose: Pose) {
        self.me = Some(pose);
    }

    pub fn set_look(&mut self, look: Look) {
        if self.my_look.as_ref() == Some(&look) {
            return;
        }
        for peer in self.peers.values_mut() {
            peer.conn.send_event(Event::Look { id: HOST_ID, look: look.clone() });
        }
        self.my_look = Some(look);
    }

    pub fn set_max(&mut self, max: u8) {
        self.max = max.clamp(2, MAX_PLAYERS).max(self.peers.len() as u8 + 1);
        let ev = Event::Settings { name: self.lobby.clone(), max: self.max };
        for peer in self.peers.values_mut() {
            peer.conn.send_event(ev.clone());
        }
    }

    /// Removes a player: they are told, and their address cannot come back
    /// into this lobby.
    pub fn kick(&mut self, id: u8, now_us: u64) -> bool {
        let Some(mut peer) = self.peers.remove(&id) else { return false };
        peer.conn.send_event(Event::Kicked);
        let packet = peer.conn.build(Message::Events);
        self.send(&packet, peer.addr);
        self.by_addr.remove(&peer.addr);
        self.removed.insert(peer.addr);
        self.broadcast_event(Event::Left { id, reason: left::KICKED });
        let _ = now_us;
        true
    }

    /// Ends the lobby for everyone.
    pub fn close(&mut self) {
        if self.closed {
            return;
        }
        self.closed = true;
        let peers: Vec<_> = self.peers.drain().collect();
        for (_, mut peer) in peers {
            peer.conn.send_event(Event::Closed);
            // Sent a few times: the link ends here, so there is no resend.
            for _ in 0..3 {
                let packet = peer.conn.build(Message::Events);
                self.send(&packet, peer.addr);
            }
        }
        self.by_addr.clear();
    }

    pub fn is_closed(&self) -> bool {
        self.closed
    }

    fn send(&self, packet: &Packet, to: SocketAddr) {
        if let Ok(bytes) = packet.encode() {
            let _ = self.socket.send_to(&bytes, to);
        }
    }

    fn send_raw(&self, msg: Message, session: u32, to: SocketAddr) {
        let packet = Packet { header: vt_net::Header { session, ..Default::default() }, events: Vec::new(), msg };
        self.send(&packet, to);
    }

    fn broadcast_event(&mut self, ev: Event) {
        for peer in self.peers.values_mut() {
            peer.conn.send_event(ev.clone());
        }
    }

    fn free_id(&self) -> Option<u8> {
        (2..=MAX_PLAYERS).find(|id| !self.peers.contains_key(id))
    }

    /// Takes in what arrived and sends what is due. `now_us` is the host's
    /// clock (any monotonic µs).
    pub fn poll(&mut self, now_us: u64) -> Vec<HostEvent> {
        let mut out = Vec::new();
        if self.closed {
            return out;
        }
        let mut buf = [0u8; 1500];
        loop {
            let (n, from) = match self.socket.recv_from(&mut buf) {
                Ok(x) => x,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                // Windows reports a peer's closed port on the next receive.
                Err(e) if e.kind() == io::ErrorKind::ConnectionReset => continue,
                Err(_) => break,
            };
            self.take(&buf[..n], from, now_us, &mut out);
        }
        // Players gone quiet.
        let quiet: Vec<u8> =
            self.peers.iter().filter(|(_, p)| now_us.saturating_sub(p.heard_us) > TIMEOUT_US).map(|(id, _)| *id).collect();
        for id in quiet {
            if let Some(peer) = self.peers.remove(&id) {
                self.by_addr.remove(&peer.addr);
            }
            self.broadcast_event(Event::Left { id, reason: left::TIMED_OUT });
            out.push(HostEvent::Left { id, reason: left::TIMED_OUT });
        }
        if now_us >= self.next_send_us {
            self.next_send_us = now_us + SEND_EVERY_US;
            self.send_snapshots(now_us);
        }
        out
    }

    fn take(&mut self, data: &[u8], from: SocketAddr, now_us: u64, out: &mut Vec<HostEvent>) {
        let Some(packet) = Packet::decode(data) else {
            // An older or newer build: tell it, once per Hello.
            if Packet::peek_proto(data).is_some_and(|p| p != PROTO) {
                self.send_raw(Message::Refuse { reason: refuse::VERSION, text: "Update VIbe Together".into() }, 0, from);
            }
            return;
        };
        if let Some(&id) = self.by_addr.get(&from) {
            if packet.header.session != self.session {
                return;
            }
            let Some(peer) = self.peers.get_mut(&id) else { return };
            let Some(got) = peer.conn.receive(packet) else { return };
            peer.heard_us = now_us;
            match got.msg {
                Message::State { t_us, pose } => {
                    if got.newest {
                        peer.pose = Some((t_us.min(now_us), pose));
                    }
                    peer.interp.push(t_us.min(now_us), pose);
                }
                Message::Ping { t0 } => {
                    let packet = peer.conn.build(Message::Pong { t0, t1: now_us });
                    let addr = peer.addr;
                    self.send(&packet, addr);
                }
                Message::Pong { t0, .. } => {
                    peer.rtt_us = Some(now_us.saturating_sub(t0));
                }
                Message::Bye => {
                    self.peers.remove(&id);
                    self.by_addr.remove(&from);
                    self.broadcast_event(Event::Left { id, reason: left::LEFT });
                    out.push(HostEvent::Left { id, reason: left::LEFT });
                    return;
                }
                _ => {}
            }
            for ev in got.events {
                // A player may only say how they look; the rest is the host's.
                if let Event::Look { look, .. } = ev {
                    let peer = self.peers.get_mut(&id).unwrap();
                    if peer.look.as_ref() != Some(&look) {
                        peer.look = Some(look.clone());
                        self.broadcast_except(id, Event::Look { id, look: look.clone() });
                        out.push(HostEvent::Look { id, look });
                    }
                }
            }
            return;
        }
        match packet.msg {
            Message::Query { t0 } if self.visible => {
                let msg = Message::Lobby {
                    t0,
                    name: self.lobby.clone(),
                    players: self.peers.len() as u8 + 1,
                    max: self.max,
                    port: self.port(),
                    secret: self.secret,
                    version: PROTO,
                };
                self.send_raw(msg, 0, from);
            }
            Message::Hello { version, name, secret } => {
                // A few Hellos a second from one address at most.
                let entry = self.hellos.entry(from).or_insert((now_us, 0));
                if now_us.saturating_sub(entry.0) > 1_000_000 {
                    *entry = (now_us, 0);
                }
                entry.1 += 1;
                if entry.1 > HELLO_LIMIT_PER_ADDR {
                    return;
                }
                let refuse = |reason, text: &str| Message::Refuse { reason, text: text.into() };
                let answer = if version != PROTO {
                    Some(refuse(refuse::VERSION, "Update VIbe Together"))
                } else if secret != self.secret {
                    Some(refuse(refuse::WRONG_CODE, "That code is not for this lobby"))
                } else if self.removed.contains(&from) {
                    Some(refuse(refuse::KICKED, "The host removed you from this lobby"))
                } else if self.peers.len() + 1 >= self.max as usize {
                    Some(refuse(refuse::FULL, "The lobby is full"))
                } else {
                    None
                };
                if let Some(msg) = answer {
                    self.send_raw(msg, 0, from);
                    return;
                }
                let Some(id) = self.free_id() else { return };
                let name = if name.trim().is_empty() { format!("Player {id}") } else { name };
                let mut players = vec![(HOST_ID, self.name.clone())];
                players.extend(self.peers.iter().map(|(pid, p)| (*pid, p.name.clone())));
                let mut conn = Connection::new(self.session);
                let welcome =
                    conn.build(Message::Welcome { id, host_us: now_us, lobby: self.lobby.clone(), max: self.max, players });
                self.send(&welcome, from);
                // What everyone already in looks like.
                if let Some(look) = &self.my_look {
                    conn.send_event(Event::Look { id: HOST_ID, look: look.clone() });
                }
                for (pid, p) in &self.peers {
                    if let Some(look) = &p.look {
                        conn.send_event(Event::Look { id: *pid, look: look.clone() });
                    }
                }
                self.broadcast_event(Event::Joined { id, name: name.clone() });
                self.peers.insert(
                    id,
                    Peer {
                        addr: from,
                        name: name.clone(),
                        conn,
                        heard_us: now_us,
                        pose: None,
                        look: None,
                        interp: Interp::new(),
                        rtt_us: None,
                    },
                );
                self.by_addr.insert(from, id);
                out.push(HostEvent::Joined { id, name });
            }
            _ => {}
        }
    }

    fn broadcast_except(&mut self, skip: u8, ev: Event) {
        for (id, peer) in self.peers.iter_mut() {
            if *id != skip {
                peer.conn.send_event(ev.clone());
            }
        }
    }

    fn send_snapshots(&mut self, now_us: u64) {
        let mut all: Vec<(u8, u64, Pose)> = Vec::new();
        if let Some(me) = self.me {
            all.push((HOST_ID, now_us, me));
        }
        for (id, p) in &self.peers {
            if let Some((t, pose)) = p.pose {
                all.push((*id, t, pose));
            }
        }
        let ids: Vec<u8> = self.peers.keys().copied().collect();
        for id in ids {
            let entries = all
                .iter()
                .filter(|(pid, _, _)| *pid != id)
                .map(|(pid, t, pose)| (*pid, now_us.saturating_sub(*t).min(u16::MAX as u64 * 1000).div_ceil(1000) as u16, *pose))
                .collect();
            let peer = self.peers.get_mut(&id).unwrap();
            let mut packets = vec![peer.conn.build(Message::Snapshot { t_us: now_us, entries })];
            if now_us % PING_EVERY_US < SEND_EVERY_US {
                packets.push(peer.conn.build(Message::Ping { t0: now_us }));
            }
            let addr = peer.addr;
            for packet in packets {
                self.send(&packet, addr);
            }
        }
    }

    /// Where each other player should be shown now.
    pub fn poses(&mut self, now_us: u64) -> Vec<(u8, Pose)> {
        self.peers.iter_mut().filter_map(|(id, p)| Some((*id, p.interp.sample(now_us)?))).collect()
    }
}
