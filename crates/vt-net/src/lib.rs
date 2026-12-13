//! VIbe Together's network layer, with no I/O of its own: the wire format
//! (`proto`), one end of a link with acks and reliable events (`Connection`),
//! clock sync from pings (`ClockSync`) and smoothing of other players'
//! movement (`Interp`). Callers own the socket and pass times in µs.
//!
//! `seq`, `clock` and `conn` are adapted from ReVIvedMP's `revived-net`
//! (GPL-3.0-or-later); see NOTICE.md.

mod clock;
mod codec;
mod conn;
mod interp;
pub mod proto;
mod seq;

pub use clock::{ClockSync, Sample};
pub use codec::{Reader, Writer};
pub use conn::{Connection, Received, Stats};
pub use interp::{Interp, DELAY_US, MAX_EXTRAPOLATION_US};
pub use proto::{Event, Header, Look, Message, Packet, Pose, MAX_PACKET, MAX_RELIABLE_IN_FLIGHT, PROTO};
pub use seq::{seq_diff, seq_newer};
