//! Little-endian reading and writing with hard limits: every read is checked,
//! and a packet that runs short or carries a bad value is refused whole.

#[derive(Default)]
pub struct Writer {
    pub buf: Vec<u8>,
}

impl Writer {
    pub fn new() -> Self {
        Self { buf: Vec::with_capacity(256) }
    }
    pub fn u8(&mut self, v: u8) {
        self.buf.push(v);
    }
    pub fn u16(&mut self, v: u16) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }
    pub fn u32(&mut self, v: u32) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }
    pub fn u64(&mut self, v: u64) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }
    pub fn f32(&mut self, v: f32) {
        self.buf.extend_from_slice(&v.to_le_bytes());
    }
    /// A string cut at a character boundary to `max` bytes, with a length byte.
    pub fn str(&mut self, s: &str, max: usize) {
        let mut end = s.len().min(max.min(255));
        while !s.is_char_boundary(end) {
            end -= 1;
        }
        self.u8(end as u8);
        self.buf.extend_from_slice(&s.as_bytes()[..end]);
    }
}

pub struct Reader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    pub fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }
    pub fn left(&self) -> usize {
        self.data.len() - self.pos
    }
    pub fn bytes(&mut self, n: usize) -> Option<&'a [u8]> {
        let end = self.pos.checked_add(n)?;
        let out = self.data.get(self.pos..end)?;
        self.pos = end;
        Some(out)
    }
    pub fn u8(&mut self) -> Option<u8> {
        Some(self.bytes(1)?[0])
    }
    pub fn u16(&mut self) -> Option<u16> {
        Some(u16::from_le_bytes(self.bytes(2)?.try_into().ok()?))
    }
    pub fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes(self.bytes(4)?.try_into().ok()?))
    }
    pub fn u64(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.bytes(8)?.try_into().ok()?))
    }
    /// Finite floats only: NaN or infinity from a peer is refused.
    pub fn f32(&mut self) -> Option<f32> {
        let v = f32::from_le_bytes(self.bytes(4)?.try_into().ok()?);
        v.is_finite().then_some(v)
    }
    /// A string of at most `max` bytes that must be UTF-8 without control characters.
    pub fn str(&mut self, max: usize) -> Option<String> {
        let n = self.u8()? as usize;
        if n > max {
            return None;
        }
        let s = std::str::from_utf8(self.bytes(n)?).ok()?;
        (!s.chars().any(char::is_control)).then(|| s.to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strings_are_cut_and_checked() {
        let mut w = Writer::new();
        w.str("héllo", 2); // "h" + half of é: cut to "h"
        w.str("bad\u{7}", 10);
        let mut r = Reader::new(&w.buf);
        assert_eq!(r.str(24).as_deref(), Some("h"));
        assert_eq!(r.str(24), None, "control characters are refused");
    }

    #[test]
    fn short_reads_and_bad_floats_fail() {
        let mut r = Reader::new(&[1, 2, 3]);
        assert_eq!(r.u32(), None);
        let nan = f32::NAN.to_le_bytes();
        assert_eq!(Reader::new(&nan).f32(), None);
    }
}
