//! The wire format. UDP, one datagram per packet, at most `MAX_PACKET` bytes,
//! little-endian, hand-written (no serde format on the wire). The packet
//! header and its reliable part follow ReVIvedMP's protocol v0 design
//! (docs/protocol.md there); the messages and events are VIbe Together's own.
//!
//! ```text
//! magic    u32  "VTG1"
//! proto    u16  PROTO
//! kind     u8   message kind
//! flags    u8   bit 0: a reliable part follows the header
//! session  u32  0 before Welcome, then the host's session id
//! seq      u16  this packet's number (wraps)
//! ack      u16  newest seq received from the peer
//! ackbits  u32  which of the 32 before `ack` arrived
//! [reliable part: count u8 (1..8), count × (rseq u16, len u16, event)]
//! body (by kind)
//! ```

use crate::codec::{Reader, Writer};

pub const MAGIC: u32 = u32::from_le_bytes(*b"VTG1");
/// Bumped for any change an older build cannot read.
pub const PROTO: u16 = 1;
pub const MAX_PACKET: usize = 1200;
pub const MAX_RELIABLE_IN_FLIGHT: usize = 8;
pub const HEADER_LEN: usize = 20;
pub const MAX_NAME: usize = 24;
pub const MAX_LOBBY_NAME: usize = 32;
pub const MAX_TEXT: usize = 120;
/// Outfit items in a look (as many as the game's outfit holds).
pub const MAX_LOOK_ITEMS: usize = 64;
/// Players in a lobby, host included.
pub const MAX_PLAYERS: u8 = 16;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Header {
    pub session: u32,
    pub seq: u16,
    pub ack: u16,
    pub ack_bits: u32,
}

/// Where a player is and how they move. 38 bytes on the wire.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Pose {
    /// World position, metres.
    pub pos: [f32; 3],
    /// Degrees.
    pub heading: f32,
    /// m/s.
    pub vel: [f32; 3],
    /// See [`pose_flags`].
    pub flags: u8,
    /// The model of the vehicle they are in; 0 on foot.
    pub vehicle: u64,
    /// 0 driver, else the seat's slot + 1; 0xff unknown.
    pub seat: u8,
}

pub mod pose_flags {
    /// Bits 0-1: 0 still, 1 walk, 2 run, 3 sprint.
    pub const GAIT: u8 = 0b11;
    pub const JUMPING: u8 = 1 << 2;
    pub const FALLING: u8 = 1 << 3;
    pub const DUCKING: u8 = 1 << 4;
    pub const IN_VEHICLE: u8 = 1 << 5;
    pub const SWIMMING: u8 = 1 << 6;
    pub const AIMING: u8 = 1 << 7;
}

/// How a player looks: the character model and what they wear (item hash
/// and variant, as the game's outfit holds them).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Look {
    pub model: u64,
    pub items: Vec<(u32, u32)>,
}

/// Why a host turned a player away.
pub mod refuse {
    pub const VERSION: u8 = 1;
    pub const FULL: u8 = 2;
    pub const CLOSED: u8 = 3;
    pub const WRONG_CODE: u8 = 4;
    pub const KICKED: u8 = 5;
}

/// Why a player left.
pub mod left {
    pub const LEFT: u8 = 0;
    pub const KICKED: u8 = 1;
    pub const TIMED_OUT: u8 = 2;
}

#[derive(Clone, Debug, PartialEq)]
pub enum Message {
    /// Player → host, every second until Welcome or Refuse.
    Hello { version: u16, name: String, secret: u32 },
    /// Host → player: your id, the host's clock, the lobby and who is in it.
    Welcome { id: u8, host_us: u64, lobby: String, max: u8, players: Vec<(u8, String)> },
    Refuse { reason: u8, text: String },
    /// Player → host, 20 a second: where I am at `t_us` (host clock).
    State { t_us: u64, pose: Pose },
    /// Host → player, 20 a second: everyone else (`age_ms` before `t_us`).
    Snapshot { t_us: u64, entries: Vec<(u8, u16, Pose)> },
    Ping { t0: u64 },
    Pong { t0: u64, t1: u64 },
    /// Carries only a reliable part.
    Events,
    Bye,
    /// Anyone → a host, outside any session: is a lobby here?
    Query { t0: u64 },
    /// A host's answer to Query, and its beacon on the local network.
    Lobby { t0: u64, name: String, players: u8, max: u8, port: u16, secret: u32, version: u16 },
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    Joined { id: u8, name: String },
    Left { id: u8, reason: u8 },
    Look { id: u8, look: Look },
    /// The host changed the lobby's name or player limit.
    Settings { name: String, max: u8 },
    /// The host closed the lobby: everyone goes back to their own game.
    Closed,
    /// To the player the host removed, before the link ends.
    Kicked,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Packet {
    pub header: Header,
    pub events: Vec<(u16, Event)>,
    pub msg: Message,
}

#[derive(Debug, PartialEq, Eq)]
pub enum EncodeError {
    TooLarge,
}

fn write_pose(w: &mut Writer, p: &Pose) {
    for v in p.pos {
        w.f32(v);
    }
    w.f32(p.heading);
    for v in p.vel {
        w.f32(v);
    }
    w.u8(p.flags);
    w.u64(p.vehicle);
    w.u8(p.seat);
}

fn read_pose(r: &mut Reader) -> Option<Pose> {
    let pos = [r.f32()?, r.f32()?, r.f32()?];
    let heading = r.f32()?;
    let vel = [r.f32()?, r.f32()?, r.f32()?];
    Some(Pose { pos, heading, vel, flags: r.u8()?, vehicle: r.u64()?, seat: r.u8()? })
}

pub const POSE_LEN: usize = 38;

impl Message {
    fn kind(&self) -> u8 {
        match self {
            Message::Hello { .. } => 1,
            Message::Welcome { .. } => 2,
            Message::Refuse { .. } => 3,
            Message::State { .. } => 4,
            Message::Snapshot { .. } => 5,
            Message::Ping { .. } => 6,
            Message::Pong { .. } => 7,
            Message::Events => 8,
            Message::Bye => 9,
            Message::Query { .. } => 10,
            Message::Lobby { .. } => 11,
        }
    }

    fn write(&self, w: &mut Writer) {
        match self {
            Message::Hello { version, name, secret } => {
                w.u16(*version);
                w.str(name, MAX_NAME);
                w.u32(*secret);
            }
            Message::Welcome { id, host_us, lobby, max, players } => {
                w.u8(*id);
                w.u64(*host_us);
                w.str(lobby, MAX_LOBBY_NAME);
                w.u8(*max);
                w.u8(players.len().min(MAX_PLAYERS as usize) as u8);
                for (pid, name) in players.iter().take(MAX_PLAYERS as usize) {
                    w.u8(*pid);
                    w.str(name, MAX_NAME);
                }
            }
            Message::Refuse { reason, text } => {
                w.u8(*reason);
                w.str(text, MAX_TEXT);
            }
            Message::State { t_us, pose } => {
                w.u64(*t_us);
                write_pose(w, pose);
            }
            Message::Snapshot { t_us, entries } => {
                w.u64(*t_us);
                w.u8(entries.len().min(MAX_PLAYERS as usize) as u8);
                for (id, age, pose) in entries.iter().take(MAX_PLAYERS as usize) {
                    w.u8(*id);
                    w.u16(*age);
                    write_pose(w, pose);
                }
            }
            Message::Ping { t0 } | Message::Query { t0 } => w.u64(*t0),
            Message::Pong { t0, t1 } => {
                w.u64(*t0);
                w.u64(*t1);
            }
            Message::Events | Message::Bye => {}
            Message::Lobby { t0, name, players, max, port, secret, version } => {
                w.u64(*t0);
                w.str(name, MAX_LOBBY_NAME);
                w.u8(*players);
                w.u8(*max);
                w.u16(*port);
                w.u32(*secret);
                w.u16(*version);
            }
        }
    }

    fn read(kind: u8, r: &mut Reader) -> Option<Message> {
        Some(match kind {
            1 => Message::Hello { version: r.u16()?, name: r.str(MAX_NAME)?, secret: r.u32()? },
            2 => {
                let (id, host_us, lobby, max) = (r.u8()?, r.u64()?, r.str(MAX_LOBBY_NAME)?, r.u8()?);
                let n = r.u8()?;
                if n > MAX_PLAYERS {
                    return None;
                }
                let players = (0..n).map(|_| Some((r.u8()?, r.str(MAX_NAME)?))).collect::<Option<_>>()?;
                Message::Welcome { id, host_us, lobby, max, players }
            }
            3 => Message::Refuse { reason: r.u8()?, text: r.str(MAX_TEXT)? },
            4 => Message::State { t_us: r.u64()?, pose: read_pose(r)? },
            5 => {
                let t_us = r.u64()?;
                let n = r.u8()?;
                if n > MAX_PLAYERS {
                    return None;
                }
                let entries = (0..n).map(|_| Some((r.u8()?, r.u16()?, read_pose(r)?))).collect::<Option<_>>()?;
                Message::Snapshot { t_us, entries }
            }
            6 => Message::Ping { t0: r.u64()? },
            7 => Message::Pong { t0: r.u64()?, t1: r.u64()? },
            8 => Message::Events,
            9 => Message::Bye,
            10 => Message::Query { t0: r.u64()? },
            11 => Message::Lobby {
                t0: r.u64()?,
                name: r.str(MAX_LOBBY_NAME)?,
                players: r.u8()?,
                max: r.u8()?,
                port: r.u16()?,
                secret: r.u32()?,
                version: r.u16()?,
            },
            _ => return None,
        })
    }
}

impl Event {
    fn write(&self, w: &mut Writer) {
        match self {
            Event::Joined { id, name } => {
                w.u8(1);
                w.u8(*id);
                w.str(name, MAX_NAME);
            }
            Event::Left { id, reason } => {
                w.u8(2);
                w.u8(*id);
                w.u8(*reason);
            }
            Event::Look { id, look } => {
                w.u8(3);
                w.u8(*id);
                w.u64(look.model);
                w.u8(look.items.len().min(MAX_LOOK_ITEMS) as u8);
                for (item, variant) in look.items.iter().take(MAX_LOOK_ITEMS) {
                    w.u32(*item);
                    w.u32(*variant);
                }
            }
            Event::Settings { name, max } => {
                w.u8(4);
                w.str(name, MAX_LOBBY_NAME);
                w.u8(*max);
            }
            Event::Closed => w.u8(5),
            Event::Kicked => w.u8(6),
        }
    }

    fn read(r: &mut Reader) -> Option<Event> {
        Some(match r.u8()? {
            1 => Event::Joined { id: r.u8()?, name: r.str(MAX_NAME)? },
            2 => Event::Left { id: r.u8()?, reason: r.u8()? },
            3 => {
                let (id, model, n) = (r.u8()?, r.u64()?, r.u8()? as usize);
                if n > MAX_LOOK_ITEMS {
                    return None;
                }
                let items = (0..n).map(|_| Some((r.u32()?, r.u32()?))).collect::<Option<_>>()?;
                Event::Look { id, look: Look { model, items } }
            }
            4 => Event::Settings { name: r.str(MAX_LOBBY_NAME)?, max: r.u8()? },
            5 => Event::Closed,
            6 => Event::Kicked,
            _ => return None,
        })
    }

    /// Bytes this event takes in a reliable part, its rseq and length included.
    pub fn wire_len(&self) -> usize {
        let mut w = Writer::new();
        self.write(&mut w);
        w.buf.len() + 4
    }
}

impl Packet {
    pub fn encode(&self) -> Result<Vec<u8>, EncodeError> {
        let mut w = Writer::new();
        w.u32(MAGIC);
        w.u16(PROTO);
        w.u8(self.msg.kind());
        w.u8(u8::from(!self.events.is_empty()));
        w.u32(self.header.session);
        w.u16(self.header.seq);
        w.u16(self.header.ack);
        w.u32(self.header.ack_bits);
        if !self.events.is_empty() {
            if self.events.len() > MAX_RELIABLE_IN_FLIGHT {
                return Err(EncodeError::TooLarge);
            }
            w.u8(self.events.len() as u8);
            for (rseq, ev) in &self.events {
                let mut body = Writer::new();
                ev.write(&mut body);
                w.u16(*rseq);
                w.u16(body.buf.len() as u16);
                w.buf.extend_from_slice(&body.buf);
            }
        }
        self.msg.write(&mut w);
        if w.buf.len() > MAX_PACKET {
            return Err(EncodeError::TooLarge);
        }
        Ok(w.buf)
    }

    /// `None` for anything that is not a whole, well-formed packet of this
    /// protocol: wrong magic or version, a bad length, trailing bytes.
    pub fn decode(data: &[u8]) -> Option<Packet> {
        if data.len() > MAX_PACKET || data.len() < HEADER_LEN {
            return None;
        }
        let mut r = Reader::new(data);
        if r.u32()? != MAGIC || r.u16()? != PROTO {
            return None;
        }
        let kind = r.u8()?;
        let flags = r.u8()?;
        let header = Header { session: r.u32()?, seq: r.u16()?, ack: r.u16()?, ack_bits: r.u32()? };
        let mut events = Vec::new();
        if flags & 1 != 0 {
            let n = r.u8()? as usize;
            if n == 0 || n > MAX_RELIABLE_IN_FLIGHT {
                return None;
            }
            for _ in 0..n {
                let rseq = r.u16()?;
                let len = r.u16()? as usize;
                let mut body = Reader::new(r.bytes(len)?);
                let ev = Event::read(&mut body)?;
                if body.left() != 0 {
                    return None;
                }
                events.push((rseq, ev));
            }
        }
        let msg = Message::read(kind, &mut r)?;
        if r.left() != 0 {
            return None;
        }
        Some(Packet { header, events, msg })
    }

    /// The protocol version a packet claims, if it is one of ours at all
    /// (so an old build can be told to update rather than ignored).
    pub fn peek_proto(data: &[u8]) -> Option<u16> {
        let mut r = Reader::new(data);
        (r.u32()? == MAGIC).then(|| r.u16()).flatten()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pose(x: f32) -> Pose {
        Pose { pos: [x, 2.0, 3.0], heading: 90.0, vel: [1.0, 0.0, 0.0], flags: 2, vehicle: 0xDEAD_BEEF_0000_0001, seat: 0 }
    }

    fn round_trip(msg: Message, events: Vec<(u16, Event)>) {
        let p = Packet { header: Header { session: 7, seq: 3, ack: 2, ack_bits: 5 }, events, msg };
        let bytes = p.encode().unwrap();
        assert_eq!(Packet::decode(&bytes).unwrap(), p);
    }

    #[test]
    fn every_message_and_event_round_trips() {
        round_trip(Message::Hello { version: 1, name: "Ana".into(), secret: 42 }, vec![]);
        round_trip(
            Message::Welcome { id: 2, host_us: 9, lobby: "Beach".into(), max: 8, players: vec![(1, "Host".into())] },
            vec![],
        );
        round_trip(Message::Refuse { reason: refuse::FULL, text: "full".into() }, vec![]);
        round_trip(Message::State { t_us: 5, pose: pose(1.0) }, vec![]);
        round_trip(Message::Snapshot { t_us: 5, entries: vec![(1, 10, pose(1.0)), (3, 0, pose(2.0))] }, vec![]);
        round_trip(Message::Ping { t0: 1 }, vec![]);
        round_trip(Message::Pong { t0: 1, t1: 2 }, vec![]);
        round_trip(Message::Bye, vec![]);
        round_trip(Message::Query { t0: 4 }, vec![]);
        round_trip(
            Message::Lobby { t0: 4, name: "Beach".into(), players: 2, max: 8, port: 47810, secret: 9, version: 1 },
            vec![],
        );
        round_trip(
            Message::Events,
            vec![
                (0, Event::Joined { id: 2, name: "Bo".into() }),
                (1, Event::Left { id: 2, reason: left::KICKED }),
                (2, Event::Look { id: 1, look: Look { model: 77, items: vec![(1, 2), (3, 4)] } }),
                (3, Event::Settings { name: "Beach".into(), max: 4 }),
                (4, Event::Closed),
                (5, Event::Kicked),
            ],
        );
    }

    #[test]
    fn damaged_or_foreign_packets_are_refused() {
        let p = Packet { header: Header::default(), events: vec![], msg: Message::Ping { t0: 1 } };
        let bytes = p.encode().unwrap();
        assert!(Packet::decode(&bytes[..bytes.len() - 1]).is_none(), "short");
        let mut long = bytes.clone();
        long.push(0);
        assert!(Packet::decode(&long).is_none(), "trailing bytes");
        let mut other = bytes.clone();
        other[0] ^= 1;
        assert!(Packet::decode(&other).is_none(), "not ours");
        let mut newer = bytes.clone();
        newer[4] = 9;
        assert!(Packet::decode(&newer).is_none());
        assert_eq!(Packet::peek_proto(&newer), Some(9));
        let mut bad_kind = bytes;
        bad_kind[6] = 200;
        assert!(Packet::decode(&bad_kind).is_none());
    }

    #[test]
    fn a_full_lobby_snapshot_fits_one_packet() {
        let entries = (0..MAX_PLAYERS).map(|i| (i, 0, pose(i as f32))).collect();
        let p = Packet { header: Header::default(), events: vec![], msg: Message::Snapshot { t_us: 0, entries } };
        assert!(p.encode().unwrap().len() <= MAX_PACKET);
    }
}
