//! Join codes: the host's address, port and the lobby's secret, written as
//! 16 characters (`ABCD-EFGH-JKMN-PQRS`) of Crockford's base-32, which leaves
//! out letters that look like digits. Reading forgives case, dashes, spaces,
//! and O for 0, I and L for 1.
//!
//! A code carries the host's address: whoever has it can reach that PC.

use std::net::{Ipv4Addr, SocketAddrV4};

const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct JoinCode {
    pub addr: SocketAddrV4,
    pub secret: u32,
}

impl JoinCode {
    pub fn to_text(self) -> String {
        let mut bytes = Vec::with_capacity(10);
        bytes.extend_from_slice(&self.addr.ip().octets());
        bytes.extend_from_slice(&self.addr.port().to_be_bytes());
        bytes.extend_from_slice(&self.secret.to_be_bytes());
        // 80 bits: 16 characters of 5 bits.
        let mut bits: u128 = 0;
        for b in &bytes {
            bits = bits << 8 | *b as u128;
        }
        let mut out = String::with_capacity(19);
        for i in 0..16 {
            if i > 0 && i % 4 == 0 {
                out.push('-');
            }
            let v = (bits >> (75 - 5 * i)) & 31;
            out.push(ALPHABET[v as usize] as char);
        }
        out
    }

    pub fn parse(text: &str) -> Option<JoinCode> {
        let mut bits: u128 = 0;
        let mut count = 0;
        for c in text.chars() {
            let c = c.to_ascii_uppercase();
            let c = match c {
                '-' | ' ' => continue,
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            };
            let v = ALPHABET.iter().position(|a| *a as char == c)?;
            bits = bits << 5 | v as u128;
            count += 1;
            if count > 16 {
                return None;
            }
        }
        if count != 16 {
            return None;
        }
        let b: Vec<u8> = (0..10).rev().map(|i| (bits >> (8 * i)) as u8).collect();
        let ip = Ipv4Addr::new(b[0], b[1], b[2], b[3]);
        let port = u16::from_be_bytes([b[4], b[5]]);
        let secret = u32::from_be_bytes([b[6], b[7], b[8], b[9]]);
        (port != 0 && !ip.is_unspecified()).then_some(JoinCode { addr: SocketAddrV4::new(ip, port), secret })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes_round_trip_and_forgive_typing() {
        let code = JoinCode { addr: "192.168.1.20:47810".parse().unwrap(), secret: 0xDEAD_BEEF };
        let text = code.to_text();
        assert_eq!(text.len(), 19);
        assert_eq!(JoinCode::parse(&text), Some(code));
        let typed = text.to_lowercase().replace('-', " ").replace('0', "o").replace('1', "l");
        assert_eq!(JoinCode::parse(&typed), Some(code));
        assert_eq!(JoinCode::parse(&text[..text.len() - 1]), None);
        assert_eq!(JoinCode::parse("UUUU-UUUU-UUUU-UUUU"), None, "U is not in the alphabet");
    }
}
