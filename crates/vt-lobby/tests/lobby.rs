//! Real lobbies over this machine's loopback: one host, several players.

use std::{net::Ipv4Addr, thread::sleep, time::Duration};

use vt_lobby::{Client, ClientEvent, Host, HostEvent, JoinCode, Scanner, HOST_ID};
use vt_net::proto::left;
use vt_net::{Look, Pose};

struct World {
    now: u64,
    host: Host,
    host_events: Vec<HostEvent>,
    clients: Vec<(Client, Vec<ClientEvent>)>,
}

impl World {
    fn new(max: u8, visible: bool) -> Self {
        // Each test gets its own port so they can run side by side.
        let host = Host::open("Host", "Beach", max, visible, Some(free_port()), 42).unwrap();
        Self { now: 1_000_000, host, host_events: Vec::new(), clients: Vec::new() }
    }

    fn code(&self) -> JoinCode {
        JoinCode { addr: std::net::SocketAddrV4::new(Ipv4Addr::LOCALHOST, self.host.port()), secret: self.host.secret() }
    }

    fn join(&mut self, name: &str) -> usize {
        let code = self.code();
        self.join_with(name, code)
    }

    fn join_with(&mut self, name: &str, code: JoinCode) -> usize {
        let c = Client::join(code.addr.into(), code.secret, name, self.now).unwrap();
        self.clients.push((c, Vec::new()));
        self.clients.len() - 1
    }

    /// Runs everyone for `ms` of time, 10 ms a step.
    fn run(&mut self, ms: u64) {
        for _ in 0..ms / 10 {
            self.now += 10_000;
            self.host_events.extend(self.host.poll(self.now));
            for (c, events) in &mut self.clients {
                events.extend(c.poll(self.now));
            }
            sleep(Duration::from_micros(300));
        }
    }

    fn ended(&self, i: usize) -> Option<String> {
        self.clients[i].1.iter().find_map(|e| match e {
            ClientEvent::Ended { reason } => Some(reason.clone()),
            _ => None,
        })
    }
}

fn free_port() -> u16 {
    std::net::UdpSocket::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port()
}

fn at(x: f32) -> Pose {
    Pose { pos: [x, 10.0, 0.0], heading: 45.0, vel: [0.0; 3], ..Default::default() }
}

#[test]
fn players_join_and_see_each_other_move() {
    let mut w = World::new(8, false);
    w.host.set_pose(at(100.0));
    let a = w.join("Ana");
    w.run(300);
    let b = w.join("Bo");
    w.run(300);
    assert_eq!(w.clients[a].0.id(), Some(2));
    assert_eq!(w.clients[b].0.id(), Some(3));
    assert!(w.clients[a].1.contains(&ClientEvent::PlayerJoined { id: 3, name: "Bo".into() }));
    assert!(w.clients[b].1.contains(&ClientEvent::PlayerJoined { id: HOST_ID, name: "Host".into() }));
    assert!(w.clients[b].1.contains(&ClientEvent::PlayerJoined { id: 2, name: "Ana".into() }));
    assert_eq!(w.host.players().len(), 2);

    w.clients[a].0.set_pose(at(5.0));
    w.clients[b].0.set_pose(at(7.0));
    w.run(600);
    let now = w.now;
    let seen_by_b = w.clients[b].0.poses(now);
    let ana = seen_by_b.iter().find(|(id, _)| *id == 2).expect("Bo sees Ana");
    assert!((ana.1.pos[0] - 5.0).abs() < 0.01);
    let host = seen_by_b.iter().find(|(id, _)| *id == HOST_ID).expect("Bo sees the host");
    assert!((host.1.pos[0] - 100.0).abs() < 0.01);
    let seen_by_host = w.host.poses(now);
    assert_eq!(seen_by_host.len(), 2);
    assert!(w.clients[a].0.rtt_ms().is_some(), "clock synced by pings");
}

#[test]
fn the_player_limit_counts_the_host() {
    let mut w = World::new(2, false);
    let a = w.join("Ana");
    w.run(200);
    let b = w.join("Bo");
    w.run(300);
    assert!(w.clients[a].0.id().is_some());
    assert_eq!(w.ended(b).as_deref(), Some("The lobby is full"));

    // Raising the limit lets the next one in, and players are told.
    w.host.set_max(3);
    let c = w.join("Cy");
    w.run(400);
    assert!(w.clients[c].0.id().is_some());
    assert!(w.clients[a].1.iter().any(|e| matches!(e, ClientEvent::Settings { max: 3, .. })));
}

#[test]
fn a_wrong_code_is_turned_away() {
    let mut w = World::new(4, false);
    let mut code = w.code();
    code.secret ^= 1;
    let a = w.join_with("Ana", code);
    w.run(300);
    assert_eq!(w.ended(a).as_deref(), Some("That code is not for this lobby"));
}

#[test]
fn the_host_removes_a_player_who_cannot_come_back() {
    let mut w = World::new(4, false);
    let a = w.join("Ana");
    let b = w.join("Bo");
    w.run(300);
    let ana = w.clients[a].0.id().unwrap();
    assert!(w.host.kick(ana, w.now));
    w.run(300);
    assert_eq!(w.ended(a).as_deref(), Some("The host removed you from the lobby."));
    assert!(w.clients[b].1.contains(&ClientEvent::PlayerLeft { id: ana, reason: left::KICKED }));
    assert_eq!(w.host.players().len(), 1);
}

#[test]
fn a_player_leaves_and_the_host_closes() {
    let mut w = World::new(4, false);
    let a = w.join("Ana");
    let b = w.join("Bo");
    w.run(300);
    let ana = w.clients[a].0.id().unwrap();
    w.clients[a].0.leave();
    w.run(300);
    assert!(w.host_events.contains(&HostEvent::Left { id: ana, reason: left::LEFT }));
    assert!(w.clients[b].1.contains(&ClientEvent::PlayerLeft { id: ana, reason: left::LEFT }));

    w.host.close();
    w.run(300);
    assert_eq!(w.ended(b).as_deref(), Some("The host closed the lobby."));
}

#[test]
fn looks_reach_everyone_including_late_joiners() {
    let mut w = World::new(4, false);
    let host_look = Look { model: 0xAAAA, items: vec![(1, 0), (2, 3)] };
    w.host.set_look(host_look.clone());
    let a = w.join("Ana");
    let ana_look = Look { model: 0xBBBB, items: vec![(9, 9)] };
    w.clients[a].0.set_look(ana_look.clone());
    w.run(400);
    let ana = w.clients[a].0.id().unwrap();
    assert!(w.clients[a].1.contains(&ClientEvent::Look { id: HOST_ID, look: host_look.clone() }));
    assert!(w.host_events.contains(&HostEvent::Look { id: ana, look: ana_look.clone() }));

    let b = w.join("Bo");
    w.run(400);
    assert!(w.clients[b].1.contains(&ClientEvent::Look { id: HOST_ID, look: host_look }));
    assert!(w.clients[b].1.contains(&ClientEvent::Look { id: ana, look: ana_look }));
}

#[test]
fn a_silent_player_times_out() {
    let mut w = World::new(4, false);
    let a = w.join("Ana");
    w.run(300);
    let ana = w.clients[a].0.id().unwrap();
    // Ana's game stops: only the host runs on.
    for _ in 0..1100 {
        w.now += 10_000;
        w.host_events.extend(w.host.poll(w.now));
    }
    assert!(w.host_events.contains(&HostEvent::Left { id: ana, reason: left::TIMED_OUT }));
}

#[test]
fn visible_lobbies_answer_a_scan_and_hidden_ones_do_not() {
    let shown = Host::open("Host", "Shown", 4, true, None, 1);
    let hidden = Host::open("Host", "Hidden", 4, false, None, 2);
    let (Ok(mut shown), Ok(mut hidden)) = (shown, hidden) else {
        eprintln!("lobby ports busy here: skipped");
        return;
    };
    let mut scan = Scanner::new().unwrap();
    scan.ask(0, &[Ipv4Addr::LOCALHOST]);
    let mut found = Vec::new();
    for _ in 0..50 {
        shown.poll(0);
        hidden.poll(0);
        sleep(Duration::from_millis(2));
        found = scan.poll().values().cloned().collect();
        if !found.is_empty() {
            sleep(Duration::from_millis(5));
            shown.poll(0);
            hidden.poll(0);
            found = scan.poll().values().cloned().collect();
            break;
        }
    }
    assert!(found.iter().any(|l| l.name == "Shown" && l.compatible && l.code.secret == shown.secret()));
    assert!(!found.iter().any(|l| l.name == "Hidden"));
}
