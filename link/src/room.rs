//! A room of the LAN bridge: a virtual local network of its members. Whoever knows its name and its
//! password joins at once; whoever only knows the ID of a member asks, and any member lets them in.
//! All members are equal: each may rename the room and the members, and take members out.
//!
//! Every member has a copy of the room. Members that meet even out their copies, and the newest
//! change counts, so the room needs no computer that has to be on, also not the one that opened it.
use crate::{
    book::{clean_name, FileInfo, MAX_FILE},
    keys::{canonical, digest, now_ms, random_hex, room_pass},
};
use argon2::{
    password_hash::{rand_core::OsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    net::Ipv4Addr,
};

const MAX_MEMBERS: usize = 100;
const MAX_ASKS: usize = 20;
const ASK_TTL_MS: u64 = 7 * 24 * 3600 * 1000;
const KEPT_LINES: usize = 500;
const MAX_LINE: usize = 4000;
const FILES_OF_ROOM: u64 = 500 << 20;
/// A time from the far future would never be replaced again.
const MAX_AHEAD_MS: u64 = 24 * 3600 * 1000;
/// Rooms use 10.201.1.0/24 to 10.201.254.0/24.
const ROOM_NET: &str = "10.201";

pub type Res<T> = Result<T, String>;

/// A value that anybody in the room may change. The newest change counts.
#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
pub struct Field<T> {
    pub v: T,
    pub at: u64,
}

impl<T: PartialOrd + Clone> Field<T> {
    fn new(v: T) -> Self {
        Self { v, at: now_ms() }
    }

    fn set(&mut self, v: T) {
        self.at = now_ms().max(self.at + 1);
        self.v = v;
    }

    /// Both sides have to choose the same when two changes have the same time.
    fn merge(&mut self, o: Self) {
        let newer = o.at > self.at || o.at == self.at && o.v.partial_cmp(&self.v) == Some(std::cmp::Ordering::Greater);
        if newer && o.at <= now_ms() + MAX_AHEAD_MS {
            *self = o;
        }
    }
}

/// Name and secret of the virtual network. Both are new after somebody was taken out.
#[derive(Serialize, Deserialize, Clone, PartialEq, PartialOrd, Debug, Default)]
pub struct Net {
    pub name: String,
    pub secret: String,
}

impl Net {
    fn random() -> Self {
        Self { name: format!("bc-{}", random_hex(16)), secret: random_hex(32) }
    }
}

/// How a member can be reached. Only the member itself writes this.
#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
#[serde(default)]
pub struct Place {
    /// Its device ID.
    pub device: String,
    /// The public key of its connection.
    pub node: String,
    /// Its addresses on the home network.
    pub home: Vec<String>,
    pub at: u64,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
#[serde(default)]
pub struct Member {
    pub name: Field<String>,
    pub place: Place,
    /// The last number of its address in the room.
    pub host: u8,
    pub joined: u64,
    /// When it left or was taken out. In the room is who joined after that.
    pub gone: u64,
    pub kicked: bool,
}

impl Member {
    pub fn is_in(&self) -> bool {
        self.joined > self.gone
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, PartialEq, Debug, Default)]
pub enum Answer {
    #[default]
    Open,
    Yes,
    No,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
#[serde(default)]
pub struct Ask {
    pub name: String,
    pub place: Place,
    pub asked: u64,
    pub answer: Answer,
    pub at: u64,
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
#[serde(default)]
pub struct Line {
    pub id: String,
    /// The key of the member that said it.
    pub who: String,
    pub name: String,
    pub at: u64,
    pub text: String,
    /// What is in it comes from whichever member has it, see `files.rs`. `gone` is about this device only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file: Option<FileInfo>,
    /// When its writer changed it last. The newest change counts.
    #[serde(skip_serializing_if = "is_zero")]
    pub edit: u64,
    /// Its writer took it back. This much stays, so that no older copy brings it back.
    #[serde(skip_serializing_if = "is_false")]
    pub dead: bool,
    /// System event kind (e.g. "left") rendered centered in the chat instead of a normal bubble.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub event: String,
}

fn is_zero(n: &u64) -> bool {
    *n == 0
}

fn is_false(b: &bool) -> bool {
    !b
}

/// What is left of a line that its writer took back. Not empty, because an older version drops empty lines.
const TAKEN_BACK: &str = "\u{1F5D1}";

impl Line {
    /// The name of its file on the disk.
    pub fn key(&self, rid: &str) -> String {
        format!("r{}-{}", rid.get(..15).unwrap_or_default(), self.id)
    }

    fn is_fine(&self) -> bool {
        let hex = |t: &str| t.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
        self.id.len() == 24
            && hex(&self.id)
            && self.at.max(self.edit) <= now_ms() + MAX_AHEAD_MS
            && !self.text.trim().is_empty()
            && self.text.chars().count() <= MAX_LINE
            && self.name.chars().count() <= 40
    }

    fn cleaned(mut self) -> Self {
        self.file = self.file.filter(|f| f.size > 0 && f.size <= MAX_FILE && f.sha.len() == 64);
        if let Some(f) = &mut self.file {
            (f.name, f.gone) = (clean_name(&f.name), false);
        }
        if self.dead {
            (self.text, self.file) = (TAKEN_BACK.into(), None);
        }
        self
    }

    /// Takes what the same writer made of this line. Returns whether that was newer.
    fn take(&mut self, o: &Self) -> bool {
        if o.id != self.id || o.who != self.who || o.edit <= self.edit || self.dead {
            return false;
        }
        (self.edit, self.dead) = (o.edit, o.dead);
        if o.dead {
            (self.text, self.file) = (TAKEN_BACK.into(), None);
        } else {
            self.text.clone_from(&o.text);
        }
        true
    }
}

fn default_discoverable() -> Field<bool> {
    Field { v: true, at: 0 }
}

#[derive(Serialize, Deserialize, Clone, PartialEq, Debug, Default)]
#[serde(default)]
pub struct Room {
    /// Stays, whatever the name is.
    pub rid: String,
    pub subnet: u8,
    pub name: Field<String>,
    /// Argon2 of the password.
    pub password: Field<String>,
    /// Made from the password too: with the name it leads to the note that the members leave for
    /// whoever wants to join (see `keys.rs`).
    pub pass: Field<String>,
    /// Whether this room publishes a note under its exact name alone for passwordless join requests.
    #[serde(default = "default_discoverable")]
    pub discoverable: Field<bool>,
    pub net: Field<Net>,
    /// By the public key that each member made up for rooms.
    pub members: BTreeMap<String, Member>,
    pub asks: BTreeMap<String, Ask>,
    pub chat: Vec<Line>,
    /// Only a chat of several devices: no network, no password, and nobody asks to come in. A member adds
    /// whom it knows. Stays what it was from the beginning.
    #[serde(skip_serializing_if = "is_false")]
    pub group: bool,
}

pub fn clean(name: &str, what: &str) -> Res<String> {
    let name: String = name.trim().chars().filter(|c| !c.is_control()).collect();
    if name.is_empty() || name.chars().count() > 40 {
        return Err(format!("{what} 1-40 karakter olmalı"));
    }
    Ok(name)
}

/// What a device calls itself may be longer than a name in a room.
fn name_of(name: &str, device: &str) -> String {
    clean(&name.chars().take(40).collect::<String>(), "").unwrap_or_else(|_| device.chars().take(40).collect())
}

fn hashed(password: &str) -> Res<String> {
    if password.chars().count() < 8 || password.len() > 256 {
        return Err("Oda parolası en az 8 karakter olmalı".into());
    }
    let salt = SaltString::generate(&mut OsRng);
    Argon2::default().hash_password(password.as_bytes(), &salt).map(|h| h.to_string()).map_err(|e| e.to_string())
}

/// Computes both Argon2 digests for a room password (call via `spawn_blocking` off async workers).
pub fn hash_room_password(password: &str) -> Res<(String, String)> {
    Ok((hashed(password)?, room_pass(password)))
}

impl Place {
    fn cleaned(mut self) -> Self {
        self.home.retain(|h| h.parse::<Ipv4Addr>().map_or(false, |i| (i.is_private() || is_vpn(i)) && !i.is_loopback()));
        self.home.truncate(4);
        self.device = self.device.chars().filter(|c| !c.is_control()).take(100).collect();
        self
    }
}

fn is_vpn(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    a == 100 && (64..128).contains(&b)
}

impl Room {
    pub fn create(name: &str, password: &str, key: &str, my_name: &str, place: Place) -> Res<Self> {
        let (password_hash, pass) = hash_room_password(password)?;
        Self::create_prepared(name, password_hash, pass, key, my_name, place)
    }

    pub fn create_prepared(name: &str, password_hash: String, pass: String, key: &str, my_name: &str, place: Place) -> Res<Self> {
        let mut r = Self {
            rid: random_hex(16),
            subnet: rand::random::<u8>() % 254 + 1,
            name: Field::new(clean(name, "Oda adı")?),
            password: Field::new(password_hash),
            pass: Field::new(pass),
            discoverable: Field::new(true),
            net: Field::new(Net::random()),
            ..Default::default()
        };
        r.let_in(key, my_name, place)?;
        Ok(r)
    }

    /// A chat of several devices. Without a name the app shows who is in it.
    pub fn group(name: &str, key: &str, my_name: &str, place: Place) -> Res<Self> {
        let mut r = Self {
            rid: random_hex(16),
            subnet: rand::random::<u8>() % 254 + 1,
            net: Field::new(Net::random()),
            group: true,
            ..Default::default()
        };
        r.rename(name)?;
        r.let_in(key, my_name, place)?;
        Ok(r)
    }

    /// The name that a room may have. A group needs none.
    fn name_for(&self, name: &str) -> Res<String> {
        if self.group && name.trim().is_empty() { Ok(String::new()) } else { clean(name, if self.group { "Ad" } else { "Oda adı" }) }
    }

    pub fn password_fits(&self, password: &str) -> bool {
        PasswordHash::new(&self.password.v)
            .map_or(false, |h| Argon2::default().verify_password(password.as_bytes(), &h).is_ok())
    }

    pub fn set_password(&mut self, password: &str) -> Res<()> {
        let (password_hash, pass) = hash_room_password(password)?;
        self.apply_password(password_hash, pass);
        Ok(())
    }

    pub fn apply_password(&mut self, password_hash: String, pass: String) {
        self.password.set(password_hash);
        self.pass.set(pass);
    }

    pub fn set_discoverable(&mut self, on: bool) {
        self.discoverable.set(on);
    }

    pub fn rename(&mut self, name: &str) -> Res<()> {
        self.name.set(self.name_for(name)?);
        Ok(())
    }

    /// The device itself is called differently now. Returns whether that is news.
    pub fn now_called(&mut self, key: &str, name: &str) -> bool {
        let Some(m) = self.members.get_mut(key) else { return false };
        let name = name_of(name, &m.place.device);
        if m.name.v == name {
            return false;
        }
        m.name.set(name);
        true
    }

    pub fn rename_member(&mut self, key: &str, name: &str) -> Res<()> {
        let name = clean(name, "Ad")?;
        self.members.get_mut(key).ok_or("Bu kişi artık odada değil")?.name.set(name);
        Ok(())
    }

    /// A room as another device described it, without anything that does not belong into one.
    pub fn accept(o: Room) -> Option<Self> {
        if o.rid.len() != 32 || !(1..=254).contains(&o.subnet) {
            return None;
        }
        let mut r = Self { rid: o.rid.clone(), subnet: o.subnet, discoverable: default_discoverable(), group: o.group, ..Default::default() };
        r.merge(o);
        ((r.group || !r.name.v.is_empty()) && !r.net.v.secret.is_empty()).then_some(r)
    }

    pub fn is_called(&self, name: &str) -> bool {
        self.name.v == name.trim()
    }

    pub fn has(&self, key: &str) -> bool {
        self.members.get(key).map_or(false, Member::is_in)
    }

    pub fn inside(&self) -> impl Iterator<Item = (&String, &Member)> {
        self.members.iter().filter(|(_, m)| m.is_in())
    }

    pub fn was_kicked(&self, key: &str) -> bool {
        self.members.get(key).map_or(false, |m| m.kicked && !m.is_in())
    }

    /// The first number that nobody has. A member that comes back gets its old one, if it is free.
    fn free_host(&self, wish: u8) -> Res<u8> {
        let taken: BTreeSet<u8> = self.inside().map(|(_, m)| m.host).collect();
        if wish != 0 && !taken.contains(&wish) {
            return Ok(wish);
        }
        (1..=254).find(|h| !taken.contains(h)).ok_or_else(|| "Oda dolu".into())
    }

    pub fn let_in(&mut self, key: &str, name: &str, place: Place) -> Res<()> {
        self.asks.remove(key);
        if self.has(key) {
            return Ok(());
        }
        if self.inside().count() >= MAX_MEMBERS {
            return Err("Oda dolu".into());
        }
        // A computer that was set up again made up another key. Its old entry goes.
        let before: Vec<String> = self.inside().filter(|(_, m)| m.place.device == place.device).map(|(k, _)| k.clone()).collect();
        let mut wish = self.members.get(key).map_or(0, |m| m.host);
        for k in before {
            wish = self.members[&k].host;
            self.leave(&k, false);
        }
        let host = self.free_host(wish)?;
        let now_called = name_of(name, &place.device);
        let old = self.members.remove(key);
        let mut joined = now_ms().max(old.as_ref().map_or(0, |m| m.gone.max(m.joined) + 1));
        if self.group {
            // The clock of whoever wrote last may be ahead. What was written before stays unseen.
            joined = joined.max(self.chat.last().map_or(0, |l| l.at + 1));
        }
        // It may be called differently than the last time that it was here.
        let mut name = old.map(|m| m.name).unwrap_or_default();
        if name.v != now_called {
            name.set(now_called);
        }
        self.members.insert(key.into(), Member { name, place: place.cleaned(), host, joined, ..Default::default() });
        Ok(())
    }

    pub fn leave(&mut self, key: &str, kicked: bool) {
        let joined = self.members.get(key).map_or(0, |m| m.joined);
        self.leave_at(key, now_ms().max(joined + 1), kicked);
    }

    pub fn leave_at(&mut self, key: &str, gone: u64, kicked: bool) {
        let mut left_name = None;
        if let Some(m) = self.members.get_mut(key) {
            let was_in = m.is_in();
            m.gone = gone.max(m.joined + 1);
            m.kicked = kicked;
            if was_in && self.group && !kicked {
                left_name = Some(m.name.v.clone());
            }
        }
        if kicked {
            // Only those who are still in get to know the new network.
            self.net.set(Net::random());
        }
        if let Some(name) = left_name {
            let gone_at = self.members[key].gone;
            let id = digest(&format!("left:{}:{}:{}", self.rid, key, gone_at))[..24].to_string();
            if !self.chat.iter().any(|l| l.id == id) {
                let mut at = gone_at.max(self.chat.last().map_or(0, |l| l.at + 1));
                at = self.inside().map(|(_, m)| m.joined).fold(at, u64::max);
                let text = format!("{name} bu konuşmadan ayrıldı.");
                self.chat.push(Line {
                    id,
                    who: key.into(),
                    name,
                    at,
                    text,
                    event: "left".into(),
                    ..Default::default()
                });
                self.trim_chat();
            }
        }
    }

    pub fn ask(&mut self, key: &str, name: &str, place: Place) -> Res<()> {
        let now = now_ms();
        self.asks.retain(|_, a| now.saturating_sub(a.asked) < ASK_TTL_MS);
        if self.asks.values().filter(|a| a.answer == Answer::Open).count() >= MAX_ASKS {
            return Err("Bu odada bekleyen çok fazla istek var".into());
        }
        let at = now.max(self.asks.get(key).map_or(0, |a| a.at + 1));
        let name = name_of(name, &place.device);
        self.asks.insert(key.into(), Ask { name, place: place.cleaned(), asked: now, answer: Answer::Open, at });
        Ok(())
    }

    pub fn answer(&mut self, key: &str, yes: bool) -> Res<()> {
        let ask = self.asks.get(key).cloned().ok_or("Bu istek artık yok")?;
        if yes {
            self.let_in(key, &ask.name, ask.place.clone())?;
        }
        let answer = if yes { Answer::Yes } else { Answer::No };
        self.asks.insert(key.into(), Ask { answer, at: now_ms().max(ask.at + 1), ..ask });
        Ok(())
    }

    pub fn open_asks(&self) -> impl Iterator<Item = (&String, &Ask)> {
        self.asks.iter().filter(|(k, a)| a.answer == Answer::Open && !self.has(k) && now_ms().saturating_sub(a.asked) < ASK_TTL_MS)
    }

    /// Whether an ask comes under the name or the ID of a member that has another key: the same device
    /// after it was set up again, or somebody who only says so.
    pub fn looks_like_another(&self, key: &str, ask: &Ask) -> bool {
        let (name, device) = (canonical(&ask.name), canonical(&ask.place.device));
        self.members.iter().any(|(k, m)| k != key && (canonical(&m.place.device) == device || m.is_in() && canonical(&m.name.v) == name))
    }

    pub fn say(&mut self, key: &str, text: &str) -> Res<Line> {
        self.say_with(key, text, random_hex(12), None)
    }

    /// A version that knows no files in rooms shows the name.
    pub fn say_file(&mut self, key: &str, id: String, file: FileInfo) -> Res<Line> {
        self.say_with(key, &format!("📎 {}", file.name), id, Some(file))
    }

    fn say_with(&mut self, key: &str, text: &str, id: String, file: Option<FileInfo>) -> Res<Line> {
        let text = text.trim();
        if text.is_empty() || text.chars().count() > MAX_LINE {
            return Err("Mesaj boş ya da çok uzun".into());
        }
        let now = now_ms();
        if self.chat.iter().filter(|l| l.who == key && now.saturating_sub(l.at) < 10_000).count() >= 20 {
            return Err("Çok hızlı yazıyorsunuz, biraz bekleyin".into());
        }
        let name = self.members.get(key).map(|m| m.name.v.clone()).unwrap_or_default();
        let mut at = now.max(self.chat.last().map_or(0, |l| l.at + 1));
        if self.group {
            // And everybody who is in sees it, also when the clock of this device is behind.
            at = self.inside().map(|(_, m)| m.joined).fold(at, u64::max);
        }
        let line = Line { id, who: key.into(), name, at, text: text.into(), file, ..Default::default() };
        self.chat.push(line.clone());
        self.trim_chat();
        Ok(line)
    }

    /// Its writer writes a line anew, or takes it back when there is no text.
    pub fn change(&mut self, key: &str, id: &str, text: Option<&str>) -> Res<Line> {
        let text = text.map(str::trim);
        if text.map_or(false, |t| t.is_empty() || t.chars().count() > MAX_LINE) {
            return Err("Mesaj boş ya da çok uzun".into());
        }
        let l = self.chat.iter_mut().find(|l| l.id == id && l.who == key && !l.dead).ok_or("Failed")?;
        if text.is_some() && l.file.is_some() {
            return Err("Failed".into());
        }
        let new = Line { edit: now_ms().max(l.edit + 1), dead: text.is_none(), text: text.unwrap_or(TAKEN_BACK).into(), file: None, ..l.clone() };
        l.take(&new);
        Ok(new)
    }

    /// Merges a single live-pushed chat line from a member without transferring the full room.
    pub fn merge_line(&mut self, line: Line) -> bool {
        if !self.has(&line.who) || !line.is_fine() {
            return false;
        }
        if let Some(mine) = self.chat.iter_mut().find(|l| l.id == line.id) {
            return mine.take(&line);
        }
        self.chat.push(line.cleaned());
        self.trim_chat();
        true
    }

    fn trim_chat(&mut self) {
        self.chat.sort_by(|a, b| (a.at, &a.id).cmp(&(b.at, &b.id)));
        let too_many = self.chat.len().saturating_sub(KEPT_LINES);
        self.chat.drain(..too_many);
    }

    /// The oldest files of the room make place for one of this size.
    pub fn make_room(&mut self, size: u64) {
        loop {
            let used: u64 = self.chat.iter().filter_map(|l| l.file.as_ref()).filter(|f| !f.gone).map(|f| f.size).sum();
            if used + size <= FILES_OF_ROOM {
                return;
            }
            let Some(f) = self.chat.iter_mut().filter_map(|l| l.file.as_mut()).find(|f| !f.gone) else { return };
            f.gone = true;
        }
    }

    /// Where the member itself says it is. Returns whether that is news.
    pub fn place(&mut self, key: &str, place: Place) -> bool {
        let Some(m) = self.members.get_mut(key) else { return false };
        let place = place.cleaned();
        if (Place { at: 0, ..place.clone() }) == (Place { at: 0, ..m.place.clone() }) {
            return false;
        }
        m.place = Place { at: now_ms().max(m.place.at + 1), ..place };
        true
    }

    /// What `key` may see: nothing that was said before it came in.
    pub fn for_member(&self, key: &str) -> Self {
        let since = self.members.get(key).map_or(u64::MAX, |m| m.joined);
        Self { chat: self.chat.iter().filter(|l| l.at >= since).cloned().collect(), ..self.clone() }
    }

    /// Two members with the same digest have nothing to tell each other.
    pub fn digest(&self, a: &str, b: &str) -> String {
        let since = |k: &str| self.members.get(k).map_or(u64::MAX, |m| m.joined);
        let since = since(a).max(since(b));
        let name = |l: &Line| if l.edit == 0 { l.id.clone() } else { format!("{}:{}", l.id, l.edit) };
        let lines: Vec<String> = self.chat.iter().filter(|l| l.at >= since).map(name).collect();
        let all = (&self.rid, self.subnet, &self.name, (&self.password, &self.pass, &self.discoverable), &self.net, &self.members, &self.asks, lines);
        digest(&serde_json::to_string(&all).unwrap_or_default())
    }

    /// Takes what is newer from the copy of another member.
    pub fn merge(&mut self, o: Room) {
        if o.rid != self.rid {
            return;
        }
        let latest = now_ms() + MAX_AHEAD_MS;
        if self.name_for(&o.name.v).map_or(false, |n| n == o.name.v) {
            self.name.merge(o.name);
        }
        if PasswordHash::new(&o.password.v).is_ok() {
            self.password.merge(o.password);
        }
        if o.pass.v.len() == 64 {
            self.pass.merge(o.pass);
        }
        self.discoverable.merge(o.discoverable);
        if o.net.v.secret.len() == 64 && (8..=64).contains(&o.net.v.name.len()) {
            self.net.merge(o.net);
        }
        for (key, m) in o.members {
            let in_time = m.joined.max(m.gone).max(m.place.at) <= latest;
            if key.len() != 64 || !in_time || !(1..=254).contains(&m.host) {
                continue;
            }
            let Some(mine) = self.members.get_mut(&key) else {
                if self.members.len() < 4 * MAX_MEMBERS {
                    self.members.insert(key, Member { place: m.place.cleaned(), ..m });
                }
                continue;
            };
            if clean(&m.name.v, "").map_or(false, |n| n == m.name.v) {
                mine.name.merge(m.name);
            }
            if m.place.at > mine.place.at {
                mine.place = m.place.cleaned();
            }
            if m.joined > mine.joined || m.joined == mine.joined && m.host > mine.host {
                (mine.joined, mine.host) = (m.joined, m.host);
            }
            if m.gone > mine.gone {
                (mine.gone, mine.kicked) = (m.gone, m.kicked);
            }
        }
        for (key, a) in o.asks {
            let newer = self.asks.get(&key).map_or(self.asks.len() < 4 * MAX_ASKS, |mine| a.at > mine.at);
            if key.len() == 64 && newer && a.at <= latest {
                self.asks.insert(key, Ask { place: a.place.cleaned(), name: a.name.chars().take(40).collect(), ..a });
            }
        }
        let known: BTreeSet<String> = self.chat.iter().map(|l| l.id.clone()).collect();
        let (old, news): (Vec<Line>, Vec<Line>) = o.chat.into_iter().filter(Line::is_fine).map(Line::cleaned).partition(|l| known.contains(&l.id));
        // It may have come by a member whose version drops the file.
        for l in old.into_iter().filter(|l| l.file.is_some() || l.edit > 0) {
            if let Some(mine) = self.chat.iter_mut().find(|m| m.id == l.id && m.who == l.who) {
                mine.take(&l);
                if mine.file.is_none() && !mine.dead {
                    mine.file = l.file;
                }
            }
        }
        self.chat.extend(news.into_iter().take(KEPT_LINES));
        self.trim_chat();
        self.settle_hosts();
    }

    /// Two members may let in two others at the same moment and give both the same number. Whoever
    /// came later takes the next free one. Every copy comes to the same result.
    fn settle_hosts(&mut self) {
        let mut order: Vec<(u64, String)> = self.inside().map(|(k, m)| (m.joined, k.clone())).collect();
        order.sort();
        let mut taken = BTreeSet::new();
        let mut late = vec![];
        for (_, k) in order {
            if !taken.insert(self.members[&k].host) {
                late.push(k);
            }
        }
        for k in late {
            if let Some(h) = (1..=254).find(|h| !taken.contains(h)) {
                taken.insert(h);
                self.members.get_mut(&k).expect("just seen").host = h;
            }
        }
    }

    pub fn ip(&self, key: &str) -> String {
        format!("{ROOM_NET}.{}.{}", self.subnet, self.members.get(key).map_or(0, |m| m.host))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(c: char) -> String {
        c.to_string().repeat(64)
    }

    fn place(device: &str) -> Place {
        Place { device: device.into(), node: "n".into(), home: vec!["192.168.1.5".into(), "8.8.8.8".into(), "127.0.0.1".into()], at: 0 }
    }

    fn room() -> Room {
        Room::create("Ev", "oda-parolasi", &key('a'), "PC", place("pc")).unwrap()
    }

    fn meet(a: (char, &mut Room), b: (char, &mut Room)) {
        let to_a = b.1.for_member(&key(a.0));
        a.1.merge(to_a);
        let to_b = a.1.for_member(&key(b.0));
        b.1.merge(to_b);
        assert_eq!(a.1.digest(&key(a.0), &key(b.0)), b.1.digest(&key(a.0), &key(b.0)));
    }

    #[test]
    fn a_line_changes_for_everybody_and_only_by_its_writer() {
        let (mut a, b) = (room(), key('b'));
        a.let_in(&b, "Telefon", place("phone")).unwrap();
        let mut b_copy = a.for_member(&b);
        let (one, two) = (a.say(&key('a'), "bir").unwrap(), a.say(&key('a'), "iki").unwrap());
        meet(('a', &mut a), ('b', &mut b_copy));
        assert!(b_copy.change(&b, &one.id, Some("sahte")).is_err() && a.change(&key('a'), &one.id, Some(" ")).is_err());
        let late = b_copy.clone();
        // At once, and later by the copy of the room.
        assert!(b_copy.merge_line(a.change(&key('a'), &one.id, Some("bir!")).unwrap()));
        a.change(&key('a'), &two.id, None).unwrap();
        meet(('a', &mut a), ('b', &mut b_copy));
        let texts = |r: &Room| r.chat.iter().filter(|l| !l.dead).map(|l| l.text.clone()).collect::<Vec<_>>();
        assert_eq!((texts(&a), texts(&b_copy)), (vec!["bir!".to_owned()], vec!["bir!".to_owned()]));
        // Whoever has the old lines brings nothing back.
        a.merge(late);
        assert_eq!(texts(&a), ["bir!"]);
        assert!(a.change(&key('a'), &two.id, Some("geri")).is_err());
    }

    #[test]
    fn name_and_password_open_the_door() {
        let mut r = room();
        assert!(r.is_called(" Ev ") && !r.is_called("ev") && !r.is_called("EV") && !r.is_called("Ev 2"));
        assert!(r.password_fits("oda-parolasi") && !r.password_fits("oda-parolas") && !r.password_fits(""));
        assert!(!serde_json::to_string(&r).unwrap().contains("oda-parolasi"));
        r.set_password("yeni-parola-1").unwrap();
        assert!(r.password_fits("yeni-parola-1") && !r.password_fits("oda-parolasi"));
        for bad in ["", "1234567"] {
            assert!(Room::create("Ev", bad, &key('a'), "PC", place("pc")).is_err() && r.set_password(bad).is_err());
        }
        assert!(Room::create(" ", "oda-parolasi", &key('a'), "PC", place("pc")).is_err());
        assert_eq!(r.members[&key('a')].place.home, ["192.168.1.5"]);
    }

    #[test]
    fn copies_come_together_whatever_happened_apart() {
        let mut a = room();
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let mut b = a.for_member(&key('b'));
        // Apart from each other both let somebody in and change something.
        a.let_in(&key('c'), "Tablet", place("tablet")).unwrap();
        a.name.set("Ev Ağı".into());
        b.let_in(&key('d'), "Laptop", place("laptop")).unwrap();
        b.members.get_mut(&key('a')).unwrap().name.set("Masaüstü".into());
        meet(('a', &mut a), ('b', &mut b));
        for r in [&a, &b] {
            assert_eq!((r.inside().count(), r.name.v.as_str(), r.members[&key('a')].name.v.as_str()), (4, "Ev Ağı", "Masaüstü"));
            let hosts: BTreeSet<u8> = r.inside().map(|(_, m)| m.host).collect();
            assert_eq!(hosts.len(), 4, "everybody has an address of its own");
        }
        assert_eq!(a, Room { chat: a.chat.clone(), ..b.clone() });
    }

    #[test]
    fn whoever_is_taken_out_stays_out_and_does_not_learn_the_new_network() {
        let mut a = room();
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let mut b = a.for_member(&key('b'));
        let old = a.net.v.clone();
        a.leave(&key('b'), true);
        assert!(a.net.v != old && !a.has(&key('b')) && a.was_kicked(&key('b')));
        // Its own old copy does not bring it back.
        a.merge(b.clone());
        assert!(!a.has(&key('b')) && a.net.v != old);
        // A member lets it in again.
        a.ask(&key('b'), "Telefon", place("phone")).unwrap();
        assert_eq!(a.open_asks().count(), 1);
        a.answer(&key('b'), true).unwrap();
        assert!(a.has(&key('b')) && a.open_asks().count() == 0 && !a.was_kicked(&key('b')));
        b.merge(a.for_member(&key('b')));
        assert_eq!(b.net.v, a.net.v);
    }

    #[test]
    fn leaving_is_not_being_taken_out() {
        let mut a = room();
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let (net, host) = (a.net.clone(), a.members[&key('b')].host);
        a.leave(&key('b'), false);
        assert!(!a.has(&key('b')) && !a.was_kicked(&key('b')) && a.net == net);
        // It is called differently when it comes back.
        a.let_in(&key('b'), "Yeni Telefon", place("phone")).unwrap();
        assert_eq!((a.members[&key('b')].host, a.members[&key('b')].name.v.as_str()), (host, "Yeni Telefon"));
    }

    #[test]
    fn a_device_that_was_set_up_again_takes_its_old_place() {
        let mut a = room();
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let ip = a.ip(&key('b'));
        a.let_in(&key('c'), "Telefon", place("phone")).unwrap();
        assert!(!a.has(&key('b')) && a.has(&key('c')));
        assert_eq!(a.ip(&key('c')), ip);
    }

    #[test]
    fn a_no_is_a_no_until_the_device_asks_again() {
        let mut a = room();
        a.ask(&key('b'), "Telefon", place("phone")).unwrap();
        a.answer(&key('b'), false).unwrap();
        assert!(a.asks[&key('b')].answer == Answer::No && !a.has(&key('b')) && a.open_asks().count() == 0);
        a.ask(&key('b'), "Telefon", place("phone")).unwrap();
        assert_eq!(a.open_asks().count(), 1);
        assert!(a.answer(&key('x'), true).is_err());
        for i in 0..MAX_ASKS {
            a.ask(&format!("{i:064}"), "x", place("x")).ok();
        }
        assert!(a.ask(&key('y'), "x", place("x")).is_err());
    }

    #[test]
    fn a_newcomer_does_not_see_what_was_said_before() {
        let mut a = room();
        a.say(&key('a'), "önce").unwrap();
        std::thread::sleep(std::time::Duration::from_millis(3));
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let mut b = a.for_member(&key('b'));
        assert!(b.chat.is_empty());
        b.say(&key('b'), "sonra").unwrap();
        meet(('a', &mut a), ('b', &mut b));
        assert_eq!(a.chat.iter().map(|l| l.text.as_str()).collect::<Vec<_>>(), ["önce", "sonra"]);
        assert_eq!(b.chat.len(), 1);
        assert!(a.say(&key('a'), "  ").is_err() && a.say(&key('a'), &"x".repeat(MAX_LINE + 1)).is_err());
        assert!((0..30).any(|_| a.say(&key('a'), "x").is_err()), "nobody floods the room");
    }

    #[test]
    fn a_group_needs_no_name_and_hides_what_was_before() {
        let mut a = Room::group(" ", &key('a'), "PC", place("pc")).unwrap();
        assert!(a.group && a.name.v.is_empty() && Room::group(&"x".repeat(41), &key('a'), "PC", place("pc")).is_err());
        // Somebody whose clock is ahead wrote before.
        a.say(&key('a'), "önce").unwrap();
        a.chat[0].at += 60_000;
        a.let_in(&key('b'), "Telefon", place("phone")).unwrap();
        let mut b = Room::accept(a.for_member(&key('b'))).unwrap();
        assert!(b.group && b.chat.is_empty());
        b.say(&key('b'), "sonra").unwrap();
        a.say(&key('a'), "ben de").unwrap();
        meet(('a', &mut a), ('b', &mut b));
        assert_eq!(b.chat.iter().map(|l| l.text.as_str()).collect::<BTreeSet<_>>(), BTreeSet::from(["ben de", "sonra"]));
        b.rename("Aile").unwrap();
        meet(('a', &mut a), ('b', &mut b));
        assert_eq!(a.name.v, "Aile");
        a.rename("").unwrap();
        meet(('a', &mut a), ('b', &mut b));
        assert_eq!(b.name.v, "");
        // A room of the LAN bridge does not become one, and older versions see the same digest there.
        let mut r = room();
        r.merge(Room { group: true, ..r.clone() });
        assert!(!r.group && !serde_json::to_string(&r).unwrap().contains("group"));
    }

    #[test]
    fn a_copy_with_nonsense_changes_nothing() {
        let mut a = room();
        let before = a.clone();
        let mut evil = a.clone();
        evil.name = Field { v: "x".repeat(300), at: now_ms() + 1000 };
        evil.password = Field { v: "plain".into(), at: now_ms() + 1000 };
        evil.net = Field { v: Net { name: "n".into(), secret: "s".into() }, at: now_ms() + 1000 };
        evil.members.insert("short".into(), Member { joined: 5, host: 9, ..Default::default() });
        evil.members.insert(key('z'), Member { joined: now_ms() + 2 * MAX_AHEAD_MS, host: 9, ..Default::default() });
        evil.chat.push(Line { id: "x".into(), text: "x".into(), at: 1, ..Default::default() });
        a.merge(evil);
        assert_eq!(a, before);
        a.merge(Room { rid: "other".into(), ..room() });
        assert_eq!(a, before);
        // Nobody can fix a value for ever with a time from the future.
        a.merge(Room { name: Field { v: "Yarın".into(), at: now_ms() + 2 * MAX_AHEAD_MS }, ..before.clone() });
        assert_eq!(a, before);
    }

    #[test]
    fn only_a_whole_room_is_accepted() {
        let r = room();
        assert_eq!(Room::accept(r.clone()), Some(r.clone()));
        for bad in [Room::default(), Room { rid: "x".into(), ..r.clone() }, Room { subnet: 0, ..r.clone() }, Room { name: Default::default(), ..r.clone() }, Room { net: Default::default(), ..r.clone() }] {
            assert!(Room::accept(bad).is_none());
        }
    }

    #[test]
    fn a_member_is_called_what_its_device_is_called() {
        let mut a = room();
        assert!(!a.now_called(&key('a'), "PC") && !a.now_called(&key('q'), "x"));
        assert!(a.now_called(&key('a'), "Deniz") && a.members[&key('a')].name.v == "Deniz");
        assert!(a.now_called(&key('a'), &"x".repeat(60)) && a.members[&key('a')].name.v.len() == 40);
        assert!(a.now_called(&key('a'), " ") && a.members[&key('a')].name.v == "pc");
    }

    #[test]
    fn places_follow_the_device() {
        let mut a = room();
        assert!(!a.place(&key('a'), place("pc")), "nothing new");
        assert!(a.place(&key('a'), place("office-pc")) && a.members[&key('a')].place.device == "office-pc");
        assert!(!a.place(&key('q'), place("x")));
    }
}
