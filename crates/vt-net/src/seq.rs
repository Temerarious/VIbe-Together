//! Wrapping sequence numbers (u16).
//!
//! Adapted from ReVIvedMP (crates/revived-net/src/seq.rs, commit 60ea182),
//! GPL-3.0-or-later, Copyright (c) the ReVIvedMP contributors.

/// Signed distance from `b` to `a`: positive if `a` is newer than `b`, wrapping at u16.
pub fn seq_diff(a: u16, b: u16) -> i32 {
    a.wrapping_sub(b) as i16 as i32
}

/// True if `a` is newer than `b`.
pub fn seq_newer(a: u16, b: u16) -> bool {
    seq_diff(a, b) > 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wraps() {
        assert!(seq_newer(1, 0));
        assert!(seq_newer(0, u16::MAX));
        assert!(!seq_newer(u16::MAX, 0));
        assert_eq!(seq_diff(3, 65534), 5);
    }
}
