//! Smooths another player's movement: their poses arrive 20 a second with
//! jitter and loss, and are shown `DELAY_US` behind the host's clock, between
//! the two poses around that moment. Past the newest pose it carries on along
//! the last velocity for at most `MAX_EXTRAPOLATION_US`, then holds.

use std::collections::VecDeque;

use crate::proto::Pose;

/// How far behind other players are shown (as VI:MP and ReVIved do, ~120 ms).
pub const DELAY_US: u64 = 120_000;
pub const MAX_EXTRAPOLATION_US: u64 = 250_000;
const KEEP: usize = 32;
/// Farther than this between two poses is a teleport: no sliding across the map.
const TELEPORT_M: f32 = 30.0;

#[derive(Default)]
pub struct Interp {
    samples: VecDeque<(u64, Pose)>,
}

fn lerp(a: f32, b: f32, t: f32) -> f32 {
    a + (b - a) * t
}

/// Shortest way round between two headings in degrees.
fn lerp_heading(a: f32, b: f32, t: f32) -> f32 {
    let d = ((b - a + 540.0) % 360.0) - 180.0;
    (a + d * t).rem_euclid(360.0)
}

fn dist(a: &Pose, b: &Pose) -> f32 {
    let d = [a.pos[0] - b.pos[0], a.pos[1] - b.pos[1], a.pos[2] - b.pos[2]];
    (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]).sqrt()
}

impl Interp {
    pub fn new() -> Self {
        Self::default()
    }

    /// A pose that happened at `t_us` on the host's clock. Out-of-order
    /// poses are placed by time; one already held is ignored.
    pub fn push(&mut self, t_us: u64, pose: Pose) {
        let at = self.samples.partition_point(|(t, _)| *t < t_us);
        if self.samples.get(at).is_some_and(|(t, _)| *t == t_us) {
            return;
        }
        self.samples.insert(at, (t_us, pose));
        while self.samples.len() > KEEP {
            self.samples.pop_front();
        }
    }

    pub fn newest(&self) -> Option<(u64, Pose)> {
        self.samples.back().copied()
    }

    /// The pose to show at `now_us` (host clock), `DELAY_US` behind it.
    pub fn sample(&mut self, now_us: u64) -> Option<Pose> {
        let t = now_us.saturating_sub(DELAY_US);
        // Drop what is wholly in the past, keeping one pose before `t`.
        while self.samples.len() > 2 && self.samples[1].0 <= t {
            self.samples.pop_front();
        }
        let (t0, a) = *self.samples.front()?;
        if t <= t0 {
            return Some(a);
        }
        if let Some(&(t1, b)) = self.samples.get(1) {
            if t <= t1 {
                if dist(&a, &b) > TELEPORT_M {
                    return Some(b);
                }
                let f = (t - t0) as f32 / (t1 - t0).max(1) as f32;
                let mut p = b;
                for i in 0..3 {
                    p.pos[i] = lerp(a.pos[i], b.pos[i], f);
                    p.vel[i] = lerp(a.vel[i], b.vel[i], f);
                }
                p.heading = lerp_heading(a.heading, b.heading, f);
                return Some(p);
            }
        }
        // Past the newest pose: carry on along its velocity, then hold.
        let (tn, last) = *self.samples.back()?;
        let ahead = (t.saturating_sub(tn)).min(MAX_EXTRAPOLATION_US) as f32 / 1e6;
        let mut p = last;
        for i in 0..3 {
            p.pos[i] += last.vel[i] * ahead;
        }
        Some(p)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(x: f32, vx: f32, heading: f32) -> Pose {
        Pose { pos: [x, 0.0, 0.0], vel: [vx, 0.0, 0.0], heading, ..Default::default() }
    }

    #[test]
    fn shows_between_the_poses_around_the_delayed_moment() {
        let mut i = Interp::new();
        i.push(1_000_000, at(0.0, 10.0, 350.0));
        i.push(1_100_000, at(1.0, 10.0, 10.0));
        let p = i.sample(1_050_000 + DELAY_US).unwrap();
        assert!((p.pos[0] - 0.5).abs() < 1e-4);
        assert!(p.heading.abs() < 1e-3 || (p.heading - 360.0).abs() < 1e-3, "350 to 10 goes through 0, not 180");
    }

    #[test]
    fn late_poses_are_placed_by_time_and_duplicates_ignored() {
        let mut i = Interp::new();
        i.push(200, at(2.0, 0.0, 0.0));
        i.push(100, at(1.0, 0.0, 0.0));
        i.push(100, at(9.0, 0.0, 0.0));
        assert_eq!(i.samples.iter().map(|s| s.0).collect::<Vec<_>>(), vec![100, 200]);
    }

    #[test]
    fn extrapolates_a_little_then_holds() {
        let mut i = Interp::new();
        i.push(0, at(0.0, 10.0, 0.0));
        let p = i.sample(DELAY_US + 100_000).unwrap();
        assert!((p.pos[0] - 1.0).abs() < 1e-3);
        let p = i.sample(DELAY_US + 5_000_000).unwrap();
        assert!((p.pos[0] - 2.5).abs() < 1e-3, "at most 250 ms ahead");
    }

    #[test]
    fn a_teleport_jumps_instead_of_sliding() {
        let mut i = Interp::new();
        i.push(0, at(0.0, 0.0, 0.0));
        i.push(100_000, at(500.0, 0.0, 0.0));
        assert_eq!(i.sample(50_000 + DELAY_US).unwrap().pos[0], 500.0);
    }
}
