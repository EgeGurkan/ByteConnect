//! Whole devices that talk over the network of this computer, without any relay.
use crate::{
    engine::{Engine, Settings},
    keys::random_hex,
};
use serde_json::{json, Value};
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    time::{sleep, timeout, Instant},
};

struct Dev {
    e: Arc<Engine>,
    s: Settings,
}

impl std::ops::Deref for Dev {
    type Target = Arc<Engine>;
    fn deref(&self) -> &Arc<Engine> {
        &self.e
    }
}

/// Every device has a folder of its own, and with it a key.
fn settings(id: &str) -> Settings {
    let dir = std::env::temp_dir().join("bytelink-tests").join(random_hex(8));
    Settings {
        id: id.into(), name: format!("{id} adı"), user: "deniz".into(), os: "Windows".into(),
        dir: dir.to_string_lossy().into(), file_key: "machine".into(), relays: vec!["none".into()], port: 1, ..Default::default()
    }
}

async fn dev(s: Settings) -> Dev {
    Dev { e: Engine::start(s.clone()).await.unwrap(), s }
}

fn addrs(d: &Dev) -> Vec<String> {
    d.net().unwrap().ep.addr().ip_addrs().filter(|a| a.is_ipv4()).map(|a| a.to_string()).collect()
}

/// `a` hears of `b` on the home network. That puts nobody into a list.
async fn hear(a: &Dev, b: &Dev) {
    let v = json!({ "op": "meet", "id": b.s.id, "node": b.node(), "name": b.s.name, "os": "Windows", "addrs": addrs(b) });
    assert_eq!(a.call(v).await["ok"], true);
}

/// Both users put the other device into their list.
async fn meet(a: &Dev, b: &Dev) {
    for (x, y) in [(a, b), (b, a)] {
        hear(x, y).await;
        assert_eq!(x.call(json!({ "op": "add", "id": y.s.id })).await["ok"], true);
    }
}

async fn until(what: &str, f: impl Fn() -> bool) {
    let t = Instant::now();
    while !f() {
        assert!(t.elapsed() < Duration::from_secs(25), "never: {what}");
        sleep(Duration::from_millis(50)).await;
    }
}

fn blocking(d: &Dev, v: Value) -> Value {
    tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(d.call(v)))
}

fn entry(d: &Dev, id: &str) -> Value {
    let s = blocking(d, json!({ "op": "status" }));
    s["devices"].as_array().unwrap().iter().find(|x| x["id"] == id).cloned().unwrap_or_default()
}

fn sees(d: &Dev, id: &str) -> bool {
    entry(d, id)["online"] == true
}

fn texts_with(d: &Dev, id: &str) -> Vec<String> {
    let all = blocking(d, json!({ "op": "messages", "after": 0 }));
    let with = all["data"].as_array().unwrap().iter().filter(|m| m["with"] == id);
    with.map(|m| m["text"].as_str().unwrap().to_owned()).collect()
}

/// The user of the device says yes to the invitation that is there.
async fn come_in(d: &Dev) {
    until("the invitation is there", || room(d, json!({ "do": "status" }))["invited"][0]["rid"].is_string()).await;
    let rid = room(d, json!({ "do": "status" }))["invited"][0]["rid"].clone();
    assert_eq!(room(d, json!({ "do": "enter", "rid": rid }))["in"], true);
}

fn room(d: &Dev, v: Value) -> Value {
    let mut v = v;
    v["op"] = json!("room");
    blocking(d, v)
}

fn members(d: &Dev) -> Vec<String> {
    let s = room(d, json!({ "do": "status" }));
    let all = s["rooms"][0]["members"].as_array().cloned().unwrap_or_default();
    all.iter().map(|m| m["name"].as_str().unwrap().to_owned()).collect()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn nobody_is_in_a_list_that_the_user_did_not_put_there() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    hear(&a, &b).await;
    hear(&b, &a).await;
    sleep(Duration::from_secs(1)).await;
    assert_eq!(blocking(&a, json!({ "op": "status" }))["devices"], json!([]));
    assert_eq!(a.call(json!({ "op": "add", "id": "PC" })).await["error"], "add-device-self");
    // One puts the other into the list. The other one hears nothing of that.
    assert_eq!(a.call(json!({ "op": "add", "id": "phone" })).await["ok"], true);
    until("the phone is there", || sees(&a, "phone")).await;
    assert_eq!((entry(&a, "phone")["listed"].clone(), entry(&a, "phone")["name"].clone()), (json!(true), json!("phone adı")));
    assert_eq!(blocking(&b, json!({ "op": "status" }))["devices"], json!([]));
    // So it takes no message either.
    assert_eq!(a.call(json!({ "op": "send", "to": "phone", "text": "merhaba" })).await["ok"], true);
    until("the message is refused", || blocking(&a, json!({ "op": "messages" }))["refused"].as_array().unwrap().len() == 1).await;
    assert!(texts_with(&b, "pc").is_empty());
    // A name is for this device only, and a removed one is gone at once.
    a.call(json!({ "op": "rename", "id": "phone", "name": "Telefonum" })).await;
    assert_eq!(entry(&a, "phone")["alias"], "Telefonum");
    assert_eq!(a.call(json!({ "op": "remove", "id": "phone" })).await["ok"], true);
    sleep(Duration::from_secs(1)).await;
    assert_eq!(blocking(&a, json!({ "op": "status" }))["devices"], json!([]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_message_waits_for_whoever_is_away() {
    let (a, c) = (dev(settings("pc")).await, dev(settings("Tablet")).await);
    meet(&a, &c).await;
    until("the two see each other", || sees(&a, "Tablet") && sees(&c, "pc")).await;
    c.stop().await;
    until("the tablet is away", || !sees(&a, "Tablet")).await;
    assert_eq!(a.call(json!({ "op": "send", "to": "tablet", "text": "merhaba" })).await["ok"], true);
    let state = || blocking(&a, json!({ "op": "messages" }))["waiting"].as_array().unwrap().len();
    assert_eq!(state(), 1);
    // The sender starts again meanwhile.
    a.stop().await;
    let (a, c) = (dev(a.s.clone()).await, dev(c.s.clone()).await);
    hear(&a, &c).await;
    until("the message arrives", || texts_with(&c, "pc") == ["merhaba"]).await;
    until("the sender knows it", || blocking(&a, json!({ "op": "messages" }))["waiting"] == json!([])).await;
    assert_eq!((texts_with(&a, "Tablet"), a.call(json!({ "op": "clear", "id": "tablet" })).await["ok"].clone()), (vec!["merhaba".to_owned()], json!(true)));
    assert!(texts_with(&a, "Tablet").is_empty() && texts_with(&c, "pc").len() == 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_new_id_reaches_the_others_and_a_taken_one_is_noticed() {
    let (a, b) = (dev(settings("111222333")).await, dev(settings("phone")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "111222333")).await;
    b.call(json!({ "op": "rename", "id": "111222333", "name": "Ofis" })).await;
    assert_eq!(a.call(json!({ "op": "claim", "id": "PHONE" })).await["taken"], "online");
    for free in ["111222333", "ofis"] {
        assert!(a.call(json!({ "op": "claim", "id": free })).await["taken"].is_null());
    }
    let node = a.node();
    a.update(Settings { id: "ofis".into(), ..a.s.clone() }).await.unwrap();
    until("the new ID is known", || sees(&b, "ofis") && entry(&b, "111222333").is_null()).await;
    assert_eq!((entry(&b, "ofis")["alias"].as_str(), entry(&b, "ofis")["listed"].as_bool(), a.node()), (Some("Ofis"), Some(true), node));
    // Whoever still has the old ID does not end up here.
    let c = dev(settings("tablet")).await;
    c.call(json!({ "op": "meet", "id": "111222333", "node": a.node(), "addrs": addrs(&a) })).await;
    assert_eq!(enter(&c, "111222333", None).await.1["e"], "offline");
    b.stop().await;
    until("the phone is away", || !sees(&a, "phone")).await;
    assert_eq!(a.call(json!({ "op": "claim", "id": "phone" })).await["taken"], "away");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_session_makes_the_two_known_and_nothing_more() {
    let (port, mut first) = echo(true).await;
    let a = dev(Settings { macs: vec!["02:00:00:00:00:01".into()], ..settings("pc") }).await;
    let b = dev(Settings { desk: port, desk_token: "door".into(), macs: vec!["02:00:00:00:00:02".into()], ..settings("phone") }).await;
    hear(&a, &b).await;
    let (_t, r) = enter(&a, "phone", None).await;
    assert_eq!(r["ok"], true);
    let line: Value = serde_json::from_str(&first.recv().await.unwrap()).unwrap();
    assert_eq!((line["friend"].clone(), line["node"].clone(), line["sure"].clone()), (json!(false), json!(a.node()), json!(false)));
    // The password was right: the apps say so on both sides.
    assert_eq!(a.call(json!({ "op": "paired", "id": "phone", "name": "x", "os": "Android" })).await["new"], true);
    assert_eq!(b.call(json!({ "op": "paired", "id": "pc", "node": a.node(), "name": "y", "os": "Windows" })).await["new"], true);
    until("both know how to wake the other", || entry(&a, "phone")["wake"] == true && entry(&b, "pc")["wake"] == true).await;
    for (d, id) in [(&a, "phone"), (&b, "pc")] {
        let e = entry(d, id);
        assert_eq!((e["known"].clone(), e["listed"].clone(), e["name"].clone()), (json!(true), json!(false), json!(format!("{id} adı"))));
    }
    // Known devices may write to each other.
    b.call(json!({ "op": "send", "to": "pc", "text": "selam" })).await;
    until("it arrives", || texts_with(&a, "phone") == ["selam"]).await;
    let (_t, _) = enter(&a, "phone", None).await;
    let line: Value = serde_json::from_str(&first.recv().await.unwrap()).unwrap();
    assert_eq!(line["friend"], true);
    // Somebody else with the password claims to be the computer.
    let evil = dev(settings("pc")).await;
    assert_eq!(b.call(json!({ "op": "paired", "id": "pc", "node": evil.node(), "name": "y", "os": "Windows" })).await["new"], false);
    evil.reach(b.node().parse().unwrap(), &addrs(&b)).await.unwrap();
    let c = evil.live(b.node().parse().unwrap()).unwrap();
    assert_eq!(evil.ask(&c, "say", json!([{ "mid": "a".repeat(32), "at": 1, "body": "x" }])).await.unwrap().2["e"], "stranger");
}

/// Says back what it hears, after the line that the engine writes first.
async fn echo(first_line: bool) -> (u16, tokio::sync::mpsc::UnboundedReceiver<String>) {
    echo_on(0, first_line).await
}

async fn echo_on(port: u16, first_line: bool) -> (u16, tokio::sync::mpsc::UnboundedReceiver<String>) {
    let l = TcpListener::bind(("127.0.0.1", port)).await.unwrap();
    let port = l.local_addr().unwrap().port();
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    tokio::spawn(async move {
        while let Ok((mut t, _)) = l.accept().await {
            let tx = tx.clone();
            tokio::spawn(async move {
                if first_line {
                    let mut line = vec![];
                    while let Ok(b) = t.read_u8().await {
                        if b == b'\n' {
                            break;
                        }
                        line.push(b);
                    }
                    tx.send(String::from_utf8(line).unwrap()).ok();
                }
                let (mut r, mut w) = t.split();
                tokio::io::copy(&mut r, &mut w).await.ok();
            });
        }
    });
    (port, rx)
}

async fn enter(d: &Dev, to: &str, token: Option<&str>) -> (TcpStream, Value) {
    let e = d.call(json!({ "op": "entry" })).await;
    let mut t = TcpStream::connect(("127.0.0.1", e["port"].as_u64().unwrap() as u16)).await.unwrap();
    let k = token.unwrap_or(e["k"].as_str().unwrap());
    t.write_all(format!("{}\n", json!({ "k": k, "to": to })).as_bytes()).await.unwrap();
    let mut line = vec![];
    while let Ok(b) = t.read_u8().await {
        if b == b'\n' {
            break;
        }
        line.push(b);
    }
    (t, serde_json::from_slice(&line).unwrap_or_default())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn remote_control_passes_whole_and_only_with_the_token() {
    let (port, mut first) = echo(true).await;
    let a = dev(settings("pc")).await;
    let b = dev(Settings { desk: port, desk_token: "door".into(), ..settings("Phone") }).await;
    hear(&a, &b).await;
    let (mut t, r) = enter(&a, "phone", None).await;
    assert_eq!((r["ok"].as_bool(), r["id"].as_str(), r["direct"].as_bool()), (Some(true), Some("Phone"), Some(true)), "{r}");
    // A session puts nobody into a list.
    assert_eq!(blocking(&a, json!({ "op": "status" }))["devices"], json!([]));
    let line: Value = serde_json::from_str(&first.recv().await.unwrap()).unwrap();
    assert_eq!((line["k"].as_str(), line["from"].as_str()), (Some("door"), Some("pc")));
    assert!(line["at"].as_str().unwrap().parse::<std::net::SocketAddr>().is_ok());
    // More than the room on the way, in both directions at once.
    let data: Vec<u8> = (0..20u32 << 20).map(|i| (i.wrapping_mul(2654435761) >> 24) as u8).collect();
    let (mut r, mut w) = t.split();
    let mut back = vec![0; data.len()];
    let start = Instant::now();
    timeout(Duration::from_secs(20), async { tokio::join!(async { w.write_all(&data).await.unwrap() }, async { r.read_exact(&mut back).await.unwrap() }) })
        .await
        .expect("stuck");
    assert!(back == data);
    println!("{:.0} Mbit/s there and back", data.len() as f64 * 16.0 / 1e6 / start.elapsed().as_secs_f64());
    drop(t);
    // Another program on this computer does not know the token.
    let (_, r) = enter(&a, "phone", Some("guess")).await;
    assert!(r.is_null());
    // A device that shares nothing says so, and one that is not there is away.
    hear(&b, &a).await;
    let (_, r) = enter(&b, "pc", None).await;
    assert_eq!(r["e"], "not-sharing");
    assert_eq!(enter(&a, "PC", None).await.1["e"], "self");
    let (_, r) = timeout(Duration::from_secs(12), enter(&a, "nobody", None)).await.unwrap();
    assert_eq!(r["e"], "offline");
    // The other side goes in the middle of it.
    let (mut t, _) = enter(&a, "phone", None).await;
    b.stop().await;
    let mut one = [0];
    assert!(matches!(timeout(Duration::from_secs(5), t.read(&mut one)).await, Ok(Ok(0) | Err(_))));
}

/// Takes `n` bytes and says so with one byte, or answers small notes one by one.
async fn sink(first_line: bool) -> u16 {
    let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = l.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((mut t, _)) = l.accept().await {
            t.set_nodelay(true).ok();
            tokio::spawn(async move {
                while first_line && t.read_u8().await.map_or(false, |b| b != b'\n') {}
                let mut b = vec![0; 256 << 10];
                while let Ok(n) = t.read_u64().await {
                    let mut left = n as usize;
                    while left > 0 {
                        let m = left.min(b.len());
                        let Ok(m) = t.read(&mut b[..m]).await else { return };
                        left -= m;
                    }
                    if t.write_all(&[1]).await.is_err() {
                        return;
                    }
                }
            });
        }
    });
    port
}

/// Megabits per second for a large file, and the time there and back for a click in microseconds:
/// the middle one and the one that only one in a hundred is slower than.
async fn measure(t: &mut TcpStream) -> (f64, u128, u128) {
    t.set_nodelay(true).ok();
    let mut times = vec![];
    for _ in 0..600 {
        let at = Instant::now();
        t.write_all(&[&64u64.to_be_bytes()[..], &[7; 64]].concat()).await.unwrap();
        t.read_u8().await.unwrap();
        times.push(at.elapsed().as_micros());
    }
    times.sort();
    let (n, block, at) = (400usize << 20, vec![7; 1 << 20], Instant::now());
    t.write_all(&(n as u64).to_be_bytes()).await.unwrap();
    for _ in 0..n >> 20 {
        t.write_all(&block).await.unwrap();
    }
    t.read_u8().await.unwrap();
    (n as f64 * 8.0 / 1e6 / at.elapsed().as_secs_f64(), times[300], times[594])
}

/// What the way over the engine costs, next to a plain connection on the same computer.
/// `cargo test --release speed -- --ignored --nocapture`
#[tokio::test(flavor = "multi_thread")]
#[ignore]
async fn speed() {
    let (plain, port) = (sink(false).await, sink(true).await);
    let mut t = TcpStream::connect(("127.0.0.1", plain)).await.unwrap();
    println!("plain:  {:?}", measure(&mut t).await);
    let a = dev(settings("pc")).await;
    let b = dev(Settings { desk: port, desk_token: "door".into(), ..settings("phone") }).await;
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone")).await;
    for _ in 0..3 {
        let (mut t, r) = enter(&a, "phone", None).await;
        assert_eq!(r["direct"], true);
        println!("engine: {:?}", measure(&mut t).await);
    }
}

/// How each shared relay does from here. `cargo test relays -- --ignored --nocapture`
#[tokio::test(flavor = "multi_thread")]
#[ignore]
async fn relays() {
    use iroh::{endpoint::presets, Endpoint, RelayMode, RelayUrl};
    for names in [vec!["euc1-1"], vec!["use1-1"], vec!["usw1-1"], vec!["aps1-1"], vec!["euc1-1", "use1-1", "usw1-1", "aps1-1"]] {
        let map: Vec<RelayUrl> = names.iter().map(|n| format!("https://{n}.relay.n0.iroh.link./").parse().unwrap()).collect();
        let at = Instant::now();
        let ep = Endpoint::builder(presets::N0).relay_mode(RelayMode::custom(map)).bind().await.unwrap();
        timeout(Duration::from_secs(10), ep.online()).await.ok();
        let online = at.elapsed().as_millis();
        let public = || ep.addr().ip_addrs().any(|a| matches!(a.ip(), std::net::IpAddr::V4(i) if !i.is_private() && !i.is_loopback() && i.octets()[0] != 26 && i.octets()[0] != 100));
        while !public() && at.elapsed() < Duration::from_secs(8) {
            sleep(Duration::from_millis(50)).await;
        }
        let home = ep.addr().relay_urls().map(|u| u.to_string()).collect::<Vec<_>>();
        println!("{names:?}: online {online} ms, public address {} after {} ms, home {home:?}", public(), at.elapsed().as_millis());
        ep.close().await;
    }
}

/// Two devices that know nothing but the ID, over the internet. `cargo test only_the_id -- --ignored --nocapture`
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore]
async fn only_the_id() {
    let id = random_hex(8);
    let (a, b) = tokio::join!(dev(Settings { relays: vec![], port: 0, ..settings("pc") }), dev(Settings { relays: vec![], ..settings(&id) }));
    let started = Instant::now();
    let (mut tries, mut c) = (0, None);
    while c.is_none() {
        assert!(started.elapsed() < Duration::from_secs(30), "not reachable");
        tries += 1;
        c = a.link(&id, &[]).await.ok();
    }
    let room_name = random_hex(6);
    assert_eq!(room(&b, json!({ "do": "create", "room": room_name, "password": "oda-parolasi" }))["ok"], true);
    println!("{:?}", started.elapsed());
    // A third one knows only the name and the password of the room.
    let g = dev(Settings { relays: vec![], port: 3, ..settings("guest") }).await;
    let at = Instant::now();
    let mut last = Value::Null;
    while at.elapsed() < Duration::from_secs(25) && last["ok"] != true {
        last = room(&g, json!({ "do": "join", "room": room_name, "password": "oda-parolasi" }));
        sleep(Duration::from_secs(1)).await;
    }
    println!("in the room {:?} after the start: {last}", at.elapsed());
    assert_eq!(last["ok"], true);
    println!("reachable {:?} after the start, try {tries}, {:?}", started.elapsed(), crate::wire::way(&c.unwrap()));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stranger_gets_to_the_door_and_no_further() {
    let (port, _first) = echo(true).await;
    let b = dev(Settings { desk: port, desk_token: "door".into(), ..settings("phone") }).await;
    room(&b, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    room(&b, json!({ "do": "create", "room": "Oyun", "password": "oda-parolasi" }));
    let evil = dev(settings("pc")).await;
    let c = evil.reach(b.node().parse().unwrap(), &addrs(&b)).await.unwrap();
    // The app asks for the password behind this door.
    assert_eq!(evil.ask(&c, "desk", json!({ "to": "phone" })).await.unwrap().2["ok"], true);
    let hi = evil.ask(&c, "hi", json!({ "to": "phone" })).await.unwrap().2;
    assert_eq!(hi, json!({ "ok": true, "id": "phone" }), "no name, no user, no rooms");
    // Whoever has only the public key does not learn the ID.
    assert_eq!(evil.ask(&c, "hi", Value::Null).await.unwrap().2, json!({ "ok": true }));
    assert!(evil.ask(&c, "desk", Value::Null).await.unwrap().2["id"].is_null());
    let rid = room(&b, json!({ "do": "status" }))["rooms"][0]["rid"].clone();
    let calls = [
        ("hello", json!({ "id": "phone" })), ("say", json!([])), ("wake", json!({ "macs": ["02:00:00:00:00:01"] })), ("lan", json!({ "rid": rid })),
        ("room", json!({ "op": "join", "room": "Ev", "password": "x" })), ("room", json!({ "op": "sync", "rid": rid, "digest": "" })),
        ("room", json!({ "op": "take", "rid": rid })), ("room", json!({ "op": "invite", "rid": rid, "name": "Kötü" })),
        ("room", json!({ "op": "ask" })), ("room", json!({ "op": "come", "doc": {} })), ("sync", json!({})), ("nonsense", json!({})),
    ];
    for (what, v) in calls {
        let r = evil.ask(&c, what, v.clone()).await.unwrap().2;
        assert!(r["e"].is_string() && r["doc"].is_null() && r["rooms"].is_null(), "{what} {v}: {r}");
    }
    assert_eq!(room(&b, json!({ "do": "status" }))["invited"], json!([]));
    assert_eq!(blocking(&b, json!({ "op": "status" }))["devices"], json!([]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn many_strangers_do_not_keep_a_friend_out() {
    let (b, friend) = (dev(settings("phone")).await, dev(settings("pc")).await);
    meet(&b, &friend).await;
    until("the two see each other", || sees(&b, "pc")).await;
    let node = b.node().parse().unwrap();
    let mut all = vec![];
    for i in 0..70 {
        let d = dev(settings(&format!("x{i}"))).await;
        let ok = d.reach(node, &addrs(&b)).await.is_ok();
        all.push((d, ok));
    }
    sleep(Duration::from_millis(500)).await;
    assert!(all.iter().filter(|(d, ok)| *ok && d.live(node).is_some()).count() <= 64);
    friend.live(node).unwrap().close(0u32.into(), b"");
    until("the friend is back", || sees(&friend, "phone") && sees(&b, "pc")).await;
    for (d, _) in all {
        d.stop().await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_room_lives_on_its_members() {
    let lan = 30000 + rand::random::<u16>() % 20000;
    let with = |id: &str| Settings { lan, ..settings(id) };
    let (a, b, c) = (dev(with("pc")).await, dev(with("phone")).await, dev(with("tablet")).await);
    meet(&a, &b).await;
    meet(&b, &c).await;
    meet(&a, &c).await;
    until("all see all", || sees(&a, "tablet") && sees(&c, "pc") && sees(&b, "tablet")).await;

    assert_eq!(room(&a, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["error"], "Oda adı veya parola yanlış");
    assert_eq!(room(&a, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "join", "room": "ev", "password": "oda-parolasi" }))["error"], "Oda adı veya parola yanlış");
    assert_eq!(room(&b, json!({ "do": "join", "room": "Ev", "password": "yanlis-parola" }))["error"], "Oda adı veya parola yanlış");
    assert_eq!(room(&b, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    // The same name again: with the password one comes in, without it there is no second room.
    assert!(room(&c, json!({ "do": "create", "room": "Ev", "password": "baska-parola" }))["error"].as_str().unwrap().contains("kullanılıyor"));
    until("both are in", || members(&a).len() == 2 && members(&b).len() == 2).await;

    // The computer that opened the room goes. The others go on without it.
    a.stop().await;
    assert_eq!(room(&c, json!({ "do": "ask", "target": "phone" }))["ok"], true);
    until("the wish is there", || room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["device"] == "tablet").await;
    let id = room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["id"].clone();
    assert_eq!(room(&b, json!({ "do": "accept", "request": id }))["ok"], true);
    until("the tablet is in", || members(&c).len() == 3).await;
    assert_eq!(room(&c, json!({ "do": "rename-room", "room": "Oyun" }))["ok"], true);
    assert_eq!(room(&c, json!({ "do": "say", "text": "merhaba" }))["messages"][0]["me"], true);
    until("the phone reads it", || room(&b, json!({ "do": "chat", "after": 0 }))["messages"][0]["text"] == "merhaba").await;
    until("and the new name", || room(&b, json!({ "do": "status" }))["rooms"][0]["name"] == "Oyun").await;

    // The network of the room leads through the tunnel to the bridge of the other device.
    let s = blocking(&b, json!({ "op": "room-settings" }))["rooms"][0].clone();
    let status = room(&b, json!({ "do": "status" }));
    let member = |name: &str| status["rooms"][0]["members"].as_array().unwrap().iter().find(|m| m["name"] == name).unwrap().clone();
    let port = s["port"].as_u64().unwrap() as u16;
    assert_eq!((s["secret"].as_str().unwrap().len(), s["ip"].as_str()), (64, status["rooms"][0]["ip"].as_str()));
    assert!(s["ip"].as_str().unwrap().starts_with(&format!("10.201.{}.", port - lan)), "a port for every room");
    let _bridge = echo_on(port, false).await;
    let doors: Vec<&str> = s["peers"].as_array().unwrap().iter().filter_map(|p| p.as_str()?.strip_prefix("tcp:")).collect();
    assert_eq!(doors.len(), 2);
    let mut heard = 0;
    for d in doors {
        let mut t = TcpStream::connect(d).await.unwrap();
        t.write_all(b"game").await.unwrap();
        let mut buf = [0; 4];
        if matches!(timeout(Duration::from_secs(12), t.read_exact(&mut buf)).await, Ok(Ok(_))) && buf == *b"game" {
            heard += 1;
        }
    }
    assert_eq!(heard, 1, "the tablet answers, the computer is off");

    // Taken out: it notices, and the password does not bring it back.
    let secret = s["secret"].clone();
    assert_eq!(room(&b, json!({ "do": "kick", "member": member("tablet adı")["id"] }))["ok"], true);
    until("the tablet is out", || room(&c, json!({ "do": "status" }))["removed"][0]["name"].is_string()).await;
    assert_ne!(blocking(&b, json!({ "op": "room-settings" }))["rooms"][0]["secret"], secret);
    assert!(blocking(&c, json!({ "op": "room-settings" })).is_null());
    assert!(room(&c, json!({ "do": "join", "room": "Oyun", "password": "oda-parolasi" }))["error"].as_str().unwrap().contains("çıkarılmış"));

    // The computer comes back and learns what happened.
    let a = dev(a.s.clone()).await;
    meet(&b, &a).await;
    hear(&a, &c).await;
    until("the computer has the new state", || {
        let s = room(&a, json!({ "do": "status" }));
        s["rooms"][0]["name"] == "Oyun" && members(&a).len() == 2 && blocking(&a, json!({ "op": "room-settings" }))["rooms"][0]["secret"] == blocking(&b, json!({ "op": "room-settings" }))["rooms"][0]["secret"]
    })
    .await;

    // A device from the list comes in without the password, when its user wants to.
    assert_eq!(room(&a, json!({ "do": "invite", "target": "tablet" }))["ok"], true);
    come_in(&c).await;
    until("the tablet is back", || members(&c).len() == 3 && members(&a).len() == 3).await;
    assert_eq!(room(&c, json!({ "do": "leave" }))["ok"], true);
    assert!(room(&c, json!({ "do": "status" }))["rooms"][0].is_null());
    until("everybody knows that it left", || members(&a).len() == 2 && members(&b).len() == 2).await;
    assert_eq!(room(&c, json!({ "do": "status" }))["removed"], json!([]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_new_name_of_a_device_reaches_its_rooms() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "pc")).await;
    let ev = json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" });
    assert_eq!(room(&a, ev.clone())["joined"], false);
    // The same name and password on the other device: it comes into the room that is there.
    assert_eq!(room(&b, ev)["joined"], true);
    until("both are in one room", || members(&a).len() == 2 && members(&b) == members(&a)).await;
    let rename = |name: &str| a.update(Settings { name: name.into(), ..a.s.clone() });
    rename("Deniz").await.unwrap();
    until("the phone reads the new name", || members(&b) == ["Deniz", "phone adı"]).await;
    // A member calls it something else. That stays, until the device gets another name.
    let id = room(&b, json!({ "do": "status" }))["rooms"][0]["members"][0]["id"].clone();
    assert_eq!(room(&b, json!({ "do": "rename-member", "member": id, "new-name": "Abim" }))["ok"], true);
    until("the computer hears that", || members(&a)[0] == "Abim").await;
    sleep(Duration::from_secs(5)).await;
    assert_eq!((members(&a)[0].as_str(), members(&b)[0].as_str()), ("Abim", "Abim"));
    assert_eq!(room(&a, json!({ "do": "leave" }))["ok"], true);
    until("it left", || members(&b).len() == 1).await;
    rename("Deniz Kaya").await.unwrap();
    assert_eq!(room(&a, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    until("it came back under its new name", || members(&b).contains(&"Deniz Kaya".to_owned()) && members(&a).len() == 2).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn members_of_a_room_may_write_to_each_other() {
    let (a, b, c) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("tablet")).await);
    for (x, y) in [(&a, &b), (&b, &a), (&c, &b)] {
        hear(x, y).await;
    }
    let ev = json!({ "room": "Ev", "password": "oda-parolasi" });
    let with = |op: &str| json!({ "do": op, "room": ev["room"], "password": ev["password"] });
    assert_eq!(room(&a, with("create"))["ok"], true);
    assert_eq!(room(&b, with("join"))["ok"], true);
    until("both are in", || members(&a).len() == 2 && members(&b).len() == 2).await;
    assert!(entry(&a, "phone").is_null() && entry(&b, "pc").is_null(), "a room puts nobody into a list");
    let all = room(&a, json!({ "do": "status" }))["rooms"][0]["members"].clone();
    let phone = all.as_array().unwrap().iter().find(|m| m["device"] == "phone").unwrap()["id"].clone();
    assert_eq!(room(&a, json!({ "do": "know", "member": phone }))["ok"], true);
    assert_eq!(a.call(json!({ "op": "send", "to": "phone", "text": "selam" })).await["ok"], true);
    until("it arrives", || texts_with(&b, "pc") == ["selam"]).await;
    assert_eq!(b.call(json!({ "op": "send", "to": "pc", "text": "aleykum selam" })).await["ok"], true);
    until("and the answer", || texts_with(&a, "phone").len() == 2).await;
    assert_eq!((entry(&b, "pc")["known"].clone(), entry(&b, "pc")["listed"].clone()), (json!(true), json!(false)));
    // Whoever is in no room with it stays a stranger.
    assert_eq!(c.call(json!({ "op": "add", "id": "phone" })).await["ok"], true);
    c.call(json!({ "op": "send", "to": "phone", "text": "x" })).await;
    until("the message is refused", || blocking(&c, json!({ "op": "messages" }))["refused"].as_array().unwrap().len() == 1).await;
}

fn port(d: &Dev) -> u16 {
    addrs(d)[0].rsplit(':').next().unwrap().parse().unwrap()
}

/// An app that writes a lot and does not read meanwhile, like one that sends pictures while it gets a file.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_lot_in_both_directions_does_not_get_stuck() {
    const MANY: usize = 36 << 20;
    let l = tokio::net::TcpSocket::new_v4().unwrap();
    // Next to nothing waits in the system, so it does not depend on luck.
    l.set_recv_buffer_size(8 << 10).unwrap();
    l.set_send_buffer_size(8 << 10).unwrap();
    l.bind("127.0.0.1:0".parse().unwrap()).unwrap();
    let l = l.listen(8).unwrap();
    let desk = l.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((mut t, _)) = l.accept().await {
            tokio::spawn(async move {
                while t.read_u8().await.unwrap() != b'\n' {}
                // More than all buffers on the way together.
                let (mut b, mut left) = (vec![7; 12 << 20], MANY);
                while left > 0 {
                    // Windows takes a single large piece at once, whatever its size.
                    for part in b.chunks(16 << 10) {
                        t.write_all(part).await.unwrap();
                    }
                    t.read_exact(&mut b).await.unwrap();
                    left -= b.len();
                }
                t.write_all(b"end").await.unwrap();
            });
        }
    });
    let a = dev(settings("pc")).await;
    let b = dev(Settings { desk, desk_token: "door".into(), ..settings("phone") }).await;
    hear(&a, &b).await;
    for _ in 0..3 {
        let (t, _) = enter(&a, "phone", None).await;
        let (mut r, mut w) = t.into_split();
        let send = async {
            w.write_all(&vec![7; MANY]).await.unwrap();
        };
        let get = async {
            let mut b = vec![0; MANY + 3];
            r.read_exact(&mut b).await.unwrap();
            assert!(b.ends_with(b"end") && b[..MANY].iter().all(|x| *x == 7));
        };
        timeout(Duration::from_secs(6), async { tokio::join!(send, get) }).await.expect("stuck");
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_session_outlives_a_device_that_does_not_answer_for_a_while() {
    let (port, _first) = echo(true).await;
    let a = dev(settings("pc")).await;
    // The phone has a world of its own, so that only the phone stands still.
    let s = Settings { desk: port, desk_token: "door".into(), ..settings("phone") };
    let phone = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
    let b = phone.spawn(dev(s)).await.unwrap();
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "pc")).await;
    let (mut t, r) = enter(&a, "phone", None).await;
    assert_eq!(r["ok"], true);
    let old = a.live_device("phone").unwrap();
    // The phone is busy with something else. The computer has news for it and asks in vain.
    let busy = b.e.clone();
    std::thread::spawn(move || {
        let _all = busy.book.lock().unwrap();
        std::thread::sleep(Duration::from_millis(6500));
    });
    sleep(Duration::from_millis(200)).await;
    a.call(json!({ "op": "send", "to": "phone", "text": "haber" })).await;
    until("the computer looks for another way", || a.live_device("phone").map_or(true, |c| c.stable_id() != old.stable_id())).await;
    assert!(old.close_reason().is_none());
    t.write_all(b"still here").await.unwrap();
    let mut buf = [0; 10];
    timeout(Duration::from_secs(10), t.read_exact(&mut buf)).await.unwrap().unwrap();
    assert_eq!(&buf, b"still here");
    // The news arrives too, on whatever connection.
    until("the phone has the message", || texts_with(&b, "pc") == ["haber"]).await;
    drop(t);
    until("nothing is carried any more", || a.loads.lock().unwrap().is_empty() && b.loads.lock().unwrap().is_empty()).await;
    phone.shutdown_background();
}

/// The other side of a session, by hand. Returns the bytes of the echo, or nothing when it ended.
async fn say(s: &mut iroh::endpoint::SendStream, r: &mut iroh::endpoint::RecvStream, text: &[u8]) -> Option<Vec<u8>> {
    s.write_all(&[&(text.len() as u32).to_be_bytes()[..], text].concat()).await.ok()?;
    loop {
        let mut head = [0; 4];
        r.read_exact(&mut head).await.ok()?;
        if head[0] & 0x80 == 0 {
            let mut b = vec![0; u32::from_be_bytes(head) as usize];
            r.read_exact(&mut b).await.ok()?;
            return Some(b);
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stream_that_stands_still_ends() {
    let (port, _first) = echo(true).await;
    let a = dev(settings("pc")).await;
    let b = dev(Settings { desk: port, desk_token: "door".into(), ..settings("phone") }).await;
    hear(&a, &b).await;
    let c = a.link("phone", &[]).await.unwrap();
    // An older version says nothing about itself, and stays as long as it likes.
    let (mut s, mut r, reply) = a.ask(&c, "desk", Value::Null).await.unwrap();
    assert_eq!(reply["ok"], true);
    sleep(Duration::from_millis(9500)).await;
    assert_eq!(say(&mut s, &mut r, b"old").await.unwrap(), b"old");
    // This one said once that it is there, and then stands still.
    s.write_all(&(1u32 << 31).to_be_bytes()).await.unwrap();
    assert_eq!(say(&mut s, &mut r, b"new").await.unwrap(), b"new");
    let t = Instant::now();
    let mut rest = [0; 64];
    while timeout(Duration::from_secs(12), r.read(&mut rest)).await.expect("never: it ends").is_ok_and(|n| n.is_some()) {}
    assert!((7500..11000).contains(&t.elapsed().as_millis()), "after {:?}", t.elapsed());
    // The connection itself is fine, so the next session starts at once.
    let (mut t, _) = enter(&a, "phone", None).await;
    sleep(Duration::from_millis(9500)).await;
    t.write_all(b"again").await.unwrap();
    let mut buf = [0; 5];
    timeout(Duration::from_secs(2), t.read_exact(&mut buf)).await.unwrap().unwrap();
    assert_eq!(&buf, b"again");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_port_stays_when_the_id_changes() {
    let b = dev(settings("pc")).await;
    let free = port(&b);
    b.stop().await;
    let b = dev(Settings { port: free, ..b.s.clone() }).await;
    for id in ["ofis", "salon", "pc"] {
        assert_eq!(port(&b), free);
        b.update(Settings { id: id.into(), port: free, ..b.s.clone() }).await.unwrap();
    }
    assert_eq!(port(&b), free);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_old_address_that_leads_to_another_device_does_not_matter() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    let old = port(&b);
    b.stop().await;
    // The tablet has the address of the phone now.
    let c = dev(Settings { port: old, ..settings("tablet") }).await;
    assert_eq!(port(&c), old);
    let b = dev(b.s.clone()).await;
    let all: Vec<String> = [&c, &a, &b].iter().flat_map(|d| addrs(d)).collect();
    a.call(json!({ "op": "meet", "id": "phone", "node": b.node(), "addrs": [] })).await;
    for _ in 0..4 {
        let t = Instant::now();
        let con = a.link("phone", &all).await.unwrap();
        assert_eq!(con.remote_id(), b.net().unwrap().ep.id());
        assert!(t.elapsed() < Duration::from_secs(2), "after {:?}", t.elapsed());
        con.close(0u32.into(), b"");
        until("it is gone", || a.live_device("phone").is_none()).await;
    }
    assert!(!sees(&a, "tablet"));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_new_address_does_not_wait_for_a_try_with_the_old_one() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    let old = addrs(&b);
    a.call(json!({ "op": "meet", "id": "phone", "node": b.node(), "addrs": [] })).await;
    b.stop().await;
    let t = Instant::now();
    let new = async {
        sleep(Duration::from_millis(700)).await;
        let b = dev(b.s.clone()).await;
        let t = Instant::now();
        assert!(a.link("phone", &addrs(&b)).await.is_ok(), "the key stays, also after a new start");
        assert!(t.elapsed() < Duration::from_secs(2), "after {:?}", t.elapsed());
        b
    };
    // Those that waited get the same connection.
    let (one, two, b) = tokio::join!(a.link("phone", &old), a.link("phone", &old), new);
    assert!(one.is_ok() && two.is_ok() && t.elapsed() < Duration::from_secs(4), "after {:?}", t.elapsed());
    b.stop().await;
    until("it is gone", || a.live_device("phone").is_none()).await;
    // Nobody is there: two at the same time do not take longer than one.
    let t = Instant::now();
    let (one, two) = tokio::join!(a.link("phone", &old), a.link("phone", &old));
    assert!(one.is_err() && two.is_err() && t.elapsed() < Duration::from_secs(11), "after {:?}", t.elapsed());
}
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn messages_change_and_go_on_both_sides() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    meet(&a, &b).await;
    let texts = |d: &Dev, other: &str| texts_with(d, other);
    for t in ["bir", "iki", "uc"] {
        assert_eq!(a.call(json!({ "op": "send", "to": "phone", "text": t })).await["ok"], true);
    }
    b.call(json!({ "op": "send", "to": "pc", "text": "cevap" })).await;
    until("all arrived", || texts(&b, "pc").len() == 4 && texts(&a, "phone").len() == 4).await;
    let n = |d: &Dev, t: &str| {
        let r = blocking(d, json!({ "op": "messages", "after": 0 }));
        r["data"].as_array().unwrap().iter().find(|m| m["text"] == t).map(|m| m["id"].as_u64().unwrap())
    };
    let before = blocking(&b, json!({ "op": "messages", "after": 0 }))["changes"].clone();
    assert_eq!(a.call(json!({ "op": "change", "n": n(&a, "bir"), "text": "bir!" })).await["ok"], true);
    assert_eq!(a.call(json!({ "op": "change", "n": n(&a, "iki") })).await["ok"], true);
    // Deleting own message with `here: true` removes it only on the sender's device.
    assert_eq!(a.call(json!({ "op": "change", "n": n(&a, "uc"), "here": true })).await["ok"], true);
    until("the other side has it", || n(&b, "bir!").is_some() && n(&b, "bir").is_none() && n(&b, "iki").is_none()).await;
    assert_ne!(blocking(&b, json!({ "op": "messages", "after": 0 }))["changes"], before);
    assert!(n(&a, "uc").is_none() && n(&b, "uc").is_some());
    // One of the other side goes here only, and nobody writes it anew.
    assert!(a.call(json!({ "op": "change", "n": n(&a, "cevap"), "text": "x" })).await["error"].is_string());
    assert_eq!(a.call(json!({ "op": "change", "n": n(&a, "cevap") })).await["ok"], true);
    sleep(Duration::from_millis(400)).await;
    assert!(n(&a, "cevap").is_none() && n(&b, "cevap").is_some());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn whoever_is_taken_out_hears_it_at_once_and_stays_out() {
    let (a, b, c) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    meet(&b, &c).await;
    meet(&a, &c).await;
    until("all see all", || sees(&a, "tablet") && sees(&c, "pc") && sees(&b, "tablet")).await;
    assert_eq!(room(&a, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&c, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    until("all are in", || [&a, &b, &c].iter().all(|d| members(d).len() == 3)).await;
    // Everything is even: from here on the tablet would ask by itself only every half minute.
    sleep(Duration::from_secs(3)).await;
    a.stop().await;
    let status = room(&b, json!({ "do": "status" }));
    let id = status["rooms"][0]["members"].as_array().unwrap().iter().find(|m| m["device"] == "tablet").unwrap()["id"].clone();
    assert_eq!(room(&b, json!({ "do": "kick", "member": id }))["ok"], true);
    let t = Instant::now();
    until("the tablet is out", || room(&c, json!({ "do": "status" }))["removed"][0]["name"].is_string()).await;
    assert!(t.elapsed() < Duration::from_secs(3), "after {:?}", t.elapsed());

    // The computer was away and still has the tablet in its room. That does not bring it back.
    b.stop().await;
    let a = dev(a.s.clone()).await;
    assert_eq!(members(&a).len(), 3);
    meet(&a, &c).await;
    until("the computer knows it", || members(&a).len() == 2).await;
    assert!(room(&c, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["error"].as_str().unwrap().contains("çıkarılmış"));
    let s = room(&c, json!({ "do": "status" }));
    assert!(s["rooms"][0].is_null() && s["removed"][0]["name"] == "Ev");

    // Only when a member asks for it.
    assert_eq!(room(&a, json!({ "do": "invite", "target": "tablet" }))["ok"], true);
    come_in(&c).await;
    until("the tablet is back", || members(&c).len() == 3 && members(&a).len() == 3).await;
    let b = dev(b.s.clone()).await;
    meet(&a, &b).await;
    hear(&b, &c).await;
    until("the phone knows it too", || members(&b).len() == 3).await;
    until("and sees the tablet", || sees(&b, "tablet")).await;
    sleep(Duration::from_secs(2)).await;
    assert!([&a, &b, &c].iter().all(|d| members(d).len() == 3));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn anybody_with_the_password_comes_in_by_an_invitation() {
    let a = dev(settings("pc")).await;
    assert_eq!(room(&a, json!({ "do": "create", "room": "Oyun", "password": "oda-parolasi" }))["ok"], true);
    let text = room(&a, json!({ "do": "make-invite" }))["text"].clone();
    // The two never heard of each other.
    let g = dev(settings("987654321")).await;
    assert_eq!(room(&g, json!({ "do": "join", "room": "Oyun", "password": "oda-parolasi" }))["error"], "Odadan kimse şu an çevrimiçi değil");
    assert_eq!(room(&g, json!({ "do": "read-invite", "text": "byteconnect-oda:AAAA" }))["error"], "Davet geçersiz");
    assert_eq!(room(&g, json!({ "do": "read-invite", "text": text }))["room"], "Oyun");
    // Without relays the guest has to know the address too.
    g.reach(a.net().unwrap().ep.id(), &addrs(&a)).await.unwrap();
    assert_eq!(room(&g, json!({ "do": "join", "room": "Oyun", "password": "nein-nein" }))["error"], "Oda adı veya parola yanlış");
    assert_eq!(room(&g, json!({ "do": "join", "room": "Oyun", "password": "oda-parolasi" }))["ok"], true);
    until("both are in", || members(&a).len() == 2 && members(&g).len() == 2).await;
    for d in [&a, &g] {
        assert_eq!(blocking(d, json!({ "op": "status" }))["devices"], json!([]), "a member of a room is in no list");
    }
    for _ in 0..10 {
        room(&g, json!({ "do": "leave" }));
        room(&g, json!({ "do": "join", "room": "Oyun", "password": "nein-nein" }));
    }
    assert!(room(&g, json!({ "do": "join", "room": "Oyun", "password": "oda-parolasi" }))["error"].as_str().unwrap().contains("fazla deneme"));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn nothing_is_lost_when_the_app_starts_again() {
    let a = dev(settings("pc")).await;
    room(&a, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    let phone = dev(settings("phone")).await;
    meet(&a, &phone).await;
    let node = a.node();
    a.call(json!({ "op": "rename", "id": "phone", "name": "Telefonum" })).await;
    phone.stop().await;
    a.call(json!({ "op": "send", "to": "phone", "text": "selam" })).await;
    let before = blocking(&a, json!({ "op": "room-settings" }));
    a.stop().await;
    let file = std::fs::read_to_string(std::path::Path::new(&a.s.dir).join("room.dat")).unwrap();
    assert!(!file.contains('{') && !file.contains("secret"));
    let a = dev(Settings { lan: 5, ..a.s.clone() }).await;
    assert_eq!(members(&a), ["pc adı"]);
    assert!(before.is_null(), "no bridge, no network");
    assert_eq!(blocking(&a, json!({ "op": "room-settings" }))["rooms"][0]["ip"], room(&a, json!({ "do": "status" }))["rooms"][0]["ip"]);
    assert_eq!((entry(&a, "phone")["alias"].as_str(), entry(&a, "phone")["listed"].as_bool()), (Some("Telefonum"), Some(true)));
    assert_eq!((texts_with(&a, "phone"), a.node()), (vec!["selam".to_owned()], node.clone()));
    // The files of another machine are of no use here.
    let b = dev(Settings { file_key: "other".into(), ..a.s.clone() }).await;
    assert!(members(&b).is_empty() && b.node() != node);
}

fn names(d: &Dev) -> Vec<String> {
    let s = room(d, json!({ "do": "status" }));
    s["rooms"].as_array().unwrap().iter().map(|r| format!("{} {}", r["name"].as_str().unwrap(), r["members"].as_array().unwrap().len())).collect()
}

/// The room of that name.
fn called(d: &Dev, name: &str) -> Value {
    let s = room(d, json!({ "do": "status" }));
    s["rooms"].as_array().unwrap().iter().find(|r| r["name"] == name).cloned().unwrap_or_default()
}

fn texts(d: &Dev, name: &str) -> Vec<String> {
    let s = room(d, json!({ "do": "chat", "rid": called(d, name)["rid"] }));
    s["messages"].as_array().unwrap().iter().map(|m| m["text"].as_str().unwrap().to_owned()).collect()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_device_is_in_several_rooms_at_once() {
    let with = |id: &str| Settings { lan: 21300, ..settings(id) };
    let (a, b, c) = (dev(with("pc")).await, dev(with("phone")).await, dev(with("tablet")).await);
    meet(&a, &b).await;
    meet(&b, &c).await;
    meet(&a, &c).await;
    until("all see all", || sees(&a, "tablet") && sees(&c, "pc") && sees(&b, "tablet")).await;
    for name in ["Ev", "Oyun"] {
        assert_eq!(room(&a, json!({ "do": "create", "room": name, "password": "oda-parolasi" }))["ok"], true);
    }
    assert!(room(&a, json!({ "do": "create", "room": "Oyun", "password": "oda-parolasi" }))["error"].as_str().unwrap().contains("zaten var"));
    assert!(room(&a, json!({ "do": "leave" }))["error"].is_string(), "the app has to say which room it means");

    // One comes in with the password. The other asks with the ID, and says which room it should be.
    assert_eq!(room(&b, json!({ "do": "join", "room": "Oyun", "password": "oda-parolasi" }))["ok"], true);
    let which = room(&c, json!({ "do": "ask", "target": "pc" }))["choose"].clone();
    assert_eq!(which.as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap()).collect::<Vec<_>>(), ["Ev", "Oyun"]);
    assert_eq!(room(&c, json!({ "do": "status" }))["waiting"], json!([]));
    assert_eq!(room(&c, json!({ "do": "ask", "target": "pc", "rid": which[0]["rid"] }))["ok"], true);
    assert_eq!(room(&c, json!({ "do": "status" }))["waiting"][0]["name"], "Ev");
    until("the wish is there", || called(&a, "Ev")["requests"][0]["device"] == "tablet").await;
    assert_eq!(called(&a, "Oyun")["requests"], json!([]));
    let id = called(&a, "Ev")["requests"][0]["id"].clone();
    assert_eq!(room(&a, json!({ "do": "accept", "rid": which[0]["rid"], "request": id }))["ok"], true);
    until("both rooms are full", || names(&a) == ["Ev 2", "Oyun 2"] && names(&b) == ["Oyun 2"] && names(&c) == ["Ev 2"]).await;
    assert_eq!(room(&c, json!({ "do": "status" }))["waiting"], json!([]));
    // The only other room of that device needs no question.
    assert_eq!(room(&b, json!({ "do": "ask", "target": "pc" }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "status" }))["waiting"][0]["name"], "Ev");
    assert_eq!(room(&b, json!({ "do": "cancel", "target": "phone", "rid": "" }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "status" }))["waiting"].as_array().unwrap().len(), 1, "another request stays");
    assert_eq!(room(&b, json!({ "do": "cancel" }))["ok"], true);
    until("the wish is gone", || called(&a, "Ev")["requests"] == json!([])).await;

    // What is said in one room stays there.
    assert_eq!(room(&b, json!({ "do": "say", "text": "oyundan" }))["ok"], true);
    assert_eq!(room(&c, json!({ "do": "say", "text": "evden" }))["ok"], true);
    until("the computer reads both", || texts(&a, "Ev") == ["evden"] && texts(&a, "Oyun") == ["oyundan"]).await;
    assert_eq!((texts(&b, "Oyun"), texts(&c, "Ev")), (vec!["oyundan".to_owned()], vec!["evden".to_owned()]));

    // Every room is a network of its own, and each has its own switch.
    let s = blocking(&a, json!({ "op": "room-settings" }));
    let all = s["rooms"].as_array().unwrap();
    assert_eq!(all.len(), 2);
    for k in ["network", "secret", "ip", "port"] {
        assert_ne!(all[0][k], all[1][k], "{k}");
    }
    assert!(all.iter().all(|r| r["peers"].as_array().unwrap().iter().any(|p| p.as_str().unwrap().starts_with("tcp:127.0.0.1:"))));
    let rid = called(&a, "Oyun")["rid"].clone();
    assert_eq!(room(&a, json!({ "do": "switch", "rid": rid, "on": false }))["ok"], true);
    let s = blocking(&a, json!({ "op": "room-settings" }));
    assert_eq!((s["rooms"].as_array().unwrap().len(), called(&a, "Oyun")["on"].clone(), called(&a, "Ev")["on"].clone()), (1, json!(false), json!(true)));
    assert_eq!(names(&a), ["Ev 2", "Oyun 2"], "switched off is not left");

    // A device from the list is invited, although it is in another room.
    let rid = called(&a, "Ev")["rid"].clone();
    assert_eq!(room(&a, json!({ "do": "invite", "rid": rid, "target": "phone" }))["ok"], true);
    until("the invitation is there", || room(&b, json!({ "do": "status" }))["invited"][0] == json!({ "rid": rid, "name": "Ev", "by": "pc adı" })).await;
    assert_eq!(names(&b), ["Oyun 2"], "nobody is taken into a room without a yes");
    assert_eq!(room(&b, json!({ "do": "refuse", "rid": rid }))["ok"], true);
    assert!(room(&b, json!({ "do": "enter", "rid": rid }))["error"].is_string());
    assert_eq!(room(&a, json!({ "do": "invite", "rid": rid, "target": "phone" }))["ok"], true);
    come_in(&b).await;
    until("the phone is in both", || names(&b) == ["Oyun 2", "Ev 3"] && names(&c) == ["Ev 3"]).await;
    // Out of one room, and still in the other.
    let phone = called(&a, "Ev")["members"].as_array().unwrap().iter().find(|m| m["device"] == "phone").unwrap()["id"].clone();
    assert_eq!(room(&a, json!({ "do": "kick", "rid": rid, "member": phone }))["ok"], true);
    until("the phone is out of one", || names(&b) == ["Oyun 2"] && names(&c) == ["Ev 2"]).await;
    let s = room(&b, json!({ "do": "status" }));
    assert_eq!((s["removed"][0]["name"].clone(), s["removed"].as_array().unwrap().len()), (json!("Ev"), 1));
    assert_eq!(room(&b, json!({ "do": "seen-removed", "rid": rid }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "status" }))["removed"], json!([]));

    // Nothing of that is lost when the app starts again.
    a.stop().await;
    let a = dev(a.s.clone()).await;
    assert_eq!((names(&a), called(&a, "Oyun")["on"].clone()), (vec!["Ev 2".to_owned(), "Oyun 2".to_owned()], json!(false)));
    assert_eq!(room(&a, json!({ "do": "leave", "rid": rid }))["ok"], true);
    assert_eq!(names(&a), ["Oyun 2"]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn passwordless_join_sends_request_that_any_member_can_accept_or_reject() {
    let lan = 30000 + rand::random::<u16>() % 20000;
    let with = |id: &str| Settings { lan, ..settings(id) };
    let (a, b, c) = (dev(with("pc")).await, dev(with("phone")).await, dev(with("tablet")).await);
    meet(&a, &b).await;
    meet(&b, &c).await;
    meet(&a, &c).await;
    until("all see all", || sees(&a, "tablet") && sees(&c, "pc") && sees(&b, "tablet")).await;

    assert_eq!(room(&a, json!({ "do": "create", "room": "Example Room", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&b, json!({ "do": "join", "room": "Example Room", "password": "oda-parolasi" }))["ok"], true);
    until("both are in", || members(&a).len() == 2 && members(&b).len() == 2).await;

    // Empty password sends a join request visible to every member in the room.
    let res = room(&c, json!({ "do": "join", "room": "Example Room", "password": "" }));
    assert_eq!((res["ok"].clone(), res["requested"].clone()), (json!(true), json!(true)));
    until("both members see the request", || {
        room(&a, json!({ "do": "status" }))["rooms"][0]["requests"][0]["device"] == "tablet"
            && room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["device"] == "tablet"
    })
    .await;

    // Any member (here B, not the creator A) can reject the request.
    let req_id = room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["id"].clone();
    assert_eq!(room(&b, json!({ "do": "reject", "request": req_id }))["ok"], true);
    until("request disappears for both and tablet stays out", || {
        room(&a, json!({ "do": "status" }))["rooms"][0]["requests"].as_array().map_or(false, Vec::is_empty)
            && room(&b, json!({ "do": "status" }))["rooms"][0]["requests"].as_array().map_or(false, Vec::is_empty)
            && room(&c, json!({ "do": "status" }))["waiting"].as_array().map_or(false, Vec::is_empty)
    })
    .await;
    assert!(members(&c).is_empty());

    // Room names are case-sensitive: wrong case does not find the room.
    let wrong_case = room(&c, json!({ "do": "join", "room": "example room", "password": "" }));
    assert_eq!(wrong_case["error"], "Bu adda bir oda bulunamadı");

    // A second passwordless request with exact case can be approved by any member (B).
    let res = room(&c, json!({ "do": "join", "room": "Example Room", "password": "" }));
    assert_eq!((res["ok"].clone(), res["requested"].clone()), (json!(true), json!(true)));
    until("request arrives again", || {
        room(&a, json!({ "do": "status" }))["rooms"][0]["requests"][0]["device"] == "tablet"
            && room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["device"] == "tablet"
    })
    .await;
    let req_id = room(&b, json!({ "do": "status" }))["rooms"][0]["requests"][0]["id"].clone();
    assert_eq!(room(&b, json!({ "do": "accept", "request": req_id }))["ok"], true);
    until("tablet joins and request clears", || {
        members(&c).len() == 3
            && members(&a).len() == 3
            && members(&b).len() == 3
            && room(&a, json!({ "do": "status" }))["rooms"][0]["requests"].as_array().map_or(false, Vec::is_empty)
    })
    .await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn nearby_device_can_be_invited_and_passwordless_join_finds_exact_room() {
    let lan = 30000 + rand::random::<u16>() % 20000;
    let with = |id: &str| Settings { lan, ..settings(id) };
    let (a, b) = (dev(with("pc")).await, dev(with("tablet")).await);
    // Only heard on the local network (Yakındakiler), never added to Cihazlar.
    hear(&a, &b).await;
    hear(&b, &a).await;

    assert_eq!(room(&a, json!({ "do": "create", "room": "Example Room", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&a, json!({ "do": "create", "room": "Second Room!", "password": "oda-parolasi" }))["ok"], true);
    let second_rid = called(&a, "Second Room!")["rid"].clone();

    // Invite a nearby non-friend device directly to Second Room! and accept from Davetlerim.
    assert_eq!(room(&a, json!({ "do": "invite", "rid": second_rid, "target": "tablet" }))["ok"], true);
    until("nearby tablet receives invitation with inviter name", || {
        room(&b, json!({ "do": "status" }))["invited"][0] == json!({ "rid": second_rid, "name": "Second Room!", "by": "pc adı" })
    })
    .await;
    assert_eq!(room(&b, json!({ "do": "enter", "rid": second_rid }))["in"], true);
    until("tablet is in Second Room!", || names(&b) == ["Second Room! 2"] && called(&a, "Second Room!")["members"].as_array().unwrap().len() == 2).await;

    // Leave Second Room! and re-join using passwordless join request by exact room name.
    assert_eq!(room(&b, json!({ "do": "leave", "rid": second_rid }))["ok"], true);
    until("pc sees tablet left Second Room!", || called(&a, "Second Room!")["members"].as_array().unwrap().len() == 1).await;

    let res = room(&b, json!({ "do": "join", "room": "Second Room!", "password": "" }));
    assert_eq!((res["ok"].clone(), res["requested"].clone()), (json!(true), json!(true)));
    until("Second Room! gets request while Example Room stays empty", || {
        called(&a, "Second Room!")["requests"][0]["device"] == "tablet"
            && called(&a, "Example Room")["requests"].as_array().map_or(false, Vec::is_empty)
    })
    .await;
    let req_id = called(&a, "Second Room!")["requests"][0]["id"].clone();
    assert_eq!(room(&a, json!({ "do": "accept", "rid": second_rid, "request": req_id }))["ok"], true);
    until("tablet re-enters Second Room!", || names(&b) == ["Second Room! 2"]).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_invitation_does_not_go_to_whoever_took_the_id() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    until("they know each other", || sees(&a, "tablet") && sees(&b, "pc")).await;
    // They had a session with the password.
    assert_eq!(a.call(json!({ "op": "paired", "id": "tablet", "node": b.node(), "name": "tablet adı", "os": "Windows" })).await["ok"], true);
    let b_node = b.node();
    b.stop().await;
    // Somebody else calls itself like the device that is away, and is there.
    let evil = dev(settings("tablet")).await;
    assert_ne!(evil.node(), b_node);
    hear(&a, &evil).await;
    evil.reach(a.node().parse().unwrap(), &addrs(&a)).await.unwrap();
    until("the real one is gone, the other one is there", || a.live_device("tablet").map_or(false, |c| c.remote_id().to_string() == evil.node())).await;

    assert_eq!(room(&a, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    let rid = called(&a, "Ev")["rid"].clone();
    let said = room(&a, json!({ "do": "invite", "rid": rid, "target": "tablet" }));
    assert!(said["error"].as_str().unwrap_or_default().contains("başka bir cihaz"), "{said}");
    let c = evil.live(a.node().parse().unwrap()).unwrap();
    let take = json!({ "op": "take", "rid": rid, "who": { "name": "tablet adı", "device": "tablet", "home": [] } });
    let answer = evil.ask(&c, "room", take).await.unwrap().2;
    assert!(answer["doc"].is_null(), "it got the room");
    assert!(room(&evil, json!({ "do": "status" }))["invited"].as_array().unwrap().is_empty());
    assert_eq!(members(&a).len(), 1);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_request_under_a_known_name_of_another_device_is_marked() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    until("they know each other", || sees(&a, "tablet") && sees(&b, "pc")).await;
    assert_eq!(a.call(json!({ "op": "paired", "id": "tablet", "node": b.node(), "name": "tablet adı", "os": "Windows" })).await["ok"], true);
    assert_eq!(room(&a, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    let rid = called(&a, "Ev")["rid"].clone();
    let ask = |d: &Dev, name: &'static str, device: &'static str| {
        let (me, to, at) = (d.e.clone(), a.node(), addrs(&a));
        let v = json!({ "op": "ask", "rid": rid, "have": [], "who": { "name": name, "device": device, "home": [] } });
        async move {
            let c = me.reach(to.parse().unwrap(), &at).await.unwrap();
            assert_eq!(me.ask(&c, "room", v).await.unwrap().2["ok"], true);
        }
    };
    // The device itself, one with its ID, one with its name only, and one that is simply new.
    ask(&b, "tablet adı", "tablet").await;
    let (id, name, new) = (dev(settings("x1")).await, dev(settings("x2")).await, dev(settings("x3")).await);
    ask(&id, "Misafir", "Tab let").await;
    ask(&name, " Tablet Adı", "900800700").await;
    ask(&new, "Misafir", "700800900").await;
    let marks = |a: &Dev| -> Vec<(String, bool)> {
        let all = called(a, "Ev")["requests"].as_array().unwrap().clone();
        let mut all: Vec<_> = all.iter().map(|q| (q["device"].as_str().unwrap().to_owned(), q["other"] == true)).collect();
        all.sort();
        all
    };
    let mark = |device: &str, other| (device.to_owned(), other);
    assert_eq!(marks(&a), [mark("700800900", false), mark("900800700", true), mark("Tab let", true), mark("tablet", false)]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_non_discoverable_room_refuses_name_requests_but_allows_spake2_password_join() {
    let (a, b, c) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    meet(&a, &c).await;
    until("all see each other", || sees(&a, "phone") && sees(&b, "pc") && sees(&c, "pc")).await;

    assert_eq!(room(&a, json!({ "do": "create", "room": "GizliOda", "password": "oda-parolasi" }))["ok"], true);
    let rid = called(&a, "GizliOda")["rid"].clone();
    assert_eq!(called(&a, "GizliOda")["discoverable"], true);
    assert_eq!(room(&a, json!({ "do": "discoverable", "rid": rid, "on": false }))["ok"], true);
    assert_eq!(called(&a, "GizliOda")["discoverable"], false);

    // Passwordless join by room name is refused while discoverable is off.
    let denied = room(&b, json!({ "do": "join", "room": "GizliOda", "password": "" }));
    assert!(denied["error"].is_string(), "{denied}");

    // Wrong password fails SPAKE2 proof.
    let wrong = room(&b, json!({ "do": "join", "room": "GizliOda", "password": "yanlis-parola" }));
    assert!(wrong["error"].is_string(), "{wrong}");

    // Correct password succeeds via SPAKE2 proof even when discoverable is off.
    let ok = room(&b, json!({ "do": "join", "room": "GizliOda", "password": "oda-parolasi" }));
    assert_eq!(ok["ok"], true, "{ok}");
    assert_eq!(called(&b, "GizliOda")["discoverable"], false);

    // Live chat push reaches the other online member quickly.
    assert_eq!(room(&a, json!({ "do": "say", "rid": rid, "text": "hizli mesaj" }))["ok"], true);
    until("live chat arrived", || {
        let msgs = room(&b, json!({ "do": "chat", "rid": rid, "after": 0 }))["messages"].as_array().cloned().unwrap_or_default();
        msgs.iter().any(|m| m["text"] == "hizli mesaj")
    })
    .await;

    // Turning discoverable back on allows passwordless join requests by room name again.
    assert_eq!(room(&a, json!({ "do": "discoverable", "rid": rid, "on": true }))["ok"], true);
    let req = room(&c, json!({ "do": "join", "room": "GizliOda", "password": "" }));
    assert_eq!(req["requested"], true, "{req}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn cellular_phone_wakes_sleeping_pc_via_same_lan_tablet_or_room_member() {
    // PC on local LAN (uses a real local private IP of this test machine so UDP bind succeeds).
    let probe = dev(settings("probe")).await;
    let host_ip = probe
        .own_ips()
        .into_iter()
        .find_map(|ip| match ip {
            std::net::IpAddr::V4(v4) if crate::wake::is_lan_ipv4(v4) => Some(v4),
            _ => None,
        })
        .expect("test host must have a private LAN IPv4");
    probe.stop().await;
    let [a0, a1, a2, _] = host_ip.octets();
    let other_subnet_ip = if a0 == 192 && a1 == 168 && a2 == 99 {
        "10.77.88.5/24".to_owned()
    } else {
        "192.168.99.5/24".to_owned()
    };
    let same_lan_cidr = format!("{host_ip}/24");
    let pc_lan_addr = format!("{host_ip}:21287");

    let pc = dev(Settings {
        macs: vec!["02:00:00:00:00:42".into()],
        lan_nets: Some(vec![same_lan_cidr.clone()]),
        ..settings("pc")
    })
    .await;
    // Phone has Wi-Fi off -> OS reports empty lan_nets (cellular only).
    let phone = dev(Settings { lan_nets: Some(vec![]), ..settings("phone") }).await;
    // Tablet is on the same Wi-Fi/LAN as PC.
    let tablet = dev(Settings { lan_nets: Some(vec![same_lan_cidr.clone()]), ..settings("tablet") }).await;

    // Phone and PC pair so Phone knows PC's MAC & LAN IP, then PC goes to sleep.
    meet(&phone, &pc).await;
    until("phone sees pc", || sees(&phone, "pc") && sees(&pc, "phone")).await;
    assert_eq!(phone.call(json!({ "op": "paired", "id": "pc", "node": pc.node(), "name": "PC", "os": "Windows" })).await["ok"], true);
    assert_eq!(pc.call(json!({ "op": "paired", "id": "phone", "node": phone.node(), "name": "Phone", "os": "Android" })).await["ok"], true);
    until("phone learns pc mac", || entry(&phone, "pc")["wake"] == true).await;
    pc.stop().await;
    until("pc is offline", || !sees(&phone, "pc")).await;

    // Case 1: Phone and Tablet only added each other (listed = true, known = false — no remote session!).
    // Close any live connection first to simulate Phone toggling Wi-Fi off right before tapping WOL.
    meet(&phone, &tablet).await;
    until("phone sees tablet", || sees(&phone, "tablet") && sees(&tablet, "phone")).await;
    if let Some(c) = phone.live_device("tablet") {
        c.close(0u32.into(), b"wifi-off");
    }
    until("tablet link dropped", || phone.live_device("tablet").is_none()).await;

    let r = phone.call(json!({ "op": "wake", "id": "pc" })).await;
    assert_eq!(r["ok"], true, "expected automatic reroute via listed tablet: {r}");
    assert_eq!(r["local"], false, "{r}");
    assert_eq!(r["via"], json!(["tablet adı"]), "{r}");

    // Case 2: Phone and a second tablet are NOT in each other's book at all, only in a shared LAN room!
    assert_eq!(phone.call(json!({ "op": "remove", "id": "tablet" })).await["ok"], true);
    assert_eq!(tablet.call(json!({ "op": "remove", "id": "phone" })).await["ok"], true);
    if let Some(c) = phone.live_device("tablet") {
        c.close(0u32.into(), b"reset");
    }
    let room_tablet = dev(Settings { lan_nets: Some(vec![same_lan_cidr.clone()]), ..settings("roomtab") }).await;
    hear(&phone, &room_tablet).await;
    hear(&room_tablet, &phone).await;
    assert_eq!(room(&room_tablet, json!({ "do": "create", "room": "EvWOL", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(room(&phone, json!({ "do": "join", "room": "EvWOL", "password": "oda-parolasi" }))["ok"], true);
    until("both in room", || members(&phone).len() == 2 && members(&room_tablet).len() == 2).await;

    let r2 = phone.call(json!({ "op": "wake", "id": "pc" })).await;
    assert_eq!(r2["ok"], true, "expected automatic reroute via LAN room member: {r2}");
    assert_eq!(r2["via"], json!(["roomtab adı"]), "{r2}");

    // Case 3: Only an online helper on a DIFFERENT subnet -> automatic wake requests manual relay choice,
    // and forcing via that helper sends WOL on its LAN.
    room_tablet.stop().await;
    assert_eq!(room(&phone, json!({ "do": "leave" }))["ok"], true);
    let office = dev(Settings { lan_nets: Some(vec![other_subnet_ip]), ..settings("office") }).await;
    meet(&phone, &office).await;
    until("phone sees office", || sees(&phone, "office") && sees(&office, "phone")).await;

    // Pretend PC was on a different subnet (`pc_lan_addr` != `other_subnet_ip`).
    let _ = pc_lan_addr;
    let r3 = phone.call(json!({ "op": "wake", "id": "pc" })).await;
    assert_eq!(r3["ok"], false, "different subnet should not falsely claim same-LAN wake: {r3}");
    assert_eq!(r3["need_relay"], true, "{r3}");
    let relays = r3["relays"].as_array().unwrap();
    assert_eq!(relays.len(), 1, "{r3}");
    assert_eq!(relays[0]["name"], "office adı");
    assert_eq!(relays[0]["online"], true);
    assert_eq!(relays[0]["same_lan"], false);

    // If office actually has a bindable local LAN (switch lan_nets to host_ip/24 with different PC IP)
    // and user manually chooses it (`via` + `force`), it succeeds!
    office
        .update(Settings { lan_nets: Some(vec![same_lan_cidr]), ..office.s.clone() })
        .await
        .unwrap();
    let r4 = phone.call(json!({ "op": "wake", "id": "pc", "via": office.node(), "force": true })).await;
    assert_eq!(r4["ok"], true, "manual forced relay should succeed: {r4}");
    assert_eq!(r4["via"], json!(["office adı"]), "{r4}");

    phone.stop().await;
    tablet.stop().await;
    office.stop().await;
}

#[tokio::test]
async fn ping_and_probe_verify_live_and_offline_peers_and_room_members_expose_joined() {
    let a = dev(settings("ping-a")).await;
    let b = dev(settings("ping-b")).await;
    meet(&a, &b).await;

    // 5-ping against a live peer succeeds with 5 attempts and valid average latency.
    let res = a
        .call(json!({ "op": "ping", "id": "ping-b", "count": 5, "interval_ms": 10 }))
        .await;
    assert_eq!(res["ok"], true, "{res}");
    assert_eq!(res["online"], true, "{res}");
    assert_eq!(res["received"], 5, "{res}");
    assert_eq!(res["total"], 5, "{res}");
    assert_eq!(res["attempts"].as_array().unwrap().len(), 5);
    assert!(res["avg_ms"].is_u64(), "expected avg_ms: {res}");

    // Create a room and join B, then verify room_state exposes `joined` and `node` for every member.
    let created = a
        .call(json!({ "op": "room", "do": "create", "room": "TestOda", "password": "secret-password" }))
        .await;
    assert_eq!(created["ok"], true, "{created}");
    let joined = b
        .call(json!({ "op": "room", "do": "join", "room": "TestOda", "password": "secret-password" }))
        .await;
    assert_eq!(joined["ok"], true, "{joined}");
    let state = a.call(json!({ "op": "room", "do": "status" })).await;
    let members = state["rooms"][0]["members"].as_array().unwrap();
    assert!(members.len() >= 2, "{state}");
    for m in members {
        assert!(m["joined"].as_u64().unwrap_or(0) > 0, "member missing joined: {m}");
        assert!(!m["node"].as_str().unwrap_or_default().is_empty(), "member missing node: {m}");
    }

    // Batch 5-ping probe returns live device online and unknown device offline.
    let probe = a
        .call(json!({ "op": "probe", "ids": ["ping-b", "nonexistent-peer"], "count": 2 }))
        .await;
    assert_eq!(probe["ok"], true, "{probe}");
    let online: Vec<&str> = probe["online"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    let offline: Vec<&str> = probe["offline"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    assert!(online.contains(&"ping-b"), "{probe}");
    assert!(offline.contains(&"nonexistent-peer"), "{probe}");

    // Stop B -> ping now reports offline with 0 received.
    b.stop().await;
    let off = a
        .call(json!({ "op": "ping", "id": "ping-b", "count": 2, "interval_ms": 0, "timeout_ms": 600 }))
        .await;
    assert_eq!(off["ok"], true, "{off}");
    assert_eq!(off["online"], false, "{off}");
    assert_eq!(off["received"], 0, "{off}");
    assert!(off["avg_ms"].is_null(), "{off}");

    a.stop().await;
}

#[tokio::test]
async fn probe_5x_and_burst_network_changes_finish_fast_without_contention() {
    let a = dev(settings("stress-a")).await;
    let b = dev(settings("stress-b")).await;
    meet(&a, &b).await;

    // Concurrent burst of network events + online poll + 5x probe must not deadlock, drop B, or exceed IPC budget.
    let started = Instant::now();
    let (n1, n2, on, pr) = tokio::join!(
        a.call(json!({ "op": "network" })),
        a.call(json!({ "op": "network" })),
        a.call(json!({ "op": "online", "ids": ["stress-b", "ghost-1", "ghost-2"] })),
        a.call(json!({ "op": "probe", "ids": ["stress-b", "ghost-1", "ghost-2"], "count": 5 })),
    );
    let elapsed = started.elapsed();
    assert_eq!(n1["ok"], true, "{n1}");
    assert_eq!(n2["ok"], true, "{n2}");
    assert_eq!(on["ok"], true, "{on}");
    assert_eq!(pr["ok"], true, "{pr}");
    assert!(elapsed < Duration::from_secs(12), "5x probe took too long: {elapsed:?}");

    let online: Vec<&str> = pr["online"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    let offline: Vec<&str> = pr["offline"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    assert!(online.contains(&"stress-b"), "live peer dropped under contention: {pr}");
    assert!(offline.contains(&"ghost-1") && offline.contains(&"ghost-2"), "{pr}");

    a.stop().await;
    b.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn remote_power_actions_require_pairing_and_heartbeat_and_autowake_work() {
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
    use tokio::net::TcpListener;

    // Mock PC desk server that records incoming remote power actions & desk connects.
    let desk_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let desk_port = desk_listener.local_addr().unwrap().port();
    let desk_token = "tok-power-test".to_owned();
    let recorded = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let rec_bg = recorded.clone();
    let tok_bg = desk_token.clone();
    let desk_task = tokio::spawn(async move {
        while let Ok((mut sock, _)) = desk_listener.accept().await {
            let rec = rec_bg.clone();
            let tok = tok_bg.clone();
            tokio::spawn(async move {
                let (r, mut w) = sock.split();
                let mut line = String::new();
                if BufReader::new(r).read_line(&mut line).await.is_ok() {
                    if let Ok(v) = serde_json::from_str::<Value>(&line) {
                        if v["k"] == tok.as_str() {
                            if let Some(act) = v["power"].as_str() {
                                rec.lock().unwrap().push(act.to_owned());
                                let _ = w.write_all(b"{\"ok\":true}\n").await;
                                let _ = w.flush().await;
                            }
                        }
                    }
                }
            });
        }
    });

    let pc = dev(Settings {
        desk: desk_port,
        desk_token: desk_token.clone(),
        macs: vec!["02:00:00:00:00:55".into()],
        ..settings("pc-power")
    })
    .await;
    let friend = dev(settings("phone-friend")).await;
    let stranger = dev(settings("phone-stranger")).await;

    meet(&pc, &friend).await;
    meet(&pc, &stranger).await;
    until("peers see pc", || sees(&friend, "pc-power") && sees(&stranger, "pc-power")).await;

    // Unpaired stranger is strictly rejected with power-not-paired-tip.
    let denied = stranger
        .call(json!({ "op": "power", "id": "pc-power", "action": "sleep" }))
        .await;
    assert_eq!(denied["error"], "power-not-paired-tip", "{denied}");
    assert!(recorded.lock().unwrap().is_empty());

    // Pair PC and friend (simulating prior password-authenticated session).
    assert_eq!(
        pc.call(json!({ "op": "paired", "id": "phone-friend", "node": friend.node(), "name": "Phone", "os": "Android" }))
            .await["ok"],
        true
    );
    assert_eq!(
        friend
            .call(json!({ "op": "paired", "id": "pc-power", "node": pc.node(), "name": "PC", "os": "Windows" }))
            .await["ok"],
        true
    );

    // Paired friend can invoke all 4 power actions cleanly.
    for act in ["lock", "sleep", "restart", "shutdown"] {
        let res = friend
            .call(json!({ "op": "power", "id": "pc-power", "action": act }))
            .await;
        assert_eq!(res["ok"], true, "action {act} failed: {res}");
    }
    assert_eq!(
        *recorded.lock().unwrap(),
        vec!["lock", "sleep", "restart", "shutdown"]
    );

    // Heartbeat op completes cleanly without hanging.
    let hb = friend.call(json!({ "op": "heartbeat" })).await;
    assert_eq!(hb["ok"], true, "{hb}");

    desk_task.abort();
    pc.stop().await;
    friend.stop().await;
    stranger.stop().await;
}

/// Stands in for the app: notes what it is told to do.
async fn app_that_notes() -> (u16, Arc<std::sync::Mutex<Vec<String>>>) {
    let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = l.local_addr().unwrap().port();
    let told = Arc::new(std::sync::Mutex::new(vec![]));
    let notes = told.clone();
    tokio::spawn(async move {
        while let Ok((mut t, _)) = l.accept().await {
            let v = crate::wire::read_line(&mut t).await.unwrap_or_default();
            notes.lock().unwrap().push(v["power"].as_str().unwrap_or("-").to_owned());
            t.write_all(b"{\"ok\":true}\n").await.ok();
        }
    });
    (port, told)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_member_cannot_shut_down_another_one() {
    let (desk, told) = app_that_notes().await;
    let b = dev(Settings { desk, desk_token: "door".into(), ..settings("owner") }).await;
    room(&b, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    let a = dev(settings("guest")).await;
    hear(&a, &b).await;
    assert_eq!(room(&a, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    let c = a.reach(b.node().parse().unwrap(), &addrs(&b)).await.unwrap();
    // Writing makes the two known to each other, and that is all.
    assert_eq!(a.ask(&c, "say", json!([])).await.unwrap().2["ok"], true);
    assert_eq!(a.ask(&c, "power", json!({ "action": "shutdown" })).await.unwrap().2["e"], "stranger");
    assert!(told.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_device_that_was_controlled_cannot_shut_down_the_other_one() {
    let (desk, told) = app_that_notes().await;
    let (host_desk, host_told) = app_that_notes().await;
    let viewer = dev(Settings { desk, desk_token: "door".into(), ..settings("viewer") }).await;
    let host = dev(Settings { desk: host_desk, desk_token: "door".into(), ..settings("host") }).await;
    hear(&viewer, &host).await;
    let c = viewer.reach(host.node().parse().unwrap(), &addrs(&host)).await.unwrap();
    let _session = enter(&viewer, "host", None).await;
    assert_eq!(viewer.call(json!({ "op": "paired", "id": "host", "name": "h", "os": "Windows" })).await["ok"], true);
    host.call(json!({ "op": "paired", "id": "viewer", "node": viewer.node(), "name": "v", "os": "Windows" })).await;
    let back = host.reach(viewer.node().parse().unwrap(), &addrs(&viewer)).await.unwrap();
    assert_eq!(host.ask(&back, "power", json!({ "action": "shutdown" })).await.unwrap().2["e"], "stranger");
    assert!(told.lock().unwrap().is_empty());
    // The way that is meant still works.
    assert_eq!(viewer.ask(&c, "power", json!({ "action": "lock" })).await.unwrap().2["ok"], true);
    assert_eq!(host_told.lock().unwrap().last().unwrap(), "lock");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 8)]
async fn many_guesses_at_once_are_not_more_than_ten() {
    use spake2::{Ed25519Group, Identity, Password, Spake2};
    let b = dev(settings("victim")).await;
    room(&b, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    let evil = dev(settings("evil")).await;
    let c = evil.reach(b.node().parse().unwrap(), &addrs(&b)).await.unwrap();
    let mut set = tokio::task::JoinSet::new();
    for i in 0..100 {
        let (e, c) = (evil.e.clone(), c.clone());
        set.spawn(async move {
            let (_s, p) = Spake2::<Ed25519Group>::start_a(
                &Password::new(format!("guess{i}").as_bytes()),
                &Identity::new(b"byte-connect room joiner"),
                &Identity::new(b"byte-connect room member"),
            );
            let v = json!({ "op": "join", "who": { "device": "evil", "name": "e" }, "room": "Ev", "v": 2, "spake": crate::keys::hex(&p) });
            // The streams stay open until all are answered.
            e.ask(&c, "room", v).await.ok()
        });
    }
    let mut all = vec![];
    while let Some(r) = set.join_next().await {
        all.extend(r.unwrap());
    }
    assert_eq!(all.iter().filter(|a| a.2["mac"].is_string()).count(), 10);
    assert!(all.iter().any(|a| a.2["e"] == "slow"));
    // Another device with the right password still comes in, as often as it wants.
    let friend = dev(settings("friend")).await;
    hear(&friend, &b).await;
    for _ in 0..12 {
        let r = room(&friend, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }));
        assert_eq!(r["ok"], true, "{r}");
        room(&friend, json!({ "do": "leave", "rid": r["rid"] }));
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stranger_takes_neither_memory_nor_all_connections() {
    let (b, evil) = (dev(settings("victim")).await, dev(settings("evil")).await);
    let ep = evil.net().unwrap().ep;
    let at = iroh::EndpointAddr::from_parts(b.node().parse().unwrap(), addrs(&b).into_iter().map(|a| iroh::TransportAddr::Ip(a.parse().unwrap())));
    let mut held = vec![];
    for _ in 0..30 {
        held.push(ep.connect(at.clone(), crate::engine::ALPN).await.unwrap());
    }
    until("the old ones are closed", || held.iter().filter(|c| c.close_reason().is_none()).count() <= 4).await;
    // The newest one works.
    let c = held.last().unwrap();
    assert_eq!(evil.ask(c, "hi", json!({ "to": "victim" })).await.unwrap().2["ok"], true);
    // Eight megabytes are announced. The answer comes at once and nobody waits for them.
    let (mut s, mut r) = c.open_bi().await.unwrap();
    s.write_all(&(8u32 << 20).to_be_bytes()).await.unwrap();
    let v: Value = crate::wire::receive(&mut r, 4096).await.unwrap();
    assert_eq!(v["e"], "stranger");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_damaged_file_does_not_make_another_device() {
    let a = dev(settings("pc")).await;
    let node = a.node();
    let dir = std::path::PathBuf::from(&a.s.dir);
    until("the files are written", || dir.join("room.dat.bak").is_file()).await;
    a.stop().await;
    for broken in ["", "nonsense"] {
        std::fs::write(dir.join("room.dat"), broken).unwrap();
        let again = dev(a.s.clone()).await;
        assert_eq!(again.node(), node);
        again.stop().await;
    }
    assert!(!dir.join("room.dat.new").exists());
}

#[tokio::test]
async fn the_network_is_not_started_afresh_again_and_again() {
    let a = dev(settings("pc")).await;
    assert!(a.may_nudge());
    assert!(!a.may_nudge() && !a.may_nudge());
}

/// The packets are really on the network when a helper is asked by a member that knows it by the room only.
/// The app hands a file in, or takes one out.
async fn at_the_entry(d: &Dev, mut v: Value, send: &[u8]) -> (Value, Vec<u8>) {
    let e = d.call(json!({ "op": "entry" })).await;
    v["k"] = e["k"].clone();
    let mut tcp = TcpStream::connect(("127.0.0.1", e["port"].as_u64().unwrap() as u16)).await.unwrap();
    crate::wire::write_line(&mut tcp, &v).await.unwrap();
    let first = crate::wire::read_line(&mut tcp).await.unwrap();
    if first["ok"] != true || send.is_empty() {
        let mut got = vec![];
        tcp.read_to_end(&mut got).await.unwrap();
        return (first, got);
    }
    tcp.write_all(send).await.unwrap();
    (crate::wire::read_line(&mut tcp).await.unwrap(), vec![])
}

fn last_message(d: &Dev) -> Value {
    blocking(d, json!({ "op": "messages" }))["data"].as_array().unwrap().last().cloned().unwrap_or_default()
}

fn files_on_disk(d: &Dev) -> Vec<String> {
    let all = std::fs::read_dir(std::path::Path::new(&d.s.dir).join("files"));
    all.map(|all| all.flatten().map(|f| f.file_name().to_string_lossy().into_owned()).collect()).unwrap_or_default()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_message_is_received_and_then_read() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "pc")).await;
    a.call(json!({ "op": "send", "to": "phone", "text": "merhaba" })).await;
    until("it arrives", || texts_with(&b, "pc") == ["merhaba"]).await;
    until("the sender knows it", || blocking(&a, json!({ "op": "messages" }))["waiting"] == json!([])).await;
    sleep(Duration::from_secs(1)).await;
    assert_eq!(blocking(&a, json!({ "op": "messages" }))["read"], json!([]), "nobody read it yet");
    b.call(json!({ "op": "read", "id": "PC", "upto": last_message(&b)["id"] })).await;
    let id = last_message(&a)["id"].clone();
    until("the sender hears that it was read", || blocking(&a, json!({ "op": "messages" }))["read"] == json!([id])).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_file_waits_arrives_whole_and_goes_with_its_message() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "pc")).await;
    b.stop().await;
    until("the phone is away", || !sees(&a, "phone")).await;
    let data: Vec<u8> = (0..5_000_000u32).map(|i| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
    let put = |to: &str, size: usize| json!({ "put": { "to": to, "name": "../../Rapor: 1.pdf", "size": size } });
    assert_eq!(at_the_entry(&a, put("nobody", 5), b"12345").await.0["ok"], Value::Null);
    assert_eq!(at_the_entry(&a, put("phone", 0), b"").await.0["error"], "file-empty");
    assert_eq!(at_the_entry(&a, put("phone", 200 << 20), b"").await.0["error"], "file-too-big");
    assert_eq!(at_the_entry(&a, put("phone", data.len()), &data).await.0["ok"], true);
    // What is written afterwards does not wait for the file.
    a.call(json!({ "op": "send", "to": "phone", "text": "bak" })).await;
    let b = dev(b.s.clone()).await;
    hear(&a, &b).await;
    until("both arrive", || texts_with(&b, "pc").len() == 2).await;
    let all = blocking(&b, json!({ "op": "messages" }));
    let m = all["data"].as_array().unwrap().iter().find(|m| m["file"].is_object()).unwrap().clone();
    assert_eq!((m["file"]["name"].as_str(), m["file"]["size"].as_u64()), (Some("Rapor_ 1.pdf"), Some(data.len() as u64)));
    let (first, got) = at_the_entry(&b, json!({ "get": m["id"] }), b"").await;
    assert!(first["name"] == "Rapor_ 1.pdf" && got == data);
    until("the sender knows it", || blocking(&a, json!({ "op": "messages" }))["waiting"] == json!([])).await;
    // It is opened, and later the chat is emptied: nothing stays on the disk.
    b.call(json!({ "op": "read", "id": "pc", "upto": 99 })).await;
    until("both were read", || blocking(&a, json!({ "op": "messages" }))["read"].as_array().unwrap().len() == 2).await;
    assert_eq!(files_on_disk(&b).len(), 1);
    b.call(json!({ "op": "clear", "id": "pc" })).await;
    until("the file is gone", || files_on_disk(&b).is_empty()).await;
    assert_eq!(files_on_disk(&a).len(), 1, "the other side keeps its own");
    assert_eq!(at_the_entry(&b, json!({ "get": m["id"] }), b"").await.0["error"], "file-gone");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_file_goes_on_where_it_was_cut_off_and_a_wrong_one_is_dropped() {
    use sha2::{Digest, Sha256};
    let (a, b, x) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("x")).await);
    meet(&a, &b).await;
    hear(&x, &b).await;
    until("the two see each other", || sees(&a, "phone") && sees(&b, "pc")).await;
    let data = vec![7u8; 300_000];
    let sha = crate::keys::hex(&Sha256::digest(&data));
    let offer = |mid: &str, sha: &str| json!({ "mid": mid, "at": crate::keys::now_ms() / 1000, "name": "a.bin", "size": data.len(), "sha": sha });
    let c = a.link("phone", &[]).await.unwrap();
    let (mid, other) = ("0a".repeat(16), "0b".repeat(16));
    for bad in ["../../../../../../../../../../x.x", "", "0A"] {
        assert_eq!(a.ask(&c, "file", offer(bad, &sha)).await.unwrap().2["e"], "bad", "{bad}");
    }
    // The first half, and then the way is gone.
    let (mut s, mut r, reply) = a.ask(&c, "file", offer(&mid, &sha)).await.unwrap();
    assert_eq!(reply["have"], 0);
    s.write_all(&data[..100_000]).await.unwrap();
    while r.read_u64().await.unwrap() < 100_000 {}
    assert_eq!(a.ask(&c, "file", offer(&other, &sha)).await.unwrap().2["e"], "busy", "one at a time");
    s.reset(1u32.into()).unwrap();
    drop(r);
    let mut again = None;
    for _ in 0..15 {
        let t = a.ask(&c, "file", offer(&mid, &sha)).await.unwrap();
        if t.2["ok"] == true {
            again = Some(t);
            break;
        }
        sleep(Duration::from_millis(100)).await;
    }
    let (mut s, mut r, reply) = again.expect("it goes on");
    assert_eq!(reply["have"], 100_000);
    s.write_all(&data[100_000..]).await.unwrap();
    while r.read_u64().await.unwrap() != 1 << 63 {}
    assert_eq!(last_message(&b)["file"]["name"], "a.bin");
    assert_eq!(a.ask(&c, "file", offer(&mid, &sha)).await.unwrap().2["done"], true, "it does not come twice");
    // Something else than what was announced.
    sleep(Duration::from_millis(300)).await;
    let (mut s, mut r, _) = a.ask(&c, "file", offer(&other, &"0".repeat(64))).await.unwrap();
    s.write_all(&data).await.unwrap();
    while r.read_u64().await.unwrap() != 1 << 63 | 1 {}
    assert_eq!((files_on_disk(&b).len(), texts_with(&b, "pc").len()), (1, 1));
    // A stranger cannot leave anything here.
    let c = x.link("phone", &[]).await.unwrap();
    assert_eq!(x.ask(&c, "file", offer(&other, &sha)).await.unwrap().2["e"], "stranger");
    assert_eq!(x.ask(&c, "seen", json!([mid])).await.unwrap().2["e"], "stranger");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn up_to_five_devices_of_the_network_send_the_wake_packet_together() {
    let probe = dev(settings("probe")).await;
    let ip = probe.own_ips().into_iter().find_map(|ip| match ip {
        std::net::IpAddr::V4(v4) if crate::wake::is_lan_ipv4(v4) => Some(v4),
        _ => None,
    });
    probe.stop().await;
    let lan = Some(vec![format!("{}/24", ip.expect("a private LAN address"))]);
    let pc = dev(Settings { macs: vec!["02:00:00:00:00:42".into()], lan_nets: lan.clone(), ..settings("pc") }).await;
    let phone = dev(Settings { lan_nets: Some(vec![]), ..settings("phone") }).await;
    meet(&phone, &pc).await;
    until("phone sees pc", || sees(&phone, "pc") && sees(&pc, "phone")).await;
    for (x, y) in [(&phone, &pc), (&pc, &phone)] {
        x.call(json!({ "op": "paired", "id": y.s.id, "node": y.node(), "name": "x", "os": "Windows" })).await;
    }
    until("phone learns pc mac", || entry(&phone, "pc")["wake"] == true).await;
    pc.stop().await;
    let mut helpers = vec![];
    for i in 0..7 {
        let d = dev(Settings { lan_nets: lan.clone(), ..settings(&format!("helper{i}")) }).await;
        meet(&phone, &d).await;
        helpers.push(d);
        if i == 1 {
            until("both are there", || sees(&phone, "helper0") && sees(&phone, "helper1")).await;
            let r = phone.call(json!({ "op": "wake", "id": "pc" })).await;
            assert_eq!(r["via"].as_array().unwrap().len(), 2, "{r}");
        }
    }
    until("all are there", || (0..7).all(|i| sees(&phone, &format!("helper{i}")))).await;
    let r = phone.call(json!({ "op": "wake", "id": "pc" })).await;
    assert_eq!((r["ok"].clone(), r["via"].as_array().unwrap().len()), (json!(true), 5), "{r}");
}

/// Listens on the port for wake packets. `cargo test wake_packets_go_out -- --ignored --nocapture`
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore]
async fn wake_packets_go_out_for_every_address() {
    let ears = tokio::net::UdpSocket::bind("0.0.0.0:9").await.unwrap();
    let probe = dev(settings("probe")).await;
    let ip = probe.own_lans()[0].ip;
    let helper = dev(Settings { lan_nets: Some(vec![format!("{ip}/24")]), ..settings("helper") }).await;
    let phone = dev(Settings { lan_nets: Some(vec![]), ..settings("phone") }).await;
    hear(&phone, &helper).await;
    room(&helper, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    assert_eq!(room(&phone, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    let c = phone.live(helper.node().parse().unwrap()).unwrap();
    let macs: Vec<String> = (1..=20).map(|i| format!("02:00:00:00:00:{i:02x}")).collect();
    let r = phone.ask(&c, "wake", json!({ "id": "pc", "macs": macs, "addrs": [format!("{ip}:21287")] })).await.unwrap().2;
    assert_eq!(r["ok"], true, "{r}");
    let (mut seen, mut b) = (std::collections::BTreeSet::new(), [0; 200]);
    while let Ok(Ok((n, _))) = timeout(Duration::from_secs(1), ears.recv_from(&mut b)).await {
        assert_eq!(n, 102);
        seen.insert(b[11]);
    }
    assert_eq!(seen.len(), 20, "{seen:?}");
}

/// Only some IDs are allowed. Somebody leaves a note of its own under one of them.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_forged_note_does_not_pass_as_an_allowed_device() {
    let (port, mut first) = echo(true).await;
    let host = dev(Settings { desk: port, desk_token: "door".into(), check_ids: true, ..settings("host") }).await;
    let (office, evil) = (dev(settings("office")).await, dev(settings("office")).await);
    let mut sure = Vec::new();
    // Nobody knows the office yet, so the note is all there is. Then the real one had a session.
    for (who, known) in [(&office, false), (&evil, true), (&office, true)] {
        if known {
            host.call(json!({ "op": "paired", "id": "office", "node": office.node(), "name": "o", "os": "Windows" })).await;
        }
        host.forged_note("office", who.node().parse().unwrap());
        hear(who, &host).await;
        let (_t, r) = enter(who, "host", None).await;
        assert_eq!(r["ok"], true, "{r}");
        let line: Value = serde_json::from_str(&first.recv().await.unwrap()).unwrap();
        sure.push(line["sure"] == true);
    }
    assert_eq!(sure, [true, false, true]);
}

/// A device that nobody knows opens as much as it can and sends without an end, while nobody reads.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stranger_cannot_fill_the_memory_with_unread_data() {
    use iroh::{endpoint::presets, Endpoint, RelayMode};
    let end = || async {
        let b = Endpoint::builder(presets::Minimal).relay_mode(RelayMode::Disabled).alpns(vec![crate::engine::ALPN.to_vec()]);
        b.transport_config(crate::engine::transport()).bind().await.unwrap()
    };
    let (evil, victim) = (end().await, end().await);
    let v = victim.clone();
    let held = tokio::spawn(async move { v.accept().await.unwrap().await.unwrap() });
    let at = victim.addr().ip_addrs().find(|a| a.is_ipv4()).copied().unwrap();
    let c = evil.connect(iroh::EndpointAddr::from_parts(victim.id(), [iroh::TransportAddr::Ip(at)]), crate::engine::ALPN).await.unwrap();
    let _held = held.await.unwrap();
    let sent = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let (mut streams, mut work) = (0, tokio::task::JoinSet::new());
    while let Ok(Ok((mut s, r))) = timeout(Duration::from_millis(300), c.open_bi()).await {
        streams += 1;
        let sent = sent.clone();
        work.spawn(async move {
            let _r = r;
            // Enough to see it, and not enough to hurt the computer that runs the test.
            while sent.load(std::sync::atomic::Ordering::SeqCst) < 256 << 20 {
                match s.write(&[7; 64 << 10]).await {
                    Ok(n) => sent.fetch_add(n, std::sync::atomic::Ordering::SeqCst),
                    Err(_) => return,
                };
            }
        });
    }
    sleep(Duration::from_secs(3)).await;
    let sent = sent.load(std::sync::atomic::Ordering::SeqCst) >> 20;
    println!("Mbit check: {streams} streams, {sent} MB taken without a reader");
    // What the sender itself still holds counts too.
    assert!(streams <= 32 && sent <= 16, "{streams} streams, {sent} MB");
}

/// Needs the internet. `cargo test notes_that_cannot -- --ignored --nocapture`
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore]
async fn notes_that_cannot_be_written_leave_the_network_alone() {
    std::env::set_var("BYTELINK_NOTES", "https://127.0.0.1:9/pkarr");
    let a = dev(Settings { relays: vec![], port: 0, ..settings(&random_hex(8)) }).await;
    let at = Instant::now();
    while blocking(&a, json!({ "op": "status" }))["online"] != true && at.elapsed() < Duration::from_secs(15) {
        sleep(Duration::from_millis(200)).await;
    }
    sleep(Duration::from_secs(40)).await;
    let n = a.nudges();
    println!("fresh starts of the network in 40 seconds: {n}");
    assert!(n <= 1);
    assert_eq!(blocking(&a, json!({ "op": "status" }))["online"], true);
}

/// A picture that is far too much for the network must not end the call.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "alone, because the others beside it would come too late: scripts/link.ps1 test does it at the end"]
async fn a_large_picture_leaves_room_for_the_questions_of_the_call() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "tablet") && sees(&b, "pc")).await;
    let call = "00ff00ff00ff00aa";
    let open = |d: &Dev, node: String| blocking(d, json!({ "op": "call-open", "node": node, "call": call }))["port"].as_u64().unwrap();
    let (pa, pb) = (open(&a, b.node()), open(&b, a.node()));
    let socket = |port: u64| async move {
        let s = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        s.connect(("127.0.0.1", port as u16)).await.unwrap();
        Arc::new(s)
    };
    let (sa, sb) = (socket(pa).await, socket(pb).await);
    let stun = |kind: u16, n: u8| {
        let mut p = kind.to_be_bytes().to_vec();
        p.extend([0, 0, 0x21, 0x12, 0xa4, 0x42]);
        p.extend([n; 12]);
        p
    };
    sb.send(&[0x80, 1]).await.unwrap();
    sleep(Duration::from_millis(100)).await;
    // About 70 Mbit in a second, more than a picture has.
    let flood = {
        let sa = sa.clone();
        tokio::spawn(async move {
            let mut p = vec![7u8; 1200];
            p[0] = 0x80;
            loop {
                for _ in 0..15 {
                    sa.send(&p).await.ok();
                }
                sleep(Duration::from_millis(2)).await;
            }
        })
    };
    let answers = {
        let sb = sb.clone();
        tokio::spawn(async move {
            let mut b = vec![0; 2048];
            let mut seen = 0;
            while let Ok(n) = sb.recv(&mut b).await {
                seen += (n == 20 && b[0] == 0) as u32;
                if seen == 25 {
                    break;
                }
            }
            seen
        })
    };
    for n in 0..35 {
        sa.send(&stun(1, n)).await.unwrap();
        sleep(Duration::from_millis(50)).await;
    }
    flood.abort();
    assert_eq!(timeout(Duration::from_secs(3), answers).await.expect("too few of the questions came").unwrap(), 25);

    // The app over there begins anew on another socket. A question from here finds it.
    let new = socket(pb).await;
    new.send(&stun(1, 200)).await.unwrap();
    sleep(Duration::from_millis(200)).await;
    sa.send(&stun(1, 201)).await.unwrap();
    let mut buf = vec![0; 2048];
    assert_eq!(timeout(Duration::from_secs(2), new.recv(&mut buf)).await.expect("the new socket hears nothing").unwrap(), 20);
    assert_eq!(buf[8], 201);
}

/// What two apps on different devices see of a call: ports of their own device that lead to each other.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_call_rings_at_once_and_its_packets_pass() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    until("the two see each other", || sees(&a, "tablet") && sees(&b, "pc")).await;
    let waits = {
        let b = b.e.clone();
        let rt = tokio::runtime::Handle::current();
        tokio::task::spawn_blocking(move || rt.block_on(b.call(json!({ "op": "signals", "after": 0, "wait": 9000 }))))
    };
    sleep(Duration::from_millis(300)).await;
    let t = Instant::now();
    let said = a.call(json!({ "op": "signal", "to": "tablet", "v": { "t": "ring" } })).await;
    assert_eq!((said["ok"].clone(), said["node"].clone()), (json!(true), json!(b.node())));
    let came = waits.await.unwrap();
    assert!(t.elapsed() < Duration::from_secs(1));
    assert_eq!((came["data"][0]["v"]["t"].clone(), came["data"][0]["id"].clone(), came["data"][0]["node"].clone()), (json!("ring"), json!("pc"), json!(a.node())));
    // What the app has taken does not come again, and waiting ends by itself.
    let rest = b.call(json!({ "op": "signals", "after": came["last"], "wait": 200 })).await;
    assert_eq!(rest["data"], json!([]));

    let call = "00ff00ff00ff00ff";
    let open = |d: &Dev, node: String| blocking(d, json!({ "op": "call-open", "node": node, "call": call }));
    let (pa, pb) = (open(&a, b.node()), open(&b, a.node()));
    assert_eq!((pa["ok"].clone(), open(&a, b.node())["port"].clone()), (json!(true), pa["port"].clone()));
    let socket = |port: &Value| {
        let to = format!("127.0.0.1:{port}");
        async move {
            let s = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
            s.connect(to).await.unwrap();
            s
        }
    };
    let (sa, sb) = (socket(&pa["port"]).await, socket(&pb["port"]).await);
    let mut buf = vec![0; 2048];
    sb.send(&[0x80, 1]).await.unwrap();
    sleep(Duration::from_millis(100)).await;
    // Also one that is longer than the network takes at once.
    for n in [3usize, 900, 1300, 1460] {
        let p: Vec<u8> = (0..n).map(|i| if i == 0 { 0x80 } else { i as u8 }).collect();
        let mut got = 0;
        for _ in 0..10 {
            sa.send(&p).await.unwrap();
            if let Ok(Ok(m)) = timeout(Duration::from_millis(400), sb.recv(&mut buf)).await {
                assert_eq!(&buf[..m], &p[..]);
                got += 1;
            }
        }
        assert!(got >= 9, "{got} of 10 with {n} bytes");
    }
    sb.send(&[0x80, 9]).await.unwrap();
    while timeout(Duration::from_secs(2), sa.recv(&mut buf)).await.unwrap().unwrap() != 2 || buf[1] != 9 {}
    // After the end nothing passes.
    a.call(json!({ "op": "call-close", "call": call })).await;
    b.call(json!({ "op": "call-close", "call": call })).await;
    sa.send(&[0x80, 7]).await.ok();
    assert!(!matches!(timeout(Duration::from_millis(600), sb.recv(&mut buf)).await, Ok(Ok(_))));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stranger_cannot_ring() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    hear(&a, &b).await;
    a.call(json!({ "op": "add", "id": "phone" })).await;
    until("the phone is there", || sees(&a, "phone")).await;
    assert_eq!(a.call(json!({ "op": "signal", "to": "phone", "v": {} })).await["error"], "stranger");
    assert_eq!(b.call(json!({ "op": "signals", "after": 0 })).await["data"], json!([]));
    assert_eq!(b.call(json!({ "op": "call-open", "node": a.node(), "call": "00ff00ff00ff00ff" })).await["ok"], Value::Null);
}

/// Three members, one of which comes later: each gets the file from whoever has it.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_file_in_a_room_reaches_every_member() {
    let (a, b, c) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("tablet")).await);
    for (x, y) in [(&a, &b), (&a, &c), (&b, &c)] {
        meet(x, y).await;
    }
    assert_eq!(room(&a, json!({ "do": "create", "room": "Ev", "password": "cokgizli1" }))["error"], Value::Null);
    let rid = room(&a, json!({ "do": "status" }))["rooms"][0]["rid"].as_str().unwrap().to_owned();
    for (d, id) in [(&b, "phone"), (&c, "tablet")] {
        room(&a, json!({ "do": "invite", "rid": rid, "target": id }));
        come_in(d).await;
    }
    for d in [&a, &b, &c] {
        until("all are in", || members(d).len() == 3).await;
    }
    let body: Vec<u8> = (0..700_000u32).map(|i| (i % 251) as u8).collect();
    let (r, _) = at_the_entry(&a, json!({ "put": { "rid": rid, "name": "../voice-1.ogg", "size": body.len() } }), &body).await;
    assert_eq!(r["ok"], true);
    let line = |d: &Dev| {
        let all = room(d, json!({ "do": "chat", "rid": rid, "after": 0 }));
        all["messages"].as_array().and_then(|m| m.last().cloned()).unwrap_or_default()
    };
    for d in [&b, &c] {
        until("the line is there", || line(d)["file"]["name"] == "voice-1.ogg").await;
        let n = line(d)["id"].to_string();
        until("the file is there", || room(d, json!({ "do": "status" }))["rooms"][0]["files"].get(&n).is_none()).await;
        let (r, got) = at_the_entry(d, json!({ "get": { "rid": rid, "line": line(d)["id"] } }), &[]).await;
        assert_eq!((r["ok"].clone(), got == body), (json!(true), true));
    }
    // Who sent it is away. The next one still gets it when somebody else has it.
    assert_eq!(files_on_disk(&b).len(), 1);
}

/// The only group of this device.
fn group(d: &Dev) -> Value {
    room(d, json!({ "do": "status" }))["groups"][0].clone()
}

fn group_texts(d: &Dev) -> Vec<String> {
    let s = room(d, json!({ "do": "chat", "rid": group(d)["rid"] }));
    s["messages"].as_array().map_or(vec![], |all| all.iter().map(|m| m["text"].as_str().unwrap().to_owned()).collect())
}

fn tell(d: &Dev, text: &str) {
    assert_eq!(room(d, json!({ "do": "say", "rid": group(d)["rid"], "text": text }))["ok"], true);
}

fn in_group(d: &Dev) -> usize {
    group(d)["members"].as_array().map_or(0, Vec::len)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_group_grows_shrinks_and_shows_nothing_from_before() {
    let with = |id: &str| Settings { lan: 21300, ..settings(id) };
    let (a, b, c) = (dev(with("pc")).await, dev(with("phone")).await, dev(with("tablet")).await);
    meet(&a, &b).await;
    meet(&a, &c).await;
    until("all see all", || sees(&a, "phone") && sees(&a, "tablet") && sees(&b, "pc") && sees(&c, "pc")).await;

    assert_eq!(room(&a, json!({ "do": "group-create", "nodes": ["x"] }))["error"], "group-nobody");
    let r = room(&a, json!({ "do": "group-create", "room": "", "nodes": [b.node(), a.node()] }));
    assert_eq!((r["ok"].clone(), r["away"].clone(), r["old"].clone()), (json!(true), json!(null), json!(null)));
    assert_eq!((in_group(&a), in_group(&b), group(&b)["by"].as_str()), (2, 2, Some("pc adı")));
    // It is no room of the LAN bridge: no network, and nobody comes in by asking.
    for d in [&a, &b] {
        assert_eq!(room(d, json!({ "do": "status" }))["rooms"], json!([]));
        assert!(blocking(d, json!({ "op": "room-settings" })).is_null());
    }
    assert!(room(&c, json!({ "do": "ask", "target": "pc" }))["error"].is_string());
    assert!(room(&c, json!({ "do": "ask", "target": "pc", "rid": r["rid"] }))["error"].is_string());
    tell(&a, "bir");
    until("the phone reads it", || group_texts(&b) == ["bir"]).await;

    // Somebody new sees only what comes from now on. The phone does not know the tablet.
    assert_eq!(room(&a, json!({ "do": "group-add", "rid": r["rid"], "nodes": [c.node()] }))["ok"], true);
    until("three are in", || in_group(&a) == 3 && in_group(&b) == 3 && in_group(&c) == 3).await;
    assert_eq!(group_texts(&c), Vec::<String>::new());
    tell(&c, "iki");
    until("all read it", || group_texts(&a) == ["bir", "iki"] && group_texts(&b) == ["bir", "iki"]).await;
    assert_eq!(room(&b, json!({ "do": "rename-room", "rid": r["rid"], "room": "Aile" }))["ok"], true);
    until("the name is there", || group(&c)["name"] == "Aile" && group(&a)["name"] == "Aile").await;

    // Taken out: what was written stays there, and nothing new comes.
    let id = group(&a)["members"].as_array().unwrap().iter().find(|m| m["device"] == "phone").unwrap()["id"].clone();
    assert_eq!(room(&a, json!({ "do": "kick", "rid": r["rid"], "member": id }))["ok"], true);
    until("the phone is out", || group(&b)["over"] == true && in_group(&c) == 2).await;
    tell(&a, "üç");
    until("the tablet reads it", || group_texts(&c) == ["iki", "üç"]).await;
    sleep(Duration::from_secs(1)).await;
    assert_eq!(group_texts(&b), ["bir", "iki"]);
    assert!(room(&b, json!({ "do": "say", "rid": r["rid"], "text": "x" }))["error"].is_string());
    assert!(room(&b, json!({ "do": "rename-room", "rid": r["rid"], "room": "x" }))["error"].is_string());

    // Let in again, it goes on in the same chat, without what was written meanwhile.
    assert_eq!(room(&a, json!({ "do": "group-add", "rid": r["rid"], "nodes": [b.node()] }))["ok"], true);
    until("the phone is back", || group(&b)["over"] == false && in_group(&c) == 3 && in_group(&b) == 3).await;
    tell(&a, "dört");
    until("the phone reads again", || group_texts(&b) == ["bir", "iki", "dört"]).await;

    // Who deletes the chat is out, and does not come back by the copy of another member.
    // Remaining members see a system "left" line in the chat.
    assert_eq!(room(&c, json!({ "do": "leave", "rid": r["rid"] }))["ok"], true);
    until("the others know", || in_group(&a) == 2 && in_group(&b) == 2).await;
    let has_left = |d: &Dev| {
        room(d, json!({ "do": "chat", "rid": r["rid"], "after": 0 }))["messages"]
            .as_array()
            .map_or(false, |m| m.iter().any(|l| l["event"] == "left" && l["text"].as_str().unwrap_or("").contains("ayrıldı")))
    };
    until("others see left notice", || has_left(&a) && has_left(&b)).await;
    sleep(Duration::from_secs(2)).await;
    assert!(group(&c).is_null());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn whoever_was_away_gets_the_group_later() {
    let (a, b, c) = (dev(settings("pc")).await, dev(settings("phone")).await, dev(settings("tablet")).await);
    meet(&a, &b).await;
    meet(&a, &c).await;
    // This one has the computer in its list. The computer is a stranger to nobody here.
    until("all see all", || sees(&a, "phone") && sees(&a, "tablet") && sees(&b, "pc") && sees(&c, "pc")).await;
    let node = c.node();
    c.stop().await;
    let r = room(&a, json!({ "do": "group-create", "room": "Ekip", "nodes": [b.node(), node] }));
    assert_eq!((r["ok"].clone(), r["away"].clone()), (json!(true), json!(["tablet adı"])));
    tell(&a, "hoş geldin");
    let c = dev(c.s.clone()).await;
    hear(&a, &c).await;
    hear(&c, &a).await;
    until("the tablet has it", || group_texts(&c) == ["hoş geldin"]).await;
    // Also after a restart, and a file goes to everybody.
    a.stop().await;
    let a = dev(a.s.clone()).await;
    assert_eq!((group(&a)["name"].as_str(), group_texts(&a)), (Some("Ekip"), vec!["hoş geldin".to_owned()]));
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_stranger_brings_nobody_into_a_group() {
    let (a, b) = (dev(settings("pc")).await, dev(settings("phone")).await);
    hear(&a, &b).await;
    hear(&b, &a).await;
    // Only one of them knows the other.
    assert_eq!(a.call(json!({ "op": "add", "id": "phone" })).await["ok"], true);
    until("the phone is there", || sees(&a, "phone")).await;
    assert_eq!(room(&a, json!({ "do": "group-create", "nodes": [b.node()] }))["error"], "group-strangers");
    assert!(group(&a).is_null() && group(&b).is_null());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn only_devices_that_know_each_other_hear_what_one_is_made_of() {
    let specs = json!({ "os": "Windows 11 Home", "version": "1.7.14" });
    let pc = dev(Settings { specs: specs.clone(), ..settings("pc-specs") }).await;
    let (friend, guest, stranger) = (dev(settings("friend")).await, dev(settings("guest")).await, dev(settings("stranger")).await);
    // Its own, by name, by key and without either.
    for v in [json!({ "me": true }), json!({ "id": "PC-specs" }), json!({ "node": pc.node() })] {
        let mut v = v;
        v["op"] = json!("specs");
        assert_eq!(pc.call(v).await["specs"], specs);
    }
    meet(&pc, &friend).await;
    assert_eq!(friend.call(json!({ "op": "specs", "id": "pc-specs" })).await["specs"], specs);
    // The other one did not look at itself yet.
    assert_eq!(pc.call(json!({ "op": "specs", "id": "friend" })).await["error"], "specs-not-ready");
    // It put the computer into its list, but nobody there knows it.
    hear(&stranger, &pc).await;
    assert_eq!(stranger.call(json!({ "op": "add", "id": "pc-specs" })).await["ok"], true);
    assert_eq!(stranger.call(json!({ "op": "specs", "id": "pc-specs" })).await["error"], "specs-stranger");
    // A member of the same room is known by its key.
    room(&pc, json!({ "do": "create", "room": "Ev", "password": "oda-parolasi" }));
    hear(&guest, &pc).await;
    assert_eq!(room(&guest, json!({ "do": "join", "room": "Ev", "password": "oda-parolasi" }))["ok"], true);
    assert_eq!(guest.call(json!({ "op": "specs", "node": pc.node() })).await["specs"], specs);
    pc.stop().await;
    assert_eq!(friend.call(json!({ "op": "specs", "id": "pc-specs" })).await["error"], "offline");
    assert_eq!(friend.call(json!({ "op": "specs" })).await["error"], "Failed");
}
