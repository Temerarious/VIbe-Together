//! Finds lobbies on the local network (or a virtual one such as a VPN that
//! carries broadcasts): asks every lobby port on the broadcast address and
//! lists the hosts that answer. Hidden lobbies do not answer.

use std::{
    collections::BTreeMap,
    io,
    net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket},
};

use vt_net::{Message, Packet, PROTO};

use crate::host::PORTS;
use crate::JoinCode;

#[derive(Clone, Debug, PartialEq)]
pub struct FoundLobby {
    pub name: String,
    pub players: u8,
    pub max: u8,
    pub code: JoinCode,
    /// Another version of VIbe Together: shown, but it cannot be joined.
    pub compatible: bool,
}

pub struct Scanner {
    socket: UdpSocket,
    found: BTreeMap<SocketAddrV4, FoundLobby>,
}

impl Scanner {
    pub fn new() -> io::Result<Self> {
        let socket = UdpSocket::bind(("0.0.0.0", 0))?;
        socket.set_broadcast(true)?;
        socket.set_nonblocking(true)?;
        Ok(Self { socket, found: BTreeMap::new() })
    }

    /// Asks again; answers come in through `poll`. `extra` adds addresses to
    /// ask directly (this PC, for a lobby hosted on it).
    pub fn ask(&mut self, now_us: u64, extra: &[Ipv4Addr]) {
        self.found.clear();
        let packet = Packet { header: Default::default(), events: Vec::new(), msg: Message::Query { t0: now_us } };
        let Ok(bytes) = packet.encode() else { return };
        for port in PORTS {
            let _ = self.socket.send_to(&bytes, (Ipv4Addr::BROADCAST, port));
            for ip in extra {
                let _ = self.socket.send_to(&bytes, (*ip, port));
            }
        }
    }

    pub fn poll(&mut self) -> &BTreeMap<SocketAddrV4, FoundLobby> {
        let mut buf = [0u8; 1500];
        loop {
            match self.socket.recv_from(&mut buf) {
                Ok((n, SocketAddr::V4(from))) => {
                    let Some(packet) = Packet::decode(&buf[..n]) else { continue };
                    if let Message::Lobby { name, players, max, port, secret, version, .. } = packet.msg {
                        let addr = SocketAddrV4::new(*from.ip(), port);
                        self.found.insert(
                            addr,
                            FoundLobby { name, players, max, code: JoinCode { addr, secret }, compatible: version == PROTO },
                        );
                    }
                }
                Ok(_) => continue,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(e) if e.kind() == io::ErrorKind::ConnectionReset => continue,
                Err(_) => break,
            }
        }
        &self.found
    }
}
