//! VIbe Together's lobbies. One player's game holds the lobby (`Host`); the
//! others join it (`Client`) with a join code or from the lobbies a `Scanner`
//! finds on the local network. Nothing here reads a clock or sleeps: callers
//! poll with the time in µs.

mod client;
mod code;
mod host;
mod scan;

pub use client::{Client, ClientEvent};
pub use code::JoinCode;
pub use host::{Host, HostEvent, HOST_ID, PORTS};
pub use scan::{FoundLobby, Scanner};

/// Another player in the lobby, as the phone lists them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Remote {
    pub id: u8,
    pub name: String,
    pub rtt_ms: Option<u32>,
}

/// Movement goes out 20 times a second.
pub const SEND_EVERY_US: u64 = 50_000;
pub const PING_EVERY_US: u64 = 1_000_000;
/// A player or host not heard from for this long is gone.
pub const TIMEOUT_US: u64 = 10_000_000;
const HELLO_LIMIT_PER_ADDR: u32 = 5;

/// This PC's address on the network it reaches others by: the one its
/// outgoing traffic would use. Nothing is sent to find it.
pub fn local_ipv4() -> Option<std::net::Ipv4Addr> {
    let socket = std::net::UdpSocket::bind(("0.0.0.0", 0)).ok()?;
    socket.connect(("192.0.2.1", 9)).ok()?;
    match socket.local_addr().ok()? {
        std::net::SocketAddr::V4(a) if !a.ip().is_unspecified() => Some(*a.ip()),
        _ => None,
    }
}
