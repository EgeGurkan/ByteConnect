//! The rooms of this device: how it gets in, how the members keep their copies alike, and the tunnels
//! that the LAN bridge uses to reach the others (see `room.rs` for what a room is). A device can be in
//! several rooms at once. They know nothing of each other.
use crate::{
    book::Card,
    engine::{no, Engine, Res, Touch, PORT},
    keys::{canonical, digest, hex, now_ms, place_of_room, place_of_room_name, room_pass, unhex},
    room::{hash_room_password, Answer, Line, Member, Place, Room},
    wire,
};
use anyhow::Result;
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine as _,
};
use hmac::{Hmac, Mac};
use iroh::{
    endpoint::{Connection, RecvStream, SendStream},
    EndpointId, SecretKey,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::Sha256;
use spake2::{Ed25519Group, Identity, Password, Spake2};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    sync::Arc,
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    time::Instant,
};

const INVITE: &str = "byteconnect-oda:";
const JOIN_A: &[u8] = b"byte-connect room joiner";
const JOIN_B: &[u8] = b"byte-connect room member";

fn join_mac(shared: &[u8], side: &str, joiner: &str, responder: &str, rid: &str) -> [u8; 32] {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(shared).expect("any length is fine");
    for part in [side.as_bytes(), joiner.as_bytes(), responder.as_bytes(), rid.as_bytes()] {
        m.update(&(part.len() as u32).to_le_bytes());
        m.update(part);
    }
    m.finalize().into_bytes().into()
}

fn verify_join_mac(shared: &[u8], side: &str, joiner: &str, responder: &str, rid: &str, theirs: &[u8]) -> bool {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(shared).expect("any length is fine");
    for part in [side.as_bytes(), joiner.as_bytes(), responder.as_bytes(), rid.as_bytes()] {
        m.update(&(part.len() as u32).to_le_bytes());
        m.update(part);
    }
    m.verify_slice(theirs).is_ok()
}
const MAX_WRONG: usize = 10;
/// From all devices together. A new key costs nothing, so counting by device alone stops nobody.
const MAX_WRONG_IN_ALL: usize = 60;
const WRONG_WINDOW: Duration = Duration::from_secs(300);
/// The note of a room is written again after this time.
const NOTE_AGAIN: Duration = Duration::from_secs(600);
/// How many members a note names.
const IN_NOTE: usize = 3;
const INVITE_AGAIN: Duration = Duration::from_secs(300);
const MAX_INVITED: usize = 20;
/// A member whose app was deleted does not know the room any more.
const FORGOTTEN_MS: u64 = 10 * 60 * 1000;
const EVEN_OUT: Duration = Duration::from_secs(30);
const MAX_ROOMS: usize = 10;
const MAX_GROUPS: usize = 50;

const WRONG: &str = "Oda adı veya parola yanlış";
const NOBODY: &str = "Odadan kimse şu an çevrimiçi değil";
const KICKED: &str = "Bu cihaz odadan çıkarılmış. Bir üyenin ID'siyle katılma isteği gönderin";
const SLOW: &str = "Çok fazla deneme. 5 dakika sonra tekrar deneyin";
const FULL: &str = "En fazla 10 odada olunabilir. Önce birinden ayrılın";
const NOT_IN: &str = "Bu cihaz bir odada değil";
const OVER: &str = "group-over-short";
const OTHER_DEVICE: &str = "Bu ID şu an tanıdığınızdan başka bir cihazda. O cihaz sizinse önce parolasıyla bir kez bağlanın";

/// Waits until a member lets this device in.
#[derive(Serialize, Deserialize, Clone, Default)]
#[serde(default)]
pub struct Asked {
    /// The device that was asked.
    id: String,
    at: u64,
    rid: String,
    name: String,
    /// That device invited this one, and the user said yes.
    #[serde(default)]
    invited: bool,
}

/// Another device wants this one in its room. The user decides.
#[derive(Serialize, Deserialize, Clone, Default)]
#[serde(default)]
struct Invited {
    rid: String,
    /// The name of the room.
    name: String,
    /// Who invites: the public key.
    node: String,
    /// Display name reported by the inviter (fallback when not in `book`).
    by: String,
    at: u64,
}

/// One of the rooms of this device.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Slot {
    room: Room,
    /// The user switched its network off on this device.
    off: bool,
    /// Devices that this one invited, and when. They need no password.
    wanted: BTreeMap<String, u64>,
    /// The numbers of the chat lines on this device.
    lines: Vec<(u64, String)>,
    /// Lines that the user does not want to see any more. The others still have them.
    hidden: HashSet<String>,
    /// How this device was called when it last said so in the room. Another member may call it something
    /// else, and that stays until the device gets a new name.
    called: String,
    /// A member took this device out of the group. What was written until then stays to read.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    over: bool,
    /// Who brought this device into the group.
    #[serde(skip_serializing_if = "String::is_empty")]
    by: String,
    /// Whom this device added to the group, until that one has it.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    added: BTreeMap<String, u64>,
    #[serde(skip)]
    touch: HashMap<String, Touch>,
    #[serde(skip)]
    told: HashMap<String, Instant>,
    /// The last note, and when it was written.
    #[serde(skip)]
    noted: Option<(String, Instant)>,
}

#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Mine {
    /// The private key of this device. Its public half is the address of all its connections, and it
    /// shows the others in the rooms which member this is.
    pub key: String,
    rooms: Vec<Slot>,
    asking: Vec<Asked>,
    invited: Vec<Invited>,
    /// The names of rooms that a member took this device out of, until the user has seen it.
    removed_from: BTreeMap<String, String>,
    /// Rooms that this device left, and when.
    left: BTreeMap<String, u64>,
    /// Rooms that a member took this device out of, and when.
    out: BTreeMap<String, u64>,
    /// Members of the rooms of invitations.
    contacts: Vec<String>,
    last_line: u64,
    #[serde(skip)]
    asked: HashMap<String, Touch>,
    /// From a version that knew one room only.
    #[serde(skip_serializing)]
    room: Option<Room>,
    #[serde(skip_serializing)]
    wanted: BTreeMap<String, u64>,
    #[serde(skip_serializing)]
    lines: Vec<(u64, String)>,
}

#[derive(Serialize, Deserialize)]
struct Invite {
    r: String,
    n: Vec<String>,
}

/// A number for the app, which is the same on every device.
fn number(key: &str) -> u32 {
    u32::from_str_radix(key.get(..7).unwrap_or("0"), 16).unwrap_or(0)
}

fn list(v: &Value) -> Vec<String> {
    serde_json::from_value(v.clone()).unwrap_or_default()
}

impl Slot {
    /// A room of the LAN bridge, and not only a chat.
    fn is_lan(&self) -> bool {
        !self.room.group
    }

    /// Of a group this device may be out, and then it only keeps what it has.
    fn is_in(&self) -> bool {
        !self.over
    }

    fn number_lines(&mut self, last: &mut u64) {
        let known: HashSet<&String> = self.lines.iter().map(|(_, id)| id).collect();
        let news: Vec<String> = self.room.chat.iter().filter(|l| !known.contains(&l.id)).map(|l| l.id.clone()).collect();
        for id in news {
            *last += 1;
            self.lines.push((*last, id));
        }
        let there: HashSet<&String> = self.room.chat.iter().map(|l| &l.id).collect();
        self.lines.retain(|(_, id)| there.contains(id));
        self.hidden.retain(|id| there.contains(id));
    }

    fn shows(&self, l: &Line) -> bool {
        !l.dead && !self.hidden.contains(&l.id)
    }

    /// Another one when a line that the app has already is not the same any more.
    fn changes(&self) -> String {
        let mut all: Vec<String> = self.room.chat.iter().filter(|l| l.edit > 0).map(|l| format!("{}:{}", l.id, l.edit)).collect();
        all.extend(self.hidden.iter().cloned());
        all.sort();
        if all.is_empty() { String::new() } else { digest(&all.join(" ")) }
    }
}

impl Mine {
    /// Also reads the file of a version that knew one room.
    pub fn brought_up(mut self) -> Self {
        if let Some(room) = self.room.take() {
            let (wanted, lines) = (std::mem::take(&mut self.wanted), std::mem::take(&mut self.lines));
            self.rooms.push(Slot { room, wanted, lines, ..Default::default() });
        }
        self
    }

    fn slot(&mut self, rid: &str) -> Option<&mut Slot> {
        self.rooms.iter_mut().find(|s| s.room.rid == rid)
    }

    /// The room that the app means. It may leave out which one while there is only one.
    fn meant(&self, rid: &str) -> Res<usize> {
        if rid.is_empty() {
            let mut lan = self.rooms.iter().enumerate().filter(|(_, s)| s.is_lan()).map(|(i, _)| i);
            return lan.next().filter(|_| lan.next().is_none()).ok_or_else(|| NOT_IN.into());
        }
        self.rooms.iter().position(|s| s.room.rid == rid).ok_or_else(|| NOT_IN.into())
    }

    fn full(&self, rid: &str) -> bool {
        self.rooms.iter().filter(|s| s.is_lan()).count() >= MAX_ROOMS && self.rooms.iter().all(|s| s.room.rid != rid)
    }

    /// The room, as long as this device is in it.
    fn inside(&mut self, rid: &str) -> Option<&mut Slot> {
        self.slot(rid).filter(|s| s.is_in())
    }

    fn enter(&mut self, room: Room) {
        self.left.remove(&room.rid);
        self.out.remove(&room.rid);
        self.removed_from.remove(&room.rid);
        self.asking.retain(|a| a.rid != room.rid);
        self.invited.retain(|i| i.rid != room.rid);
        // Two rooms with the same addresses cannot both be on. The user decides which one is.
        // A group has none.
        let off = room.group || self.rooms.iter().any(|s| !s.off && s.room.subnet == room.subnet);
        match self.slot(&room.rid) {
            Some(s) => {
                s.room.merge(room);
                s.over = false;
            }
            None => self.rooms.push(Slot { room, off, ..Default::default() }),
        }
        self.number_lines();
    }

    /// The user is looking, or the network changed: no waiting until the next try.
    pub fn hurry(&mut self) {
        let all = self.rooms.iter_mut().flat_map(|s| s.touch.values_mut()).chain(self.asked.values_mut());
        all.for_each(|t| t.next = None);
    }

    /// This device is not in the room any more. It remembers that for those who do not know it yet.
    fn put_out(&mut self, rid: &str, at: u64, kicked: bool) {
        let Some(i) = self.rooms.iter().position(|s| s.room.rid == rid) else { return };
        if self.rooms[i].room.group {
            // Nobody takes away what the user has read. It goes when the user deletes the chat.
            let s = &mut self.rooms[i];
            s.over = true;
            s.touch.clear();
            s.added.clear();
            self.remember_out(rid.into(), at, true);
            return;
        }
        let room = self.rooms.remove(i).room;
        if kicked {
            self.removed_from.insert(rid.into(), room.name.v);
        }
        self.remember_out(room.rid, at, kicked);
    }

    /// The user leaves by itself. From a group that is the end of its chat here.
    fn walk_out(&mut self, rid: &str, at: u64) {
        let over = self.slot(rid).map_or(false, |s| s.over);
        self.rooms.retain(|s| s.room.rid != rid);
        if !over {
            self.remember_out(rid.into(), at, false);
        }
    }

    fn remember_out(&mut self, rid: String, at: u64, kicked: bool) {
        let rooms = if kicked { &mut self.out } else { &mut self.left };
        rooms.insert(rid, at);
        while rooms.len() > 50 {
            let oldest = rooms.iter().min_by_key(|(_, at)| **at).map(|(k, _)| k.clone());
            rooms.remove(&oldest.unwrap_or_default());
        }
    }

    fn number_lines(&mut self) {
        let Mine { rooms, last_line, .. } = self;
        rooms.iter_mut().for_each(|s| s.number_lines(last_line));
    }
}

/// Whether somebody asks under the name or the ID of a device that has another key.
fn is_known_as_another(known: &[(String, String)], key: &str, ask: &crate::room::Ask) -> bool {
    let called = [canonical(&ask.name), canonical(&ask.place.device)];
    // The device itself may have the same name as another one.
    known.iter().any(|(n, node)| node != key && called.contains(n)) && !known.iter().any(|(n, node)| node == key && *n == called[1])
}

impl Engine {
    pub fn room_key(&self) -> SecretKey {
        SecretKey::from_bytes(&unhex(&self.mine.lock().unwrap().key).unwrap_or([7; 32]))
    }

    fn my_key(&self) -> String {
        hex(self.room_key().public().as_bytes())
    }

    fn my_place(&self) -> Place {
        let s = self.settings();
        let node = self.net().map(|n| n.ep.id().to_string()).unwrap_or_default();
        let home = if s.lan_nets.is_some() {
            self.own_lans().into_iter().map(|i| i.ip.to_string()).collect()
        } else {
            self.own_ips().into_iter().map(|i| i.to_string()).collect()
        };
        Place { device: s.id, node, home, at: 0 }
    }

    /// What the others in a room get to know about this device. Which member it is they see from the
    /// connection itself.
    fn who(&self) -> Value {
        let place = self.my_place();
        json!({ "name": self.settings().name, "device": place.device, "home": place.home })
    }

    fn read_who(c: &Connection, v: &Value) -> (String, String, Place) {
        let text = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
        let (key, home) = (hex(c.remote_id().as_bytes()), serde_json::from_value(v["home"].clone()).unwrap_or_default());
        (key.clone(), text("name"), Place { device: text("device"), node: key, home, at: 0 })
    }

    /// In a room or a group with this device.
    pub(crate) fn is_member(&self, node: &str) -> bool {
        self.mine.lock().unwrap().rooms.iter().any(|s| s.is_in() && s.room.has(node))
    }

    pub(crate) fn is_lan_member(&self, node: &str) -> bool {
        self.mine.lock().unwrap().rooms.iter().any(|s| s.is_lan() && s.room.has(node))
    }

    /// Other members in any of this device's LAN rooms: `(device_id, node, display_name, home_ips)`.
    pub(crate) fn room_wake_candidates(&self) -> Vec<(String, String, String, Vec<String>)> {
        let my_node = self.node();
        let m = self.mine.lock().unwrap();
        let mut by_node: HashMap<String, (String, String, Vec<String>)> = HashMap::new();
        for slot in m.rooms.iter().filter(|s| s.is_lan()) {
            for (_, member) in slot.room.inside() {
                if member.place.node.is_empty() || member.place.node == my_node {
                    continue;
                }
                let entry = by_node.entry(member.place.node.clone()).or_insert_with(|| {
                    let name = if member.name.v.is_empty() {
                        member.place.device.clone()
                    } else {
                        member.name.v.clone()
                    };
                    (member.place.device.clone(), name, Vec::new())
                });
                if entry.0.is_empty() && !member.place.device.is_empty() {
                    entry.0 = member.place.device.clone();
                }
                for ip in &member.place.home {
                    if !entry.2.contains(ip) {
                        entry.2.push(ip.clone());
                    }
                }
            }
        }
        by_node
            .into_iter()
            .map(|(node, (id, name, home))| (id, node, name, home))
            .collect()
    }

    /// Counts a try before it gets an answer, so that many at the same time are not more tries than one
    /// after the other. None when there were too many.
    fn take_try(&self, who: &str) -> Option<Instant> {
        let mut w = self.wrong.lock().unwrap();
        w.retain(|_, t| {
            t.retain(|t| t.elapsed() < WRONG_WINDOW);
            !t.is_empty()
        });
        let all: usize = w.values().map(|t| t.len()).sum();
        if w.get(who).map_or(all >= MAX_WRONG_IN_ALL, |t| t.len() >= MAX_WRONG) {
            return None;
        }
        let now = Instant::now();
        w.entry(who.to_owned()).or_default().push(now);
        Some(now)
    }

    /// The password was right, so it was not a wrong try.
    fn give_back(&self, who: &str, at: Instant) {
        if let Some(t) = self.wrong.lock().unwrap().get_mut(who) {
            if let Some(i) = t.iter().position(|t| *t == at) {
                t.remove(i);
            }
        }
    }

    // ---- what other devices ask ----

    pub async fn room_called(self: &Arc<Self>, c: &Connection, v: Value, mut s: SendStream, mut r: RecvStream) -> Result<()> {
        let (key, name, place) = Self::read_who(c, &v["who"]);
        let friend = self.book.lock().unwrap().by_node(&key).filter(|d| d.is_friend()).map(|d| canonical(&d.card.id));
        let op = v["op"].as_str().unwrap_or_default();
        let rid = v["rid"].as_str().unwrap_or_default().to_owned();
        if op == "sync" {
            return self.room_sync_called(key, v, s, r).await;
        }
        if op == "join" {
            return self.join_called(c, v, key, name, place, s, r).await;
        }
        if op == "file" {
            return self.room_file_called(c, &key, &v, s).await;
        }
        let reply = match op {
            "chat" => {
                let line: Option<Line> = serde_json::from_value(v["line"].clone()).ok();
                let mut added = false;
                if let Some(line) = line.filter(|l| l.who == key) {
                    let mut m = self.mine.lock().unwrap();
                    if let Some(slot) = m.inside(&rid) {
                        added = slot.room.merge_line(line);
                        if added {
                            m.number_lines();
                        }
                    }
                }
                if added {
                    self.news();
                    // A file that belongs to it is fetched at once.
                    self.tend_room_files();
                }
                json!({ "ok": true })
            }
            "ask" => {
                let have = list(&v["have"]);
                let room_name = v["room"].as_str().unwrap_or_default().trim();
                let mut m = self.mine.lock().unwrap();
                let none = m.rooms.iter().all(|s| !s.is_lan());
                let which = |r: &&mut Room| {
                    if !rid.is_empty() {
                        r.rid == rid
                    } else if !room_name.is_empty() {
                        r.discoverable.v && r.is_called(room_name)
                    } else {
                        !have.contains(&r.rid)
                    }
                };
                let mut rooms: Vec<&mut Room> = m.rooms.iter_mut().filter(|s| s.is_lan()).map(|s| &mut s.room).filter(which).collect();
                match &mut rooms[..] {
                    [] => no(if none || !room_name.is_empty() { "none" } else { "same" }),
                    [room] if room.has(&key) => json!({ "ok": true, "doc": room.for_member(&key) }),
                    [room] => match room.ask(&key, &name, place) {
                        Ok(()) => json!({ "ok": true, "rid": room.rid, "name": room.name.v }),
                        Err(e) => json!({ "error": e }),
                    },
                    // The names are for friends only.
                    _ if friend.is_none() => no("which"),
                    several => {
                        let names: Vec<Value> = several.iter().map(|r| json!({ "rid": r.rid, "name": r.name.v })).collect();
                        json!({ "ok": true, "rooms": names })
                    }
                }
            }
            "asked" => {
                let m = self.mine.lock().unwrap();
                let rooms: Vec<&Room> = m.rooms.iter().filter(|s| s.is_lan()).map(|s| &s.room).filter(|r| rid.is_empty() || r.rid == rid).collect();
                let open = |r: &&&Room| r.asks.get(&key).map_or(false, |a| a.answer == Answer::Open);
                if let Some(room) = rooms.iter().find(|r| r.has(&key)) {
                    json!({ "ok": true, "doc": room.for_member(&key) })
                } else if rooms.iter().any(|r| open(&r)) {
                    json!({ "ok": true, "open": true })
                } else {
                    no("no")
                }
            }
            "unask" => {
                for s in &mut self.mine.lock().unwrap().rooms {
                    if (rid.is_empty() || s.room.rid == rid) && s.room.asks.contains_key(&key) {
                        s.room.answer(&key, false).ok();
                    }
                }
                json!({ "ok": true })
            }
            // This member was taken out. It hears that when it asks, and gets no copy before.
            "look" => {
                let inside = self.mine.lock().unwrap().inside(&rid).map_or(false, |s| s.room.has(&key));
                if inside {
                    self.look(rid, key, place);
                }
                json!({ "ok": true })
            }
            // Another device added this one to a group.
            "added" if friend.is_none() && !self.is_member(&key) => no("stranger"),
            "added" => self.added_to(&key, &name, v["doc"].clone()),
            // Another device wants this one in its room. The user gets asked.
            "invite" if friend.is_none() && !self.is_member(&key) && !self.is_neighbour(&key) => no("stranger"),
            "invite" => {
                let mut m = self.mine.lock().unwrap();
                let rname = crate::room::clean(v["name"].as_str().unwrap_or_default(), "").unwrap_or_default();
                let known = m.slot(&rid).is_some() || m.asking.iter().any(|a| a.rid == rid);
                if rid.len() != 32 || rname.is_empty() {
                    no("bad")
                } else {
                    if !known {
                        let by = if name.trim().is_empty() { place.device.clone() } else { name.clone() };
                        m.invited.retain(|i| i.rid != rid);
                        m.invited.truncate(MAX_INVITED - 1);
                        m.invited.push(Invited { rid, name: rname, node: key, by, at: now_ms() });
                    }
                    json!({ "ok": true })
                }
            }
            // An invited device says yes, or no.
            "take" => {
                let mut m = self.mine.lock().unwrap();
                let wanted = |s: &Slot| s.is_lan() && s.wanted.contains_key(&key) || friend.as_ref().map_or(false, |id| s.wanted.contains_key(id));
                match m.slot(&rid) {
                    Some(s) if s.is_lan() && s.room.has(&key) => json!({ "ok": true, "doc": s.room.for_member(&key) }),
                    Some(s) if wanted(s) => {
                        s.wanted.remove(&key);
                        if let Some(id) = &friend {
                            s.wanted.remove(id);
                        }
                        match s.room.let_in(&key, &name, place) {
                            Ok(()) => json!({ "ok": true, "doc": s.room.for_member(&key) }),
                            Err(e) => json!({ "error": e }),
                        }
                    }
                    _ => no("no"),
                }
            }
            "refuse" => {
                if let Some(s) = self.mine.lock().unwrap().slot(&rid) {
                    s.wanted.remove(&key);
                    if let Some(id) = &friend {
                        s.wanted.remove(id);
                    }
                }
                json!({ "ok": true })
            }
            _ => no("not here"),
        };
        if matches!(op, "join" | "ask" | "unask" | "invite" | "take" | "refuse" | "added") {
            self.news();
        }
        wire::send(&mut s, &reply).await?;
        s.finish().ok();
        r.stop(0u32.into()).ok();
        Ok(())
    }

    async fn join_called(
        self: &Arc<Self>,
        c: &Connection,
        v: Value,
        key: String,
        name: String,
        place: Place,
        mut s: SendStream,
        mut r: RecvStream,
    ) -> Result<()> {
        let who = c.remote_id().to_string();
        let name_of_room = v["room"].as_str().unwrap_or_default().to_owned();
        let rooms: Vec<Room> = {
            let m = self.mine.lock().unwrap();
            m.rooms.iter().filter(|s| s.is_lan()).map(|s| &s.room).filter(|r| r.is_called(&name_of_room)).cloned().collect()
        };
        let tried = if rooms.is_empty() { None } else { self.take_try(&who) };
        let reply = if rooms.is_empty() {
            no("none")
        } else if tried.is_none() {
            no("slow")
        } else if v["v"] == 2 {
            // SPAKE2 zero-knowledge password proof: no plaintext password ever crosses the network.
            let point_a = v["spake"].as_str().and_then(|t| unhex::<33>(t));
            let mine_key = self.my_key();
            let chosen = rooms.iter().find(|r| !r.pass.v.is_empty());
            match (point_a, chosen) {
                (Some(point_a), Some(room)) => {
                    let (state, point_b) = Spake2::<Ed25519Group>::start_b(
                        &Password::new(room.pass.v.as_bytes()),
                        &Identity::new(JOIN_A),
                        &Identity::new(JOIN_B),
                    );
                    if let Ok(shared) = state.finish(&point_a) {
                        let server_mac = join_mac(&shared, "server", &key, &mine_key, &room.rid);
                        wire::send(
                            &mut s,
                            &json!({ "spake": hex(&point_b), "mac": hex(&server_mac), "rid": room.rid }),
                        )
                        .await?;
                        let proof: Option<Value> = wire::receive(&mut r, 4096).await.ok();
                        let client_mac = proof.as_ref().and_then(|p| p["mac"].as_str()).and_then(|t| unhex::<32>(t));
                        if let Some(mac) = client_mac.filter(|m| verify_join_mac(&shared, "client", &key, &mine_key, &room.rid, m)) {
                            let _ = mac;
                            tried.into_iter().for_each(|at| self.give_back(&who, at));
                            self.complete_join(&room.rid, &key, &name, place)
                        } else {
                            no("wrong")
                        }
                    } else {
                        no("wrong")
                    }
                }
                _ => no("wrong"),
            }
        } else {
            // Legacy v1 joiner compatibility: run Argon2 off the async worker threads.
            let password = v["password"].as_str().unwrap_or_default().to_owned();
            let matched = tokio::task::spawn_blocking(move || {
                rooms.into_iter().find(|r| r.password_fits(&password)).map(|r| r.rid)
            })
            .await
            .ok()
            .flatten();
            match matched {
                Some(rid) => {
                    tried.into_iter().for_each(|at| self.give_back(&who, at));
                    self.complete_join(&rid, &key, &name, place)
                }
                None => no("wrong"),
            }
        };
        if reply["ok"] == true {
            self.news();
        }
        wire::send(&mut s, &reply).await?;
        s.finish().ok();
        r.stop(0u32.into()).ok();
        Ok(())
    }

    fn complete_join(&self, rid: &str, key: &str, name: &str, place: Place) -> Value {
        let mut m = self.mine.lock().unwrap();
        let Some(room) = m.slot(rid).map(|s| &mut s.room) else { return no("none") };
        // Also under a new key, after the app was installed again.
        let kicked = room.was_kicked(key) || room.members.values().any(|m| m.kicked && !m.is_in() && m.place.device == place.device);
        if kicked && !room.has(key) {
            return no("kicked");
        }
        match room.let_in(key, name, place) {
            Ok(()) => json!({ "ok": true, "doc": room.for_member(key) }),
            Err(e) => json!({ "error": e }),
        }
    }

    async fn room_sync_called(self: &Arc<Self>, key: String, v: Value, mut s: SendStream, mut r: RecvStream) -> Result<()> {
        let mine = self.my_key();
        let rid = v["rid"].as_str().unwrap_or_default();
        let (reply, more) = {
            let m = self.mine.lock().unwrap();
            match m.rooms.iter().filter(|s| s.is_in()).map(|s| &s.room).find(|r| r.rid == rid) {
                None => match m.left.get(rid).or(m.out.get(rid)) {
                    Some(at) => (json!({ "e": "left", "at": at, "kicked": !m.left.contains_key(rid) }), false),
                    None => (no("unknown"), false),
                },
                Some(room) if !room.has(&key) => {
                    let m = room.members.get(&key);
                    (json!({ "e": "out", "gone": m.map_or(0, |m| m.gone), "kicked": m.map_or(false, |m| m.kicked) }), false)
                }
                Some(room) if v["digest"] == room.digest(&mine, &key).as_str() => (json!({ "ok": true, "same": true }), false),
                Some(room) => (json!({ "ok": true, "doc": room.for_member(&key) }), true),
            }
        };
        wire::send(&mut s, &reply).await?;
        if more {
            let doc: Room = wire::receive(&mut r, wire::MAX_NOTE).await?;
            self.take(doc);
        }
        s.finish().ok();
        Ok(())
    }

    /// Takes the copy of another member. Returns whether something changed.
    fn take(self: &Arc<Self>, doc: Room) -> bool {
        let mine = self.my_key();
        let mut m = self.mine.lock().unwrap();
        let Some(room) = m.inside(&doc.rid).map(|s| &mut s.room) else { return false };
        let before = room.clone();
        room.merge(doc);
        if *room == before {
            return false;
        }
        if !room.has(&mine) {
            let (gone, kicked) = (room.members.get(&mine).map_or(0, |m| m.gone), room.was_kicked(&mine));
            m.put_out(&before.rid, gone, kicked);
        } else {
            m.number_lines();
        }
        drop(m);
        self.news();
        self.tell_those_out(&before);
        true
    }

    fn look(self: &Arc<Self>, rid: String, key: String, place: Place) {
        let me = self.clone();
        tokio::spawn(async move { me.even_out(&rid, &key, &place).await });
    }

    /// Calls the devices that are not in the room any more since `before`, so that they ask at once.
    fn tell_those_out(self: &Arc<Self>, before: &Room) {
        let out: Vec<Connection> = {
            let mut m = self.mine.lock().unwrap();
            let Some(room) = m.slot(&before.rid).map(|s| &s.room) else { return };
            let gone = before.inside().filter(|(k, _)| room.was_kicked(k));
            gone.filter_map(|(_, m)| self.live(m.place.node.parse().ok()?)).collect()
        };
        for c in out {
            let (me, rid) = (self.clone(), before.rid.clone());
            tokio::spawn(async move {
                let v = json!({ "op": "look", "who": me.who(), "rid": rid });
                me.ask(&c, "room", v).await.map(|_| ())
            });
        }
    }

    pub async fn lan_called(self: &Arc<Self>, c: &Connection, v: Value, mut s: SendStream, r: RecvStream) -> Result<()> {
        let port = || {
            let mut m = self.mine.lock().unwrap();
            let room = &m.slot(v["rid"].as_str()?).filter(|s| s.is_lan())?.room;
            room.has(&hex(c.remote_id().as_bytes())).then(|| self.port_of(room))?
        };
        let Some(port) = port() else { return wire::send(&mut s, &no("not here")).await };
        let Ok(tcp) = TcpStream::connect(("127.0.0.1", port)).await else {
            return wire::send(&mut s, &no("off")).await;
        };
        wire::send(&mut s, &json!({ "ok": true })).await?;
        self.carry_app(c, s, r, tcp).await
    }

    // ---- keeping the copies alike ----

    pub(crate) async fn member_link(self: &Arc<Self>, p: &Place) -> Res<Connection> {
        let node: EndpointId = p.node.parse().map_err(|_| "offline")?;
        let mut hints: Vec<String> = p.home.iter().map(|h| format!("{h}:{PORT}")).collect();
        hints.extend(self.peer_hints(&node));
        self.reach(node, &hints).await
    }

    /// Its copy may be old. No waiting until the next try.
    pub fn member_is_back(&self, node: EndpointId) {
        for Slot { room, touch, .. } in &mut self.mine.lock().unwrap().rooms {
            for (key, _) in room.inside().filter(|(_, m)| m.place.node == node.to_string()) {
                if let Some(t) = touch.get_mut(key) {
                    t.next = None;
                }
            }
        }
    }

    pub async fn tend_room(self: &Arc<Self>) {
        let mine = self.my_key();
        let (place, name) = (self.my_place(), self.settings().name);
        let mut work: Vec<(String, String, Place)> = vec![];
        let mut wanted: Vec<(String, String)> = vec![];
        let mut asking: Vec<Asked> = vec![];
        let mut moved = false;
        {
            let mut m = self.mine.lock().unwrap();
            m.number_lines();
            let Mine { rooms, asking: a, asked, invited, .. } = &mut *m;
            for Slot { room, touch, wanted: w, told, called, .. } in rooms.iter_mut().filter(|s| s.is_in()) {
                moved |= room.place(&mine, place.clone());
                if *called != name && !name.trim().is_empty() {
                    called.clone_from(&name);
                    room.now_called(&mine, &name);
                    moved = true;
                }
                for (key, member) in room.inside().filter(|(k, _)| **k != mine) {
                    let node = member.place.node.parse::<EndpointId>().ok();
                    let live = node.map_or(false, |n| self.live(n).is_some());
                    let t = touch.entry(key.clone()).or_default();
                    let fresh = t.at.map_or(false, |at| at.elapsed() < EVEN_OUT);
                    if t.due() && !(live && fresh && t.synced == room.digest(&mine, key)) {
                        t.busy = true;
                        work.push((room.rid.clone(), key.clone(), member.place.clone()));
                    }
                }
                let old = now_ms().saturating_sub(7 * 24 * 3600 * 1000);
                w.retain(|_, at| *at > old);
                for id in w.keys().filter(|id| self.live_device(id).is_some()) {
                    if told.get(id).map_or(true, |t| t.elapsed() > INVITE_AGAIN) {
                        told.insert(id.clone(), Instant::now());
                        wanted.push((room.rid.clone(), id.clone()));
                    }
                }
            }
            let old = now_ms().saturating_sub(7 * 24 * 3600 * 1000);
            invited.retain(|i| i.at > old);
            for a in a {
                let t = asked.entry(a.key()).or_default();
                if t.due() {
                    t.busy = true;
                    asking.push(a.clone());
                }
            }
        }
        if moved {
            self.news();
        }
        for (rid, key, place) in work {
            let me = self.clone();
            tokio::spawn(async move {
                let ok = me.even_out(&rid, &key, &place).await.is_ok();
                if let Some(t) = me.mine.lock().unwrap().slot(&rid).and_then(|s| s.touch.get_mut(&key)) {
                    t.done(ok);
                }
            });
        }
        for (rid, id) in wanted {
            let me = self.clone();
            tokio::spawn(async move { me.invite(&rid, &id, false).await });
        }
        self.tend_notes();
        self.tend_room_files();
        for a in asking {
            let me = self.clone();
            tokio::spawn(async move {
                let ok = me.am_i_in(&a).await;
                if let Some(t) = me.mine.lock().unwrap().asked.get_mut(&a.key()) {
                    t.done(ok);
                    t.next = Some(Instant::now() + Duration::from_secs(4));
                }
            });
        }
    }

    /// Whether this ID belongs to a device that this one knows by its key, and `node` is another one. An
    /// ID is only a name: anybody can take it while the real device is away.
    pub(crate) fn is_other_device(&self, id: &str, node: &str) -> bool {
        let id = canonical(id);
        let known = self.book.lock().unwrap().device(&id).filter(|d| d.known && !d.node.is_empty()).map(|d| d.node.clone());
        if let Some(known) = known {
            return known != node;
        }
        let m = self.mine.lock().unwrap();
        let mut owners = m.rooms.iter().filter(|s| s.is_lan()).flat_map(|s| s.room.inside()).map(|(_, m)| &m.place).filter(|p| canonical(&p.device) == id).peekable();
        owners.peek().is_some() && owners.all(|p| p.node != node)
    }

    /// Asks a device whether it wants to come into a room of this one. Returns whether it knows this
    /// device, or nothing while it is away.
    async fn invite(self: &Arc<Self>, rid: &str, id: &str, dial: bool) -> Option<Res<bool>> {
        let c = match self.live_device(id) {
            Some(c) => c,
            None if dial => self.link(id, &[]).await.ok()?,
            None => return None,
        };
        let peer_key = hex(c.remote_id().as_bytes());
        if self.is_other_device(id, &peer_key) {
            // The invitation waits for the real one.
            return Some(Err(OTHER_DEVICE.into()));
        }
        let (name, inside) = {
            let mut m = self.mine.lock().unwrap();
            let slot = m.slot(rid)?;
            let inside = slot.room.has(&peer_key);
            if !inside {
                slot.wanted.insert(peer_key.clone(), now_ms());
            }
            (slot.room.name.v.clone(), inside)
        };
        let (_, _, r) = self.ask(&c, "room", json!({ "op": "invite", "who": self.who(), "rid": rid, "name": name })).await.ok()?;
        if inside || r["e"].is_string() {
            if let Some(s) = self.mine.lock().unwrap().slot(rid) {
                s.wanted.remove(id);
                s.wanted.remove(&peer_key);
            }
            self.news();
        }
        Some(Ok(r["ok"] == true))
    }

    /// The members leave a note where whoever knows the name and the password finds it,
    /// and a second note by room name alone so passwordless join requests can locate the room.
    fn tend_notes(self: &Arc<Self>) {
        let Some(net) = self.net() else { return };
        if net.notes.is_none() {
            return;
        }
        let relay = net.ep.addr().relay_urls().next().cloned();
        let mine = self.my_key();
        let mut work = vec![];
        for Slot { room, noted, .. } in &mut self.mine.lock().unwrap().rooms {
            if room.pass.v.is_empty() || !room.has(&mine) {
                continue;
            }
            // This device first, and some others that are there.
            let others = room.inside().filter(|(k, _)| **k != mine).filter_map(|(k, _)| k.parse::<EndpointId>().ok()).filter(|n| self.live(*n).is_some());
            let all: Vec<String> = mine.parse::<EndpointId>().into_iter().chain(others).take(IN_NOTE).map(|n| URL_SAFE_NO_PAD.encode(n.as_bytes())).collect();
            let discoverable = room.discoverable.v;
            let now = format!("{} {} {} {:?}", room.name.v, room.pass.v, discoverable, relay);
            if noted.as_ref().map_or(true, |(was, at)| *was != now || at.elapsed() > NOTE_AGAIN) {
                *noted = Some((now, Instant::now()));
                work.push((room.rid.clone(), room.name.v.clone(), room.pass.v.clone(), discoverable, all.join(" ")));
            }
        }
        for (rid, rname, rpass, discoverable, text) in work {
            let (me, relay) = (self.clone(), relay.clone());
            tokio::spawn(async move {
                let keys = tokio::task::spawn_blocking(move || {
                    let by_pass = place_of_room(&rname, &rpass);
                    let by_name = discoverable.then(|| place_of_room_name(&rname));
                    (by_pass, by_name)
                })
                .await;
                let Ok((by_pass, by_name)) = keys else { return };
                let failed = match by_name {
                    Some(by_name) => {
                        let (a, b) = tokio::join!(me.write_note(&by_pass, &text, relay.clone()), me.write_note(&by_name, &text, relay));
                        a.is_err() || b.is_err()
                    }
                    None => me.write_note(&by_pass, &text, relay).await.is_err(),
                };
                if failed {
                    tokio::time::sleep(Duration::from_secs(20)).await;
                    if let Some(s) = me.mine.lock().unwrap().slot(&rid) {
                        s.noted = None;
                    }
                }
            });
        }
    }

    fn decode_note_members(text: &str, relay: Option<String>) -> Vec<(EndpointId, Vec<String>)> {
        let relay_hint: Vec<String> = relay.into_iter().map(|r| format!("relay {r}")).collect();
        text.split(' ')
            .take(IN_NOTE)
            .filter_map(|n| EndpointId::from_bytes(&URL_SAFE_NO_PAD.decode(n).ok()?.try_into().ok()?).ok())
            .map(|id| (id, relay_hint.clone()))
            .collect()
    }

    /// The members that left a note for whoever knows this name and this password.
    async fn members_from_note(&self, name: &str, pass: &str) -> Vec<(EndpointId, Vec<String>)> {
        let (name, pass) = (name.to_owned(), pass.to_owned());
        let Ok(at) = tokio::task::spawn_blocking(move || place_of_room(&name, &pass).public()).await else { return vec![] };
        let Some((text, relay)) = self.read_note(at).await else { return vec![] };
        Self::decode_note_members(&text, relay)
    }

    /// The members that left a note under this exact room name alone, for passwordless join requests.
    async fn members_from_room_name(&self, name: &str) -> Vec<(EndpointId, Vec<String>)> {
        let name = name.to_owned();
        let Ok(at) = tokio::task::spawn_blocking(move || place_of_room_name(&name).public()).await else { return vec![] };
        let Some((text, relay)) = self.read_note(at).await else { return vec![] };
        Self::decode_note_members(&text, relay)
    }

    async fn even_out(self: &Arc<Self>, rid: &str, key: &str, place: &Place) -> Res<()> {
        let c = self.member_link(place).await?;
        let mine = self.my_key();
        let (mut digest, group) = self.mine.lock().unwrap().inside(rid).map(|s| (s.room.digest(&mine, key), s.room.group)).ok_or("no room")?;
        let v = json!({ "op": "sync", "who": self.who(), "rid": rid, "digest": &digest });
        let (mut s, _r, mut reply) = self.ask(&c, "room", v).await.map_err(|_| "offline")?;
        match reply["e"].as_str() {
            Some("out") => {
                let gone = reply["gone"].as_u64().unwrap_or(0);
                let mut m = self.mine.lock().unwrap();
                let joined = m.slot(rid).and_then(|s| s.room.members.get(&mine)).map(|me| me.joined);
                if joined.map_or(false, |joined| joined <= gone) {
                    m.put_out(rid, gone, reply["kicked"] == true);
                } else if let Some(t) = m.slot(rid).and_then(|s| s.touch.get_mut(key)) {
                    // Let in again, which that member still has to hear from somebody else.
                    t.synced = digest;
                    return Ok(());
                }
                drop(m);
                self.news();
                return Ok(());
            }
            Some(e @ ("left" | "unknown")) => {
                let at = reply["at"].as_u64().unwrap_or(0);
                let went = |m: &Member| e == "left" && at >= m.joined;
                if group {
                    let still = self.mine.lock().unwrap().inside(rid).and_then(|s| s.room.members.get(key)).map_or(false, |m| m.is_in() && !went(m));
                    if still {
                        // It was added while it was away. Any member brings it the news.
                        // An older version does not know groups. It is asked again later.
                        return self.hand_over(&c, rid, key).await.and_then(|how| if how == "old" { Err("old".into()) } else { Ok(()) });
                    }
                }
                let mut m = self.mine.lock().unwrap();
                let mut news = false;
                if let Some(slot) = m.slot(rid) {
                    let should_leave = slot.room.members.get(key).map_or(false, |member| {
                        member.is_in() && (went(member) || e == "unknown" && now_ms() > member.joined + FORGOTTEN_MS)
                    });
                    if should_leave {
                        let kicked = reply["kicked"] == true;
                        let joined = slot.room.members.get(key).map_or(0, |mb| mb.joined);
                        let gone = if e == "left" && at > joined { at } else { now_ms().max(joined + 1) };
                        slot.room.leave_at(key, gone, kicked);
                        news = true;
                    }
                }
                drop(m);
                if news {
                    self.news();
                }
                return Err("not in".into());
            }
            Some(e) => return Err(e.into()),
            None => {}
        }
        if reply["same"] != true {
            let doc: Room = serde_json::from_value(reply["doc"].take()).map_err(|_| "offline")?;
            self.take(doc);
            let back = self.mine.lock().unwrap().slot(rid).map(|s| (s.room.for_member(key), s.room.digest(&mine, key)));
            if let Some((back, now)) = back {
                wire::send(&mut s, &back).await.map_err(|_| "offline")?;
                // This is what the other side has now. The room may already be another one again.
                digest = now;
            }
            s.finish().ok();
            tokio::time::timeout(Duration::from_secs(5), s.stopped()).await.ok();
        }
        if let Some(t) = self.mine.lock().unwrap().slot(rid).and_then(|s| s.touch.get_mut(key)) {
            t.synced = digest;
        }
        Ok(())
    }

    async fn am_i_in(self: &Arc<Self>, a: &Asked) -> bool {
        // Whoever invited is known by the public key.
        let c = match a.id.parse() {
            Ok(node) => self.reach(node, &[]).await,
            Err(_) => self.link(&a.id, &[]).await,
        };
        let Ok(c) = c else { return false };
        let v = json!({ "op": if a.invited { "take" } else { "asked" }, "who": self.who(), "rid": a.rid });
        let Ok((_, _, mut reply)) = self.ask(&c, "room", v).await else { return false };
        let doc = serde_json::from_value(reply["doc"].take()).ok().and_then(Room::accept);
        let mine = self.my_key();
        let mut m = self.mine.lock().unwrap();
        // The user may have withdrawn the request meanwhile.
        if m.asking.iter().all(|x| x.key() != a.key()) {
            return true;
        }
        match doc.filter(|d| d.has(&mine)) {
            Some(room) => m.enter(room),
            // Somebody said no, or the room is gone.
            None if reply["e"].is_string() => {}
            None => return true,
        }
        m.asking.retain(|x| x.key() != a.key());
        m.asked.remove(&a.key());
        drop(m);
        self.news();
        true
    }

    // ---- groups ----

    /// A device that this one knows, from the list or from a room, as a member of a group.
    fn as_member(&self, node: &str) -> Option<(String, Place)> {
        let known = self.book.lock().unwrap().by_node(node).filter(|d| d.is_friend()).map(|d| d.card.clone());
        if let Some(card) = known {
            let mut home: Vec<String> = card.addrs.iter().filter_map(|a| Some(a.parse::<std::net::SocketAddr>().ok()?.ip().to_string())).collect();
            home.dedup();
            // One that did not say yet what it is called.
            let name = if card.name.is_empty() { card.id.clone() } else { card.name };
            return Some((name, Place { device: card.id, node: node.into(), home, at: 0 }));
        }
        let m = self.mine.lock().unwrap();
        let mut all = m.rooms.iter().filter(|s| s.is_in()).flat_map(|s| s.room.inside());
        all.find(|(_, m)| m.place.node == node).map(|(_, m)| (m.name.v.clone(), Place { at: 0, ..m.place.clone() }))
    }

    /// The user begins a group with these devices, or brings them into one. Whoever is away gets it later.
    async fn gather(self: &Arc<Self>, new: bool, rid: &str, name: &str, nodes: Vec<String>) -> Value {
        let error = |e: &str| json!({ "error": e });
        let mine = self.my_key();
        let all: Vec<_> = nodes.iter().filter(|n| **n != mine).filter_map(|n| Some((n.clone(), self.as_member(n)?))).collect();
        if all.is_empty() {
            return error("group-nobody");
        }
        let rid = if new {
            let room = match Room::group(name, &mine, &self.settings().name, self.my_place()) {
                Ok(r) => r,
                Err(e) => return error(&e),
            };
            let rid = room.rid.clone();
            let mut m = self.mine.lock().unwrap();
            if m.rooms.iter().filter(|s| !s.is_lan()).count() >= MAX_GROUPS {
                return error("group-too-many");
            }
            m.enter(room);
            rid
        } else {
            rid.to_owned()
        };
        {
            let mut m = self.mine.lock().unwrap();
            let Some(s) = m.slot(&rid).filter(|s| !s.is_lan()) else { return error("Failed") };
            if s.over {
                return error(OVER);
            }
            for (node, (name, place)) in &all {
                if s.room.has(node) {
                    continue;
                }
                if let Err(e) = s.room.let_in(node, name, place.clone()) {
                    return error(&e);
                }
                s.added.insert(node.clone(), now_ms());
            }
        }
        self.news();
        let mut told = tokio::task::JoinSet::new();
        for (node, (name, place)) in all {
            let (me, rid) = (self.clone(), rid.clone());
            told.spawn(async move {
                let work = async {
                    let c = me.member_link(&place).await?;
                    me.hand_over(&c, &rid, &node).await
                };
                let how = tokio::time::timeout(Duration::from_secs(5), work).await;
                (name, how.ok().and_then(Res::ok).unwrap_or("away"))
            });
        }
        let mut out: BTreeMap<&str, Vec<String>> = BTreeMap::new();
        while let Some(r) = told.join_next().await {
            if let Ok((name, how)) = r {
                out.entry(how).or_default().push(name);
            }
        }
        if new {
            let mut m = self.mine.lock().unwrap();
            if m.slot(&rid).map_or(true, |s| s.room.inside().count() < 2) {
                m.rooms.retain(|s| s.room.rid != rid);
                drop(m);
                self.news();
                return error("group-strangers");
            }
        }
        json!({ "ok": true, "rid": rid, "away": out.get("away"), "old": out.get("old"), "strangers": out.get("stranger") })
    }

    /// Brings a group to somebody who was added to it.
    async fn hand_over(self: &Arc<Self>, c: &Connection, rid: &str, key: &str) -> Res<&'static str> {
        let doc = self.mine.lock().unwrap().inside(rid).filter(|s| s.room.has(key)).map(|s| s.room.for_member(key)).ok_or("no room")?;
        let v = json!({ "op": "added", "who": self.who(), "rid": rid, "doc": doc });
        let (_, _, r) = self.ask(c, "room", v).await.map_err(|_| "offline")?;
        let mut m = self.mine.lock().unwrap();
        let s = m.slot(rid).ok_or("no room")?;
        let how = match r["e"].as_str() {
            None if r["ok"] == true => {
                s.added.remove(key);
                return Ok("in");
            }
            // It does not know whom to trust here. Another member may still be known there.
            Some("stranger") if s.added.remove(key).is_some() => {
                s.room.leave(key, false);
                "stranger"
            }
            Some("stranger") => return Err("not in".into()),
            Some("not here") => return Ok("old"),
            Some("left") => {
                if let Some(joined) = s.room.members.get(key).filter(|m| m.is_in()).map(|m| m.joined) {
                    let gone = r["at"].as_u64().unwrap_or(0).max(joined + 1);
                    s.room.leave_at(key, gone, false);
                }
                "left"
            }
            _ => return Err("not in".into()),
        };
        drop(m);
        self.news();
        Ok(how)
    }

    /// Somebody added this device to a group.
    fn added_to(&self, key: &str, name: &str, doc: Value) -> Value {
        let mine = self.my_key();
        let doc = serde_json::from_value(doc).ok().and_then(Room::accept);
        let Some(doc) = doc.filter(|d| d.group && d.has(key) && d.has(&mine)) else { return no("bad") };
        let by = {
            let b = self.book.lock().unwrap();
            let known = b.by_node(key).map(|d| if d.alias.is_empty() { d.card.name.clone() } else { d.alias.clone() });
            known.filter(|n| !n.is_empty()).unwrap_or_else(|| name.chars().filter(|c| !c.is_control()).take(40).collect())
        };
        let mut m = self.mine.lock().unwrap();
        let rid = doc.rid.clone();
        let joined = doc.members[&mine].joined;
        let gone = m.left.get(&rid).max(m.out.get(&rid)).copied().unwrap_or(0);
        if gone >= joined {
            // Such as a member that has not heard yet that this one left.
            return json!({ "e": "left", "at": gone });
        }
        let was = m.slot(&rid).map(|s| (s.is_lan(), s.is_in()));
        match was {
            Some((true, _)) => return no("bad"),
            None if m.rooms.iter().filter(|s| !s.is_lan()).count() >= MAX_GROUPS => return no("full"),
            _ => {}
        }
        m.enter(doc);
        if was.map_or(true, |w| !w.1) {
            if let Some(s) = m.slot(&rid) {
                s.by = by;
            }
        }
        json!({ "ok": true })
    }

    // ---- what the app asks ----

    fn change(&self, rid: &str, f: impl FnOnce(&mut Room, &str) -> Res<()>) -> Value {
        let mine = self.my_key();
        let mut m = self.mine.lock().unwrap();
        let done = m.meant(rid).and_then(|i| if m.rooms[i].over { Err(OVER.into()) } else { f(&mut m.rooms[i].room, &mine) });
        m.number_lines();
        drop(m);
        match done {
            Ok(()) => {
                self.news();
                json!({ "ok": true })
            }
            Err(e) => json!({ "error": e }),
        }
    }

    /// Sends a join request to members of a room named [name] when no password was given.
    async fn try_ask_room(self: &Arc<Self>, name: &str) -> Value {
        let error = |e: &str| json!({ "error": e });
        let want = name.trim();
        if want.is_empty() {
            return error("Oda adı 1-40 karakter olmalı");
        }
        let have: Vec<String> = {
            let m = self.mine.lock().unwrap();
            if m.rooms.iter().any(|s| s.is_lan() && s.room.is_called(want)) {
                return error("Bu odadasınız zaten");
            }
            if m.full("") {
                return error(FULL);
            }
            m.rooms.iter().map(|s| s.room.rid.clone()).collect()
        };
        let mut all: Vec<EndpointId> = self.mine.lock().unwrap().contacts.iter().filter_map(|n| n.parse().ok()).collect();
        let friends: Vec<EndpointId> = self.book.lock().unwrap().devices().filter_map(|d| d.node.parse().ok()).collect();
        all.extend(friends);
        all.extend(self.neighbours().into_iter().map(|n| n.0));
        let from_note = self.members_from_room_name(want).await;
        let mut note_hints: HashMap<EndpointId, Vec<String>> = HashMap::new();
        for (id, h) in from_note {
            all.push(id);
            note_hints.entry(id).or_default().extend(h);
        }
        all.sort();
        all.dedup();
        let mut tries = tokio::task::JoinSet::new();
        for node in all.into_iter().filter(|n| n.to_string() != self.my_key()) {
            let (me, name, have) = (self.clone(), want.to_owned(), have.clone());
            let mut hints = self.peer_hints(&node);
            if let Some(extra) = note_hints.get(&node) {
                hints.extend(extra.iter().cloned());
                hints.sort();
                hints.dedup();
            }
            tries.spawn(async move {
                let c = me.reach(node, &hints).await.ok()?;
                let v = json!({ "op": "ask", "who": me.who(), "room": name, "have": have });
                let (_, _, r) = me.ask(&c, "room", v).await.ok()?;
                // Older peers ignore `room` and return a `rooms` list for friends in multiple rooms.
                if let Some(list) = r["rooms"].as_array() {
                    let found = list.iter().find(|x| x["name"].as_str().unwrap_or_default().trim() == name);
                    let rid = found.and_then(|x| x["rid"].as_str()).unwrap_or_default();
                    if rid.is_empty() {
                        return None;
                    }
                    let v2 = json!({ "op": "ask", "who": me.who(), "rid": rid, "have": have });
                    return me.ask(&c, "room", v2).await.ok().map(|(_, _, r2)| (node, r2));
                }
                // Guard against an older peer in one differently named room matching without `room`.
                if r["ok"] == true && r["doc"].is_null() {
                    let rid = r["rid"].as_str().unwrap_or_default();
                    let got = r["name"].as_str().unwrap_or_default().trim();
                    if !rid.is_empty() && !got.is_empty() && got != name {
                        me.ask(&c, "room", json!({ "op": "unask", "who": me.who(), "rid": rid })).await.ok();
                        return None;
                    }
                }
                Some((node, r))
            });
        }
        let mine = self.my_key();
        let mut asked: Option<(EndpointId, String, String)> = None;
        let mut last_error: Option<String> = None;
        let mut found_at: Option<Instant> = None;
        loop {
            let next = match found_at {
                None => tries.join_next().await,
                Some(t) => {
                    let left = Duration::from_millis(600).saturating_sub(t.elapsed());
                    match tokio::time::timeout(left, tries.join_next()).await {
                        Ok(res) => res,
                        Err(_) => break,
                    }
                }
            };
            let Some(res) = next else { break };
            let Ok(Some((node, mut r))) = res else { continue };
            let doc = serde_json::from_value(r["doc"].take()).ok().and_then(Room::accept);
            if let Some(room) = doc.filter(|d| d.has(&mine)) {
                return self.enter_room(room);
            }
            if r["ok"] == true {
                let rid = r["rid"].as_str().unwrap_or_default().to_owned();
                let rname = r["name"].as_str().unwrap_or(want).to_owned();
                if !rid.is_empty() && asked.is_none() {
                    asked = Some((node, rid, rname));
                    found_at = Some(Instant::now());
                }
            } else if let Some(e) = r["error"].as_str() {
                last_error = Some(e.to_owned());
            }
        }
        if let Some((node, rid, rname)) = asked {
            let a = Asked { id: node.to_string(), at: now_ms(), rid, name: rname, invited: false };
            let mut m = self.mine.lock().unwrap();
            m.asking.retain(|x| x.key() != a.key());
            m.asking.push(a);
            drop(m);
            self.news();
            return json!({ "ok": true, "requested": true });
        }
        match last_error {
            Some(e) => error(&e),
            None => error("Bu adda bir oda bulunamadı"),
        }
    }

    /// Asks everybody who may be in a room of that name to let this device in, using a SPAKE2 proof
    /// so the plaintext room password is never sent to neighbours, friends, or strangers.
    async fn try_join(self: &Arc<Self>, name: &str, password: &str) -> Res<Option<Room>> {
        let pw = password.to_owned();
        let pass = tokio::task::spawn_blocking(move || room_pass(&pw))
            .await
            .map_err(|_| "offline".to_owned())?;
        self.try_join_with_pass(name, &pass).await
    }

    async fn try_join_with_pass(self: &Arc<Self>, name: &str, pass: &str) -> Res<Option<Room>> {
        let mut all: Vec<EndpointId> = self.mine.lock().unwrap().contacts.iter().filter_map(|n| n.parse().ok()).collect();
        // The devices of the book that are there, and those on the same network.
        let friends: Vec<EndpointId> = self.book.lock().unwrap().devices().filter_map(|d| d.node.parse().ok()).collect();
        all.extend(friends.into_iter().filter(|n| self.live(*n).is_some()));
        all.extend(self.neighbours().into_iter().map(|n| n.0));
        let from_note = self.members_from_note(name, pass).await;
        let mut note_hints: HashMap<EndpointId, Vec<String>> = HashMap::new();
        for (id, h) in from_note {
            all.push(id);
            note_hints.entry(id).or_default().extend(h);
        }
        all.sort();
        all.dedup();
        let mine = self.my_key();
        let mut tries = tokio::task::JoinSet::new();
        for node in all.into_iter().filter(|n| n.to_string() != mine) {
            let (me, name, pass, mine_key) = (self.clone(), name.to_owned(), pass.to_owned(), mine.clone());
            let mut hints = self.peer_hints(&node);
            if let Some(extra) = note_hints.get(&node) {
                hints.extend(extra.iter().cloned());
                hints.sort();
                hints.dedup();
            }
            tries.spawn(async move {
                let c = me.reach(node, &hints).await.ok()?;
                let peer_key = hex(c.remote_id().as_bytes());
                let (state, point_a) = Spake2::<Ed25519Group>::start_a(
                    &Password::new(pass.as_bytes()),
                    &Identity::new(JOIN_A),
                    &Identity::new(JOIN_B),
                );
                let v = json!({ "op": "join", "who": me.who(), "room": name, "v": 2, "spake": hex(&point_a) });
                let (mut s, mut r, reply) = me.ask(&c, "room", v).await.ok()?;
                if let (Some(pb_hex), Some(smac_hex), Some(rid)) = (
                    reply["spake"].as_str(),
                    reply["mac"].as_str(),
                    reply["rid"].as_str(),
                ) {
                    let (Some(point_b), Some(server_mac)) = (unhex::<33>(pb_hex), unhex::<32>(smac_hex)) else {
                        return Some(no("wrong"));
                    };
                    let Ok(shared) = state.finish(&point_b) else {
                        return Some(no("wrong"));
                    };
                    if !verify_join_mac(&shared, "server", &mine_key, &peer_key, rid, &server_mac) {
                        wire::send(&mut s, &json!({ "mac": "" })).await.ok();
                        s.finish().ok();
                        return Some(no("wrong"));
                    }
                    let client_mac = join_mac(&shared, "client", &mine_key, &peer_key, rid);
                    wire::send(&mut s, &json!({ "mac": hex(&client_mac) })).await.ok()?;
                    s.finish().ok();
                    return wire::receive::<Value>(&mut r, wire::MAX_NOTE).await.ok();
                }
                Some(reply)
            });
        }
        let (mut error, mut answered) = (None, false);
        while let Some(r) = tries.join_next().await {
            let Ok(Some(mut r)) = r else { continue };
            answered = true;
            let doc = serde_json::from_value(r["doc"].take()).ok().and_then(Room::accept);
            if let Some(room) = doc.filter(|d| d.has(&mine)) {
                return Ok(Some(room));
            }
            let e = match r["e"].as_str() {
                Some("none") | None if r["error"].is_null() => continue,
                Some("wrong") => WRONG,
                Some("kicked") => KICKED,
                Some("slow") => SLOW,
                _ => r["error"].as_str().unwrap_or(WRONG),
            };
            error = Some(e.to_owned());
        }
        match error {
            Some(e) => Err(e),
            None if answered => Ok(None),
            None => Err(NOBODY.into()),
        }
    }

    fn room_state(&self) -> Value {
        let mine = self.my_key();
        let m = self.mine.lock().unwrap();
        // Names and IDs of the devices that this one knows, each with its key.
        let known: Vec<(String, String)> = {
            let b = self.book.lock().unwrap();
            let all = b.devices().filter(|d| d.known && !d.node.is_empty());
            all.flat_map(|d| [&d.card.id, &d.card.name, &d.alias].map(|n| (canonical(n), d.node.clone()))).filter(|(n, _)| !n.is_empty()).collect()
        };
        let (lan, groups): (Vec<&Slot>, Vec<&Slot>) = m.rooms.iter().partition(|s| s.is_lan());
        let show = |slot: &Slot| {
            let Slot { room: r, off, lines, .. } = slot;
            let mut members: Vec<_> = r.inside().collect();
            members.sort_by_key(|(_, m)| m.host);
            let members: Vec<Value> = members
                .into_iter()
                .map(|(k, x)| {
                    let live = x.place.node.parse().ok().and_then(|n| self.live(n));
                    json!({ "id": number(k), "name": x.name.v, "device": x.place.device, "node": x.place.node, "ip": r.ip(k), "home": x.place.home,
                        "joined": x.joined, "online": *k == mine || live.is_some(), "direct": live.map_or(false, |c| wire::way(&c).0), "me": *k == mine })
                })
                .collect();
            let requests: Vec<Value> =
                r.open_asks().map(|(k, a)| json!({ "id": number(k), "name": a.name, "device": a.place.device, "at": a.asked / 1000,
                    "other": r.looks_like_another(k, a) || is_known_as_another(&known, k, a) })).collect();
            json!({ "rid": r.rid, "name": r.name.v, "ip": format!("{}/24", r.ip(&mine)), "members": members, "requests": requests,
                "files": self.missing_files(r, lines), "chat": lines.iter().map(|(n, _)| *n).max().unwrap_or(0), "on": !off, "discoverable": r.discoverable.v,
                "changes": slot.changes(), "joined": r.members.get(&mine).map_or(0, |me| me.joined),
                "group": r.group, "over": slot.over, "by": slot.by })
        };
        let rooms: Vec<Value> = lan.into_iter().map(show).collect();
        let groups: Vec<Value> = groups.into_iter().map(show).collect();
        let invited: Vec<Value> = {
            let b = self.book.lock().unwrap();
            let by = |i: &Invited| {
                b.by_node(&i.node)
                    .map(|d| if d.alias.is_empty() { d.card.name.clone() } else { d.alias.clone() })
                    .filter(|n| !n.is_empty())
                    .unwrap_or_else(|| i.by.clone())
            };
            m.invited.iter().map(|i| json!({ "rid": i.rid, "name": i.name, "by": by(i) })).collect()
        };
        let waiting: Vec<Value> = m.asking.iter().map(|a| json!({ "target": a.id, "rid": a.rid, "name": a.name, "invited": a.invited })).collect();
        let removed: Vec<Value> = m.removed_from.iter().map(|(rid, name)| json!({ "rid": rid, "name": name })).collect();
        json!({ "rooms": rooms, "groups": groups, "waiting": waiting, "removed": removed, "invited": invited })
    }

    pub async fn room_op(self: &Arc<Self>, v: Value) -> Value {
        let text = |k: &str| v[k].as_str().unwrap_or_default().trim().to_owned();
        let error = |e: &str| json!({ "error": e });
        let op = v["do"].as_str().unwrap_or_default();
        let rid = text("rid");
        let id = v["member"].as_u64().or(v["request"].as_u64()).unwrap_or(0) as u32;
        let member = |r: &Room| r.inside().find(|(k, _)| number(k) == id).map(|(k, _)| k.clone()).ok_or("Bu kişi artık odada değil".to_owned());
        match op {
            "status" => self.room_state(),
            "create" => {
                let room_name = text("room");
                let password = v["password"].as_str().unwrap_or_default().to_owned();
                let taken: Vec<u8> = {
                    let m = self.mine.lock().unwrap();
                    if m.full("") {
                        return error(FULL);
                    }
                    if m.rooms.iter().any(|s| s.is_lan() && s.room.is_called(&room_name)) {
                        return error("Bu adda bir odanız zaten var");
                    }
                    m.rooms.iter().map(|s| s.room.subnet).collect()
                };
                let (password_hash, pass) = match tokio::task::spawn_blocking(move || hash_room_password(&password)).await {
                    Ok(Ok(pair)) => pair,
                    Ok(Err(e)) => return error(&e),
                    Err(_) => return error("Failed"),
                };
                let mut new = match Room::create_prepared(&room_name, password_hash, pass.clone(), &self.my_key(), &self.settings().name, self.my_place()) {
                    Ok(r) => r,
                    Err(e) => return error(&e),
                };
                // The rooms of a device need addresses of their own.
                while taken.contains(&new.subnet) {
                    new.subnet = new.subnet % 254 + 1;
                }
                let mut joined = false;
                let room = match self.try_join_with_pass(&room_name, &pass).await {
                    // Whoever knows the name and the password is at home there.
                    Ok(Some(there)) => {
                        joined = true;
                        there
                    }
                    Err(e) if e == WRONG => return error("Bu adda bir oda var ve şu an kullanılıyor. Parolasıyla katılın ya da başka bir ad seçin"),
                    Err(e) if e == KICKED => return error(&e),
                    _ => new,
                };
                let mut done = self.enter_room(room);
                done["joined"] = json!(joined);
                done
            }
            "join" if self.mine.lock().unwrap().full("") => error(FULL),
            "join" => {
                let password = v["password"].as_str().unwrap_or_default();
                if password.is_empty() {
                    self.try_ask_room(&text("room")).await
                } else {
                    match self.try_join(&text("room"), password).await {
                        Ok(Some(room)) => self.enter_room(room),
                        Ok(None) => error(WRONG),
                        Err(e) => error(&e),
                    }
                }
            }
            "ask" => {
                let target = text("target");
                let have: Vec<String> = {
                    let m = self.mine.lock().unwrap();
                    if m.full(&rid) {
                        return error(FULL);
                    }
                    m.rooms.iter().map(|s| s.room.rid.clone()).collect()
                };
                let Ok(c) = self.link(&target, &[]).await else { return error("Bu ID şu an çevrimdışı ya da yanlış") };
                let r = self.ask(&c, "room", json!({ "op": "ask", "who": self.who(), "rid": rid, "have": have })).await;
                let Ok((_, _, mut r)) = r else { return error("Bu ID şu an çevrimdışı ya da yanlış") };
                if let Some(room) = serde_json::from_value(r["doc"].take()).ok().and_then(Room::accept) {
                    return self.enter_room(room);
                }
                if r["e"] == "same" {
                    return error("Bu cihazla zaten aynı odadasınız");
                }
                if r["e"] == "which" {
                    return error("Bu cihaz birden fazla odada. Oda adını ve parolasını yazarak katılın");
                }
                if r["ok"] != true {
                    return error(r["error"].as_str().unwrap_or("Bu ID bir odada değil"));
                }
                // That device is in several rooms. The user says which one it should be.
                if r["rooms"].is_array() {
                    return json!({ "ok": true, "choose": r["rooms"] });
                }
                let text = |k: &str| r[k].as_str().unwrap_or_default().to_owned();
                let a = Asked { id: target, at: now_ms(), rid: text("rid"), name: text("name"), invited: false };
                let mut m = self.mine.lock().unwrap();
                m.asking.retain(|x| x.key() != a.key());
                m.asking.push(a);
                drop(m);
                self.news();
                json!({ "ok": true })
            }
            "cancel" => {
                let gone: Vec<Asked> = {
                    let mut m = self.mine.lock().unwrap();
                    let which = |a: &Asked| rid.is_empty() && v["target"].is_null() || a.rid == rid && a.id == text("target");
                    let (gone, stay) = std::mem::take(&mut m.asking).into_iter().partition(which);
                    m.asking = stay;
                    gone
                };
                self.news();
                for a in gone {
                    let c = a.id.parse().ok().and_then(|n| self.live(n)).or_else(|| self.live_device(&a.id));
                    if let Some(c) = c {
                        let op = if a.invited { "refuse" } else { "unask" };
                        self.ask(&c, "room", json!({ "op": op, "who": self.who(), "rid": a.rid })).await.ok();
                    }
                }
                json!({ "ok": true })
            }
            // The user answers an invitation of another device.
            "enter" | "refuse" => {
                let invited = {
                    let mut m = self.mine.lock().unwrap();
                    if op == "enter" && m.full(&rid) {
                        return error(FULL);
                    }
                    let i = m.invited.iter().position(|i| i.rid == rid);
                    i.map(|i| m.invited.remove(i))
                };
                let Some(i) = invited else { return error("Bu davet artık yok") };
                let a = Asked { id: i.node.clone(), at: now_ms(), rid: i.rid, name: i.name, invited: true };
                if op == "enter" {
                    let mut m = self.mine.lock().unwrap();
                    m.asking.retain(|x| x.key() != a.key());
                    m.asking.push(a.clone());
                    drop(m);
                    // At once if that device is there, else as soon as it is.
                    tokio::time::timeout(Duration::from_secs(4), self.am_i_in(&a)).await.ok();
                    let there = self.mine.lock().unwrap().slot(&a.rid).is_some();
                    let still = self.mine.lock().unwrap().asking.iter().any(|x| x.key() == a.key());
                    self.news();
                    return if there || still { json!({ "ok": true, "in": there }) } else { error("Bu davet artık yok") };
                }
                self.news();
                if let Some(c) = i.node.parse().ok().and_then(|n| self.live(n)) {
                    self.ask(&c, "room", json!({ "op": "refuse", "who": self.who(), "rid": a.rid })).await.ok();
                }
                json!({ "ok": true })
            }
            "group-create" | "group-add" => {
                let mut nodes = list(&v["nodes"]);
                nodes.sort();
                nodes.dedup();
                self.gather(op == "group-create", &rid, &text("room"), nodes).await
            }
            "leave" => {
                let over = self.mine.lock().unwrap().slot(&rid).map_or(false, |s| s.over);
                if over {
                    // The others know that already.
                    self.mine.lock().unwrap().walk_out(&rid, 0);
                    self.news();
                    return json!({ "ok": true });
                }
                let room = {
                    let m = self.mine.lock().unwrap();
                    m.meant(&rid).map(|i| m.rooms[i].room.clone())
                };
                match room {
                    Ok(room) => self.leave_now(room).await,
                    Err(e) => return error(&e),
                }
                json!({ "ok": true })
            }
            "seen-removed" => {
                self.mine.lock().unwrap().removed_from.remove(&rid);
                self.news();
                json!({ "ok": true })
            }
            "switch" => {
                let mut m = self.mine.lock().unwrap();
                let i = match m.meant(&rid) {
                    Ok(i) => i,
                    Err(e) => return error(&e),
                };
                if !m.rooms[i].is_lan() {
                    return error("Failed");
                }
                let (on, subnet) = (v["on"] == true, m.rooms[i].room.subnet);
                if on && m.rooms.iter().enumerate().any(|(j, s)| j != i && !s.off && s.room.subnet == subnet) {
                    return error("Bu odanın adresleri açık olan başka bir odanızla aynı. Önce onu kapatın");
                }
                m.rooms[i].off = !on;
                drop(m);
                self.news();
                json!({ "ok": true })
            }
            "accept" | "reject" => self.change(&rid, |r, _| {
                let key = r.open_asks().find(|(k, _)| number(k) == id).map(|(k, _)| k.clone()).ok_or("Bu istek artık yok")?;
                r.answer(&key, op == "accept")
            }),
            "kick" => {
                let before = {
                    let m = self.mine.lock().unwrap();
                    m.meant(&rid).map(|i| m.rooms[i].room.clone())
                };
                let done = self.change(&rid, |r, me| {
                    let key = member(r)?;
                    if key == me {
                        return Err("Kendiniz için odadan ayrılmayı kullanın".into());
                    }
                    r.leave(&key, true);
                    Ok(())
                });
                if let (Ok(b), true) = (&before, done["ok"] == true) {
                    // Or this device would bring it in again.
                    if let Some(s) = self.mine.lock().unwrap().slot(&b.rid) {
                        let Slot { room, added, .. } = s;
                        added.retain(|k, _| room.has(k));
                    }
                }
                before.iter().for_each(|b| self.tell_those_out(b));
                done
            }
            "rename-room" => self.change(&rid, |r, _| r.rename(&text("room"))),
            "rename-member" => self.change(&rid, |r, _| {
                let key = member(r)?;
                r.rename_member(&key, &text("new-name"))
            }),
            "password" => {
                let password = v["password"].as_str().unwrap_or_default().to_owned();
                let (password_hash, pass) = match tokio::task::spawn_blocking(move || hash_room_password(&password)).await {
                    Ok(Ok(pair)) => pair,
                    Ok(Err(e)) => return error(&e),
                    Err(_) => return error("Failed"),
                };
                self.change(&rid, |r, _| {
                    r.apply_password(password_hash, pass);
                    Ok(())
                })
            }
            "discoverable" => self.change(&rid, |r, _| {
                r.set_discoverable(v["on"] == true);
                Ok(())
            }),
            // The user wants to write to a member.
            "know" => {
                let node = {
                    let m = self.mine.lock().unwrap();
                    m.meant(&rid).and_then(|i| Ok(m.rooms[i].room.members[&member(&m.rooms[i].room)?].place.node.clone()))
                };
                match node {
                    Ok(node) if self.know_member(&node).await => {
                        self.news();
                        json!({ "ok": true })
                    }
                    Ok(_) => error("Failed"),
                    Err(e) => error(&e),
                }
            }
            "invite" if self.mine.lock().unwrap().slot(&rid).map_or(false, |s| !s.is_lan()) => error("Failed"),
            "invite" => {
                let target = canonical(&text("target"));
                let rid = {
                    let mut m = self.mine.lock().unwrap();
                    let Ok(i) = m.meant(&rid) else { return error(NOT_IN) };
                    m.rooms[i].wanted.insert(target.clone(), now_ms());
                    m.rooms[i].told.insert(target.clone(), Instant::now());
                    m.rooms[i].room.rid.clone()
                };
                match self.invite(&rid, &target, true).await {
                    Some(Ok(false)) => return error("Bu cihaz sizi tanımıyor. Önce bir kez uzaktan bağlanın ya da davet metnini gönderin"),
                    Some(Ok(true)) => {}
                    Some(Err(e)) => {
                        if let Some(s) = self.mine.lock().unwrap().slot(&rid) {
                            s.wanted.remove(&target);
                            s.told.remove(&target);
                        }
                        return error(&e);
                    }
                    // It hears of it as soon as it is there.
                    None => {
                        if let Some(s) = self.mine.lock().unwrap().slot(&rid) {
                            s.told.remove(&target);
                        }
                    }
                }
                self.news();
                json!({ "ok": true })
            }
            "say" | "chat" => {
                if op == "say" {
                    let text = v["text"].as_str().unwrap_or_default();
                    if let Err(e) = self.say_in_room(&rid, |r, me| r.say(me, text)) {
                        return error(&e);
                    }
                }
                self.chat(&rid, v["after"].as_u64().unwrap_or(0))
            }
            // The writer changes a line for everybody, or takes it back when there is no text.
            "change" => {
                let Some(id) = self.line_number(&rid, v["n"].as_u64().unwrap_or(0)).map(|l| l.id) else { return error("Failed") };
                match self.say_in_room(&rid, |r, me| r.change(me, &id, v["text"].as_str())) {
                    Ok(()) => json!({ "ok": true }),
                    Err(e) => error(&e),
                }
            }
            // One line, or without a number all of them, goes from this device only.
            "hide" => {
                let one = v["n"].as_u64();
                let mut m = self.mine.lock().unwrap();
                let Ok(i) = m.meant(&rid) else { return error(NOT_IN) };
                let s = &mut m.rooms[i];
                let ids: Vec<String> = s.lines.iter().filter(|(n, _)| one.map_or(true, |o| o == *n)).map(|(_, id)| id.clone()).collect();
                s.hidden.extend(ids);
                drop(m);
                self.news();
                json!({ "ok": true })
            }
            "make-invite" => {
                let m = self.mine.lock().unwrap();
                let Ok(i) = m.meant(&rid) else { return error(NOT_IN) };
                let r = &m.rooms[i].room;
                let n = r.inside().map(|(_, m)| m.place.node.clone()).filter(|n| !n.is_empty()).take(8).collect();
                let i = Invite { r: r.name.v.clone(), n };
                json!({ "ok": true, "text": format!("{INVITE}{}", STANDARD.encode(serde_json::to_vec(&i).unwrap_or_default())) })
            }
            "read-invite" => {
                let raw = text("text");
                let i = raw.strip_prefix(INVITE).and_then(|b| STANDARD.decode(b.trim()).ok()).and_then(|b| serde_json::from_slice::<Invite>(&b).ok());
                match i.filter(|i| (1..=8).contains(&i.n.len()) && i.n.iter().all(|n| n.parse::<EndpointId>().is_ok())) {
                    Some(i) => {
                        let mut m = self.mine.lock().unwrap();
                        m.contacts.retain(|c| !i.n.contains(c));
                        m.contacts.splice(0..0, i.n);
                        m.contacts.truncate(24);
                        drop(m);
                        self.news();
                        json!({ "ok": true, "room": i.r })
                    }
                    None => error("Davet geçersiz"),
                }
            }
            _ => error("Failed"),
        }
    }

    /// Adds a line of this device to the chat, and tells the members who are there.
    pub(crate) fn say_in_room(self: &Arc<Self>, rid: &str, say: impl FnOnce(&mut Room, &str) -> Res<Line>) -> Res<()> {
        let mine = self.my_key();
        let (rid, line, live) = {
            let mut m = self.mine.lock().unwrap();
            let i = m.meant(rid)?;
            if m.rooms[i].over {
                return Err(OVER.into());
            }
            let room = &mut m.rooms[i].room;
            let line = say(room, &mine)?;
            let others = room.inside().filter(|(k, _)| **k != mine);
            let live: Vec<Connection> = others.filter_map(|(_, o)| self.live(o.place.node.parse().ok()?)).collect();
            let rid = room.rid.clone();
            m.number_lines();
            (rid, line, live)
        };
        self.news();
        for c in live {
            let (me, rid, line) = (self.clone(), rid.clone(), line.clone());
            tokio::spawn(async move {
                let req = json!({ "op": "chat", "who": me.who(), "rid": rid, "line": line });
                me.ask(&c, "room", req).await.ok();
            });
        }
        Ok(())
    }

    /// The ID of the room that the app means.
    pub(crate) fn which_room(&self, rid: &str) -> Res<String> {
        let m = self.mine.lock().unwrap();
        m.meant(rid).and_then(|i| if m.rooms[i].over { Err(OVER.into()) } else { Ok(m.rooms[i].room.rid.clone()) })
    }

    pub(crate) fn place_of(&self, node: &str) -> Place {
        let m = self.mine.lock().unwrap();
        let found = m.rooms.iter().filter(|s| s.is_in()).flat_map(|s| s.room.inside()).find(|(_, m)| m.place.node == node);
        found.map_or_else(|| Place { node: node.into(), ..Default::default() }, |(_, m)| m.place.clone())
    }

    /// All lines with a file that this device wants to have, and the members who may have it.
    pub(crate) fn lines_with_files(&self) -> Vec<(String, Line, Vec<EndpointId>)> {
        let mine = self.my_key();
        let m = self.mine.lock().unwrap();
        let mut all = vec![];
        for (s, r) in m.rooms.iter().map(|s| (s, &s.room)) {
            let mut nodes: Vec<(bool, EndpointId)> = vec![];
            for l in r.chat.iter().filter(|l| s.shows(l) && l.file.as_ref().map_or(false, |f| !f.gone)) {
                nodes.clear();
                nodes.extend(r.inside().filter(|(k, _)| s.is_in() && **k != mine).filter_map(|(k, o)| Some((*k != l.who, o.place.node.parse().ok()?))));
                // Who sent it has it for sure.
                nodes.sort_by_key(|n| n.0);
                all.push((r.rid.clone(), l.clone(), nodes.iter().map(|n| n.1).collect()));
            }
        }
        all
    }

    /// A line of a room, for a member that was there already when it was said.
    pub(crate) fn line_for(&self, rid: &str, id: &str, key: &str) -> Option<Line> {
        let mut m = self.mine.lock().unwrap();
        let r = &m.inside(rid)?.room;
        let since = r.members.get(key).filter(|m| m.is_in())?.joined;
        r.chat.iter().find(|l| l.id == id && l.at >= since).cloned()
    }

    /// The line with this number on this device.
    pub(crate) fn line_number(&self, rid: &str, n: u64) -> Option<Line> {
        let mut m = self.mine.lock().unwrap();
        let s = m.slot(rid)?;
        let id = &s.lines.iter().find(|l| l.0 == n)?.1;
        s.room.chat.iter().find(|l| l.id == *id).cloned()
    }

    pub(crate) fn room_for_file(&self, rid: &str, size: u64) {
        if let Some(s) = self.mine.lock().unwrap().slot(rid) {
            s.room.make_room(size);
        }
    }

    /// Whoever is in a room with this device may write to it, also without a session before. From then on
    /// the two know each other. Returns whether they do.
    pub(crate) async fn know_member(&self, node: &str) -> bool {
        let card = {
            let m = self.mine.lock().unwrap();
            let found = m.rooms.iter().filter(|s| s.is_in()).flat_map(|s| s.room.inside()).map(|(_, m)| m).find(|m| m.place.node == node);
            found.map(|m| Card { id: m.place.device.clone(), name: m.name.v.clone(), ..Default::default() })
        };
        let Some(card) = card else { return false };
        // An ID that the user has noted belongs to the device to which it leads, not to whoever claims it.
        let taken = self.book.lock().unwrap().device(&card.id).map_or(false, |d| d.node != node);
        let sure = match node.parse() {
            Ok(n) if taken => self.is_sure(n, &card.id).await,
            _ => false,
        };
        if taken && !sure {
            return false;
        }
        let mut b = self.book.lock().unwrap();
        b.pair(card, node, sure);
        b.is_friend(node)
    }

    fn enter_room(&self, room: Room) -> Value {
        let rid = room.rid.clone();
        self.mine.lock().unwrap().enter(room);
        self.news();
        json!({ "ok": true, "rid": rid })
    }

    /// Every room has a port of its own, the same one on all its members.
    fn port_of(&self, room: &Room) -> Option<u16> {
        let lan = self.settings().lan;
        (lan != 0).then(|| lan.saturating_add(room.subnet as u16))
    }

    /// Leaves, and tells those who are there. The others hear it when they ask this device.
    async fn leave_now(self: &Arc<Self>, mut room: Room) {
        let mine = self.my_key();
        // The clock of whoever let this device in may be ahead.
        let joined = room.members.get(&mine).map_or(0, |me| me.joined);
        let gone = now_ms().max(joined + 1);
        self.mine.lock().unwrap().walk_out(&room.rid, gone);
        self.news();
        room.leave_at(&mine, gone, false);
        let mut told = tokio::task::JoinSet::new();
        for (key, m) in room.inside() {
            let Some(c) = m.place.node.parse().ok().and_then(|n| self.live(n)) else { continue };
            let (me, back, rid) = (self.clone(), room.for_member(key), room.rid.clone());
            told.spawn(async move {
                // Another digest makes the other side take the copy in which this device is gone.
                let v = json!({ "op": "sync", "who": me.who(), "rid": rid, "digest": "" });
                if let Ok((mut s, _r, reply)) = me.ask(&c, "room", v).await {
                    if reply["doc"].is_object() {
                        wire::send(&mut s, &back).await.ok();
                        s.finish().ok();
                        tokio::time::timeout(Duration::from_secs(3), s.stopped()).await.ok();
                    }
                }
            });
        }
        while told.join_next().await.is_some() {}
    }

    fn chat(&self, rid: &str, after: u64) -> Value {
        let mine = self.my_key();
        let m = self.mine.lock().unwrap();
        let Ok(i) = m.meant(rid) else { return json!({ "error": NOT_IN }) };
        let slot = &m.rooms[i];
        let Slot { room: r, lines, .. } = slot;
        let all: Vec<Value> = lines
            .iter()
            .filter(|(n, _)| *n > after)
            .filter_map(|(n, id)| {
                let l = r.chat.iter().find(|l| l.id == *id && slot.shows(l))?;
                Some(json!({ "id": n, "name": l.name, "at": l.at / 1000, "text": l.text, "me": l.who == mine, "file": l.file, "edited": l.edit > 0, "event": l.event }))
            })
            .collect();
        json!({ "ok": true, "messages": all[all.len().saturating_sub(200)..], "changes": slot.changes() })
    }

    // ---- the virtual network ----

    /// A port on this device that leads to the LAN bridge of a member, wherever that is.
    fn door(self: &Arc<Self>, rid: &str, key: &str) -> Option<u16> {
        let mut doors = self.doors.lock().unwrap();
        let name = format!("{rid} {key}");
        if let Some((port, _)) = doors.get(&name) {
            return Some(*port);
        }
        let l = std::net::TcpListener::bind("127.0.0.1:0").ok()?;
        l.set_nonblocking(true).ok()?;
        let (port, l) = (l.local_addr().ok()?.port(), TcpListener::from_std(l).ok()?);
        let (me, rid, key) = (Arc::downgrade(self), rid.to_owned(), key.to_owned());
        let task = tokio::spawn(async move {
            while let Ok((tcp, _)) = l.accept().await {
                let Some(me) = me.upgrade() else { break };
                let (rid, key) = (rid.clone(), key.clone());
                tokio::spawn(async move { me.through_door(&rid, &key, tcp).await });
            }
        });
        doors.insert(name, (port, task));
        Some(port)
    }

    async fn through_door(self: Arc<Self>, rid: &str, key: &str, tcp: TcpStream) -> Option<()> {
        let place = self.mine.lock().unwrap().slot(rid)?.room.members.get(key).filter(|m| m.is_in())?.place.clone();
        let c = self.member_link(&place).await.ok()?;
        let (s, r, reply) = self.ask(&c, "lan", json!({ "rid": rid })).await.ok()?;
        if reply["ok"] != true {
            return None;
        }
        self.carry_app(&c, s, r, tcp).await.ok()
    }

    /// What the LAN bridge needs, or null while no room is on.
    /// Extracts only network fields so polling every second never clones chat history or requests.
    pub fn room_settings(self: &Arc<Self>) -> Value {
        let mine = self.my_key();
        let lan = self.settings().lan;
        if lan == 0 {
            self.doors.lock().unwrap().drain().for_each(|(_, (_, task))| task.abort());
            return Value::Null;
        }
        struct ActiveRoom {
            rid: String,
            port: u16,
            network: String,
            secret: String,
            ip: String,
            name: String,
            others: Vec<(String, Vec<String>)>,
        }
        let on: Vec<ActiveRoom> = {
            let m = self.mine.lock().unwrap();
            m.rooms
                .iter()
                .filter(|s| s.is_lan() && !s.off && s.room.has(&mine))
                .map(|s| {
                    let r = &s.room;
                    let port = lan.saturating_add(r.subnet as u16);
                    let others = r
                        .inside()
                        .filter(|(k, _)| **k != mine)
                        .map(|(k, mem)| (k.clone(), mem.place.home.clone()))
                        .collect();
                    ActiveRoom {
                        rid: r.rid.clone(),
                        port,
                        network: r.net.v.name.clone(),
                        secret: r.net.v.secret.clone(),
                        ip: format!("{}/24", r.ip(&mine)),
                        name: r.members[&mine].name.v.clone(),
                        others,
                    }
                })
                .collect()
        };
        let mut doors = HashSet::new();
        let mut rooms = vec![];
        for r in on {
            let mut peers = vec![];
            for (key, home) in &r.others {
                peers.extend(home.iter().map(|h| format!("{h}:{}", r.port)));
                peers.extend(self.door(&r.rid, key).map(|p| format!("tcp:127.0.0.1:{p}")));
                doors.insert(format!("{} {key}", r.rid));
            }
            rooms.push(json!({ "network": r.network, "secret": r.secret, "ip": r.ip,
                "name": r.name, "port": r.port, "peers": peers }));
        }
        self.doors.lock().unwrap().retain(|k, (_, task)| {
            let stays = doors.contains(k);
            if !stays {
                task.abort();
            }
            stays
        });
        if rooms.is_empty() { Value::Null } else { json!({ "rooms": rooms }) }
    }
}

impl Asked {
    fn key(&self) -> String {
        format!("{} {}", self.id, self.rid)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_file_of_the_first_version_still_opens() {
        let place = Place { device: "pc".into(), ..Default::default() };
        let mut room = Room::create("Ev", "oda-parolasi", &"a".repeat(64), "PC", place).unwrap();
        let line = room.say(&"a".repeat(64), "merhaba").unwrap();
        let old = json!({ "key": "k", "room": room, "asked": null, "removed": false, "left": {}, "out": {}, "contacts": ["n"],
            "wanted": { "tel": 5 }, "lines": [[7, line.id]], "last_line": 7 });
        let m = serde_json::from_value::<Mine>(old).unwrap().brought_up();
        assert_eq!((m.rooms.len(), m.key.as_str(), m.last_line), (1, "k", 7));
        assert_eq!((&m.rooms[0].room, m.rooms[0].wanted["tel"], m.rooms[0].lines[0].0, m.rooms[0].off), (&room, 5, 7, false));
        let again: Mine = serde_json::from_value(serde_json::to_value(&m).unwrap()).unwrap();
        assert_eq!(again.brought_up().rooms.len(), 1);
    }

    #[test]
    fn two_rooms_with_the_same_addresses_are_not_both_on() {
        let room = |name: &str, subnet| Room { subnet, ..Room::create(name, "oda-parolasi", &"a".repeat(64), "PC", Place::default()).unwrap() };
        let mut m = Mine::default();
        for (name, subnet) in [("Ev", 5), ("Oyun", 6), ("Okul", 5)] {
            m.enter(room(name, subnet));
        }
        assert_eq!(m.rooms.iter().map(|s| s.off).collect::<Vec<_>>(), [false, false, true]);
        m.enter(m.rooms[0].room.clone());
        assert_eq!(m.rooms.len(), 3, "a room is there once");
        for i in 0..MAX_ROOMS {
            m.enter(room(&format!("{i}"), 10 + i as u8));
        }
        assert!(m.full("") && !m.full(&m.rooms[0].room.rid.clone()));
    }
}

