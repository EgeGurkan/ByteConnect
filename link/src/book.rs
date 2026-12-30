//! What this device knows about others: the ones that its user put into the list, the ones that it had a
//! session with, and the messages with them. Every device has a book of its own and shows it to nobody.
//!
//! An ID is only a name that anybody can claim. What counts is the public key of the connection (`node`),
//! which nobody else can use. After the first session with a password the two belong together.
use crate::keys::{canonical, now_ms, random_hex};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

const MAX_DEVICES: usize = 300;
const MAX_LAN_SEEN: usize = 64;
const KEPT_MESSAGES: usize = 1000;
/// With one device, so that nobody pushes the messages of the others out.
const KEPT_WITH_ONE: usize = 400;
const KEPT_SECS: u64 = 60 * 24 * 3600;
const PER_MINUTE: usize = 60;
/// 4000 characters.
pub const MAX_BODY: usize = 16 << 10;
/// How many go in one note.
pub const AT_ONCE: usize = 50;

pub const WAITS: u8 = 0;
pub const ARRIVED: u8 = 1;
/// The other device does not know this one.
pub const REFUSED: u8 = 2;
/// The other user read it, or this one read it and the writer knows that.
pub const READ: u8 = 3;
/// Read here, and the writer does not know it yet.
pub const SEEN: u8 = 4;
/// The version of the other device takes no files.
pub const TOO_OLD: u8 = 5;
/// The file could not be sent, and trying again would not help.
pub const LOST: u8 = 6;

/// One file of a message.
pub const MAX_FILE: u64 = 100 << 20;
/// How much of the disk the files of one device and of all devices may take.
const FILES_OF_ONE: u64 = 500 << 20;
const FILES_OF_ALL: u64 = 1 << 30;

/// What a device says about itself.
#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct Card {
    pub id: String,
    pub name: String,
    pub user: String,
    pub os: String,
    /// To wake it up.
    pub macs: Vec<String>,
    /// Where it is on the home network, so that it is found without the internet too.
    pub addrs: Vec<String>,
    /// The relay at which it can be met.
    pub relay: String,
}

#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct Device {
    pub card: Card,
    /// The public key of its connections. Empty until it was met for the first time.
    pub node: String,
    /// What the user of this device calls it.
    pub alias: String,
    /// The user put it into the list.
    pub listed: bool,
    /// There was a session between the two, so one of them gave the other a password or let it in.
    pub known: bool,
    /// It had a session on this device, so it proved the password of this one or was let in. The other
    /// way round, or a room that both are in, does not count: only this lets it lock or shut down.
    pub controls: bool,
    /// When the two last talked, in seconds.
    pub seen: u64,
}

#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct Message {
    pub mid: String,
    /// The public key of the other device, whatever its ID is by now.
    pub with: String,
    pub mine: bool,
    /// In seconds.
    pub at: u64,
    pub body: String,
    pub state: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file: Option<FileInfo>,
    /// Its writer wrote it anew.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub edited: bool,
}

/// What the writer made of a message. Without a text it is taken back.
#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct Change {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub with: String,
    pub mid: String,
    pub body: Option<String>,
}

/// A file that belongs to a message. What is in it lies beside the book, see `files.rs`.
#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct FileInfo {
    pub name: String,
    pub size: u64,
    pub sha: String,
    /// It had to make room for newer ones. Only its name is left.
    pub gone: bool,
}

impl Message {
    /// The name of its file on the disk. Another device cannot reach the files of the others with it.
    pub fn key(&self) -> String {
        file_key(&self.with, &self.mid)
    }
}

pub fn file_key(with: &str, mid: &str) -> String {
    format!("{}-{mid}", with.get(..16).unwrap_or_default())
}

/// The number of a message goes into the name of a file, so nothing else may be in it.
pub fn is_mid(mid: &str) -> bool {
    mid.len() == 32 && mid.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// A name that is only a name, on every system: no folder, nothing that turns the letters around, and
/// none of the names that Windows keeps for itself.
pub fn clean_name(name: &str) -> String {
    let last = name.rsplit(['/', '\\']).next().unwrap_or_default();
    let turns = |c: char| matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}');
    let s: String = last.chars().filter(|c| !c.is_control() && !turns(*c)).map(|c| if "<>:\"|?*".contains(c) { '_' } else { c }).collect();
    let s = s.trim().trim_end_matches(['.', ' ']);
    let (stem, end) = match s.rfind('.') {
        Some(i) if i > 0 && s.len() - i <= 16 => s.split_at(i),
        _ => (s, ""),
    };
    let stem: String = stem.chars().take(100).collect();
    let first = stem.split('.').next().unwrap_or_default().trim().to_ascii_uppercase();
    let numbered = first.len() == 4 && (first.starts_with("COM") || first.starts_with("LPT")) && first.as_bytes()[3].is_ascii_digit();
    let kept = numbered || matches!(first.as_str(), "CON" | "PRN" | "AUX" | "NUL");
    match format!("{}{stem}{end}", if kept { "_" } else { "" }) {
        s if s.is_empty() => "file".into(),
        s => s,
    }
}

/// A message on its way.
#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct Note {
    pub mid: String,
    pub at: u64,
    pub body: String,
}

/// A device that was seen directly on this machine's physical LAN.
#[derive(Serialize, Deserialize, Clone, Default, PartialEq, Debug)]
#[serde(default)]
pub struct LanSight {
    pub id: String,
    pub addrs: Vec<String>,
    pub macs: Vec<String>,
    pub at: u64,
}

#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Book {
    contacts: BTreeMap<String, Device>,
    /// In the order in which this device got them.
    chats: Vec<(u64, Message)>,
    last: u64,
    /// How often a message that the app may have already was changed or taken out.
    pub changes: u64,
    /// Changes of own messages that the other device has not heard of.
    to_change: Vec<Change>,
    /// Devices last observed on the physical LAN, keyed by node public key.
    lan_seen: BTreeMap<String, LanSight>,
}

fn short(s: &str, max: usize) -> String {
    s.chars().filter(|c| !c.is_control()).take(max).collect::<String>().trim().to_owned()
}

impl Card {
    /// What comes from another device is data, not something to trust blindly.
    pub fn cleaned(mut self) -> Self {
        self.id = short(&self.id, 100);
        self.name = short(&self.name, 60);
        self.user = short(&self.user, 60);
        self.os = short(&self.os, 40);
        self.macs.truncate(8);
        self.macs.retain(|m| crate::wake::parse(m).is_some());
        self.addrs.truncate(12);
        self.addrs.retain(|a| a.parse::<std::net::SocketAddr>().is_ok());
        if self.relay.len() > 200 || self.relay.parse::<iroh::RelayUrl>().is_err() {
            self.relay.clear();
        }
        self
    }
}

impl Device {
    /// May send messages and invitations, and ask for a wake packet.
    pub fn is_friend(&self) -> bool {
        self.listed || self.known
    }
}

impl Book {
    pub fn device(&self, id: &str) -> Option<&Device> {
        self.contacts.get(&canonical(id))
    }

    pub fn by_node(&self, node: &str) -> Option<&Device> {
        self.contacts.values().find(|d| !node.is_empty() && d.node == node)
    }

    pub fn devices(&self) -> impl Iterator<Item = &Device> {
        self.contacts.values()
    }

    pub fn is_friend(&self, node: &str) -> bool {
        self.by_node(node).map_or(false, Device::is_friend)
    }

    fn entry(&mut self, id: &str) -> Option<&mut Device> {
        let id = short(id, 100);
        let key = canonical(&id);
        if key.is_empty() || self.contacts.len() >= MAX_DEVICES && !self.contacts.contains_key(&key) {
            return None;
        }
        Some(self.contacts.entry(key).or_insert_with(|| Device { card: Card { id, ..Default::default() }, ..Default::default() }))
    }

    /// The user puts a device into the list. `hint` is what is known about it from the home network.
    pub fn list(&mut self, id: &str, hint: Card) -> bool {
        let Some(d) = self.entry(id) else { return false };
        d.listed = true;
        let hint = hint.cleaned();
        for (mine, new) in [(&mut d.card.name, hint.name), (&mut d.card.os, hint.os)] {
            if mine.is_empty() {
                *mine = new;
            }
        }
        true
    }

    /// Out of the list, and from now on a stranger. The chat goes too.
    pub fn remove(&mut self, id: &str) -> bool {
        let Some(d) = self.contacts.remove(&canonical(id)) else { return false };
        self.chats.retain(|(_, m)| m.with != d.node);
        true
    }

    /// An entry of the last sessions was deleted. A device in the list stays.
    pub fn forget(&mut self, id: &str) -> bool {
        self.device(id).map_or(false, |d| !d.listed) && self.remove(id)
    }

    pub fn rename(&mut self, id: &str, name: &str) -> bool {
        let Some(d) = self.contacts.get_mut(&canonical(id)) else { return false };
        d.alias = short(name, 60);
        true
    }

    /// A device answered under this ID. That fills a gap, but it takes nobody's place.
    pub fn found(&mut self, id: &str, node: &str) -> bool {
        if self.by_node(node).is_some() {
            return false;
        }
        match self.contacts.get_mut(&canonical(id)) {
            Some(d) if !d.known && d.node != node => {
                d.node = node.into();
                true
            }
            _ => false,
        }
    }

    /// The two had a session. `sure` when the ID really leads to that device, and is not only a claim.
    pub fn pair(&mut self, card: Card, node: &str, sure: bool) -> bool {
        let card = card.cleaned();
        if node.len() != 64 || card.id.is_empty() {
            return false;
        }
        if self.by_node(node).is_some() {
            self.hello(node, card);
        } else {
            if self.device(&card.id).map_or(false, |d| d.known && !sure) {
                return false;
            }
            let Some(d) = self.entry(&card.id) else { return false };
            if !d.node.is_empty() && d.node != node {
                // Another device under the same ID, such as a computer that was set up again.
                d.card.macs.clear();
                d.card.addrs.clear();
                d.controls = false;
            }
            d.node = node.into();
            self.hello(node, card);
        }
        let Some(d) = self.contacts.values_mut().find(|d| d.node == node) else { return false };
        d.seen = now_ms() / 1000;
        !std::mem::replace(&mut d.known, true)
    }

    /// This device was controlled by that one, after the password or a yes of the user.
    pub fn was_controlled_by(&mut self, node: &str) {
        if let Some(d) = self.contacts.values_mut().find(|d| d.known && !node.is_empty() && d.node == node) {
            d.controls = true;
        }
    }

    /// What a known device says about itself now. Returns whether something changed.
    pub fn hello(&mut self, node: &str, card: Card) -> bool {
        let card = card.cleaned();
        let Some(old) = self.contacts.iter().find(|(_, d)| d.node == node).map(|(k, _)| k.clone()) else { return false };
        let new = canonical(&card.id);
        // It has another ID now. An ID that belongs to another known device cannot be taken that way.
        let free = !new.is_empty() && self.contacts.get(&new).map_or(true, |d| !d.known);
        let key = if new != old && free {
            let mut d = self.contacts.remove(&old).expect("just seen");
            d.listed |= self.contacts.get(&new).map_or(false, |o| o.listed);
            d.card.id = card.id.clone();
            self.contacts.insert(new.clone(), d);
            new
        } else {
            old.clone()
        };
        let d = self.contacts.get_mut(&key).expect("just put there");
        let before = d.card.clone();
        let c = &mut d.card;
        if key == canonical(&card.id) {
            c.id = card.id;
        }
        for (mine, now) in [(&mut c.name, card.name), (&mut c.user, card.user), (&mut c.os, card.os), (&mut c.relay, card.relay)] {
            if !now.is_empty() {
                *mine = now;
            }
        }
        for (mine, now) in [(&mut c.macs, card.macs), (&mut c.addrs, card.addrs)] {
            if !now.is_empty() {
                *mine = now;
            }
        }
        key != old || *c != before
    }

    pub fn saw(&mut self, node: &str) {
        if let Some(d) = self.contacts.values_mut().find(|d| d.node == node) {
            d.seen = now_ms() / 1000;
        }
    }

    /// Remembers a device seen on the physical LAN so wake-on-LAN routing still knows it after it sleeps.
    pub fn remember_lan(&mut self, node: &str, id: &str, mut addrs: Vec<String>, mut macs: Vec<String>) -> bool {
        if node.len() != 64 {
            return false;
        }
        let id = short(id, 100);
        addrs.retain(|a| crate::wake::parse_cidr(a).is_some());
        addrs.sort();
        addrs.dedup();
        addrs.truncate(8);
        macs.retain(|m| crate::wake::parse(m).is_some());
        macs.sort();
        macs.dedup();
        macs.truncate(8);
        if addrs.is_empty() && macs.is_empty() {
            return false;
        }
        let now = now_ms() / 1000;
        let changed = match self.lan_seen.get_mut(node) {
            Some(prev) => {
                let mut diff = false;
                if !id.is_empty() && prev.id != id {
                    prev.id = id;
                    diff = true;
                }
                if !addrs.is_empty() && prev.addrs != addrs {
                    prev.addrs = addrs;
                    diff = true;
                }
                if !macs.is_empty() && prev.macs != macs {
                    prev.macs = macs;
                    diff = true;
                }
                prev.at = now;
                diff
            }
            None => {
                self.lan_seen.insert(node.into(), LanSight { id, addrs, macs, at: now });
                while self.lan_seen.len() > MAX_LAN_SEEN {
                    let oldest = self.lan_seen.iter().min_by_key(|(_, v)| v.at).map(|(k, _)| k.clone());
                    if let Some(k) = oldest {
                        self.lan_seen.remove(&k);
                    } else {
                        break;
                    }
                }
                true
            }
        };
        changed
    }

    pub fn lan_sight(&self, id: &str, node: &str) -> Option<&LanSight> {
        if !node.is_empty() {
            if let Some(s) = self.lan_seen.get(node) {
                return Some(s);
            }
        }
        let canon = canonical(id);
        if canon.is_empty() {
            return None;
        }
        self.lan_seen.values().find(|s| canonical(&s.id) == canon)
    }

    pub fn macs_for(&self, id: &str, node: &str) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(d) = self.device(id).or_else(|| self.by_node(node)) {
            out.extend(d.card.macs.iter().cloned());
        }
        if let Some(s) = self.lan_sight(id, node) {
            out.extend(s.macs.iter().cloned());
        }
        out.retain(|m| crate::wake::parse(m).is_some());
        out.sort();
        out.dedup();
        out
    }

    pub fn addrs_for(&self, id: &str, node: &str) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(d) = self.device(id).or_else(|| self.by_node(node)) {
            out.extend(d.card.addrs.iter().cloned());
        }
        if let Some(s) = self.lan_sight(id, node) {
            out.extend(s.addrs.iter().cloned());
        }
        out.retain(|a| crate::wake::parse_cidr(a).is_some());
        out.sort();
        out.dedup();
        out
    }

    // ---- messages ----

    /// The user writes something.
    pub fn say(&mut self, id: &str, body: &str) -> Result<(), &'static str> {
        if body.trim().is_empty() || body.len() > MAX_BODY {
            return Err("Mesaj çok uzun");
        }
        let with = self.met(id)?;
        let m = Message { mid: random_hex(16), with, mine: true, at: now_ms() / 1000, body: body.into(), state: WAITS, ..Default::default() };
        self.keep(m);
        Ok(())
    }

    /// The key of a device that was there at least once.
    pub fn met(&self, id: &str) -> Result<String, &'static str> {
        self.device(id).map(|d| d.node.clone()).filter(|n| !n.is_empty()).ok_or("Bu cihaz henüz hiç çevrimiçi görülmedi")
    }

    /// The user sends a file, which is on the disk already.
    pub fn say_file(&mut self, with: &str, mid: &str, file: FileInfo) {
        self.make_room(with, file.size);
        self.keep(Message { mid: mid.into(), with: with.into(), mine: true, at: now_ms() / 1000, state: WAITS, file: Some(file), ..Default::default() });
    }

    /// The next file for a device.
    pub fn waiting_file(&self, node: &str) -> Option<Message> {
        self.chats.iter().map(|(_, m)| m).find(|m| m.mine && m.state == WAITS && m.with == node && m.file.is_some()).cloned()
    }

    pub fn has(&self, node: &str, mid: &str) -> bool {
        self.chats.iter().any(|(_, m)| m.mid == mid && m.with == node)
    }

    /// Nobody writes that much in a minute.
    pub fn is_flood(&self, node: &str) -> bool {
        let now = now_ms() / 1000;
        self.chats.iter().filter(|(_, m)| !m.mine && m.with == node && m.at + 60 > now).count() >= PER_MINUTE
    }

    /// Such an old message is not kept, so it need not come.
    pub fn is_old(at: u64) -> bool {
        at.saturating_add(KEPT_SECS) < now_ms() / 1000
    }

    /// A file of another device that is complete and on the disk.
    pub fn take_file(&mut self, node: &str, mid: &str, at: u64, file: FileInfo) {
        self.make_room(node, file.size);
        let at = at.min(now_ms() / 1000);
        self.keep(Message { mid: mid.into(), with: node.into(), mine: false, at, state: ARRIVED, file: Some(file), ..Default::default() });
    }

    /// The oldest files go first, and the ones of the same device before the ones of others. One that still
    /// has to be sent stays.
    fn make_room(&mut self, with: &str, size: u64) {
        loop {
            let used = |one: bool| -> u64 {
                let all = self.chats.iter().filter(|(_, m)| !one || m.with == with);
                all.filter_map(|(_, m)| m.file.as_ref()).filter(|f| !f.gone).map(|f| f.size).sum()
            };
            let (own, all) = (used(true) + size > FILES_OF_ONE, used(false) + size > FILES_OF_ALL);
            if !own && !all {
                return;
            }
            let old = |m: &Message| m.file.as_ref().map_or(false, |f| !f.gone) && !(m.mine && m.state == WAITS);
            let i = self.chats.iter().position(|(_, m)| m.with == with && old(m));
            let i = i.or_else(|| self.chats.iter().position(|(_, m)| !own && old(m)));
            let Some(f) = i.and_then(|i| self.chats[i].1.file.as_mut()) else { return };
            f.gone = true;
        }
    }

    /// The names of the files on the disk that a message still needs.
    pub fn files(&self) -> HashSet<String> {
        self.chats.iter().filter(|(_, m)| m.file.as_ref().map_or(false, |f| !f.gone)).map(|(_, m)| m.key()).collect()
    }

    pub fn message(&self, n: u64) -> Option<&Message> {
        self.chats.iter().find(|(i, _)| *i == n).map(|(_, m)| m)
    }

    /// The user had the messages of a device up to this number on the screen.
    pub fn read_here(&mut self, id: &str, up_to: u64) -> bool {
        let Some(node) = self.device(id).map(|d| d.node.clone()) else { return false };
        let mut news = false;
        for (n, m) in &mut self.chats {
            if !m.mine && m.with == node && *n <= up_to && m.state == ARRIVED {
                m.state = SEEN;
                news = true;
            }
        }
        news
    }

    /// What this device read and its writer does not know yet.
    pub fn to_tell(&self, node: &str) -> Vec<String> {
        let all = self.chats.iter().map(|(_, m)| m).filter(|m| !m.mine && m.state == SEEN && m.with == node);
        all.take(KEPT_WITH_ONE).map(|m| m.mid.clone()).collect()
    }

    pub fn told(&mut self, node: &str, mids: &[String]) {
        for (_, m) in &mut self.chats {
            if !m.mine && m.with == node && m.state == SEEN && mids.contains(&m.mid) {
                m.state = READ;
            }
        }
    }

    /// The other user read these. Only messages to that device count.
    pub fn were_read(&mut self, node: &str, mids: &[String]) -> bool {
        let mids: HashSet<&String> = mids.iter().take(KEPT_WITH_ONE).collect();
        let mut news = false;
        for (_, m) in &mut self.chats {
            if m.mine && m.with == node && matches!(m.state, WAITS | ARRIVED) && mids.contains(&m.mid) {
                m.state = READ;
                news = true;
            }
        }
        news
    }

    pub fn mark_file(&mut self, node: &str, mid: &str, state: u8) {
        for (_, m) in &mut self.chats {
            // The other user may have read it before this device heard that it arrived.
            if m.mine && m.with == node && m.mid == mid && m.state == WAITS {
                m.state = state;
            }
        }
    }

    /// What still has to go to a device.
    pub fn waiting(&self, node: &str) -> Vec<Note> {
        let all = self.chats.iter().map(|(_, m)| m).filter(|m| m.mine && m.state == WAITS && m.with == node && m.file.is_none());
        all.take(AT_ONCE).map(|m| Note { mid: m.mid.clone(), at: m.at, body: m.body.clone() }).collect()
    }

    pub fn mark(&mut self, notes: &[Note], state: u8) {
        for (_, m) in &mut self.chats {
            if m.mine && m.state == WAITS && notes.iter().any(|n| n.mid == m.mid) {
                m.state = state;
            }
        }
    }

    /// Messages from another device. Returns whether there was a new one.
    pub fn take(&mut self, node: &str, notes: Vec<Note>) -> bool {
        let now = now_ms() / 1000;
        let mut news = false;
        for n in notes.into_iter().take(AT_ONCE) {
            let (known, many) = (self.has(node, &n.mid), self.is_flood(node));
            if known || many || n.mid.len() != 32 || n.body.trim().is_empty() || n.body.len() > MAX_BODY || Self::is_old(n.at) {
                continue;
            }
            // The clock of the other device may be ahead.
            self.keep(Message { mid: n.mid, with: node.into(), mine: false, at: n.at.min(now), body: n.body, state: ARRIVED, ..Default::default() });
            news = true;
        }
        news
    }

    fn keep(&mut self, m: Message) {
        let with = m.with.clone();
        self.last += 1;
        self.chats.push((self.last, m));
        let old = (now_ms() / 1000).saturating_sub(KEPT_SECS);
        self.chats.retain(|(_, m)| m.at > old);
        let mut too_many = self.chats.iter().filter(|(_, m)| m.with == with).count().saturating_sub(KEPT_WITH_ONE);
        self.chats.retain(|(_, m)| {
            let goes = too_many > 0 && m.with == with;
            too_many -= goes as usize;
            !goes
        });
        let rest = self.chats.len().saturating_sub(KEPT_MESSAGES);
        self.chats.drain(..rest);
    }

    /// The messages after number `after`, each with the present ID of the other device.
    pub fn messages(&self, after: u64) -> Vec<(u64, String, &Message)> {
        let name: BTreeMap<&str, &str> = self.contacts.values().map(|d| (d.node.as_str(), d.card.id.as_str())).collect();
        self.chats.iter().filter(|(n, _)| *n > after).filter_map(|(n, m)| Some((*n, name.get(m.with.as_str())?.to_string(), m))).collect()
    }

    /// The numbers of the own messages in one state.
    pub fn own_in(&self, state: u8) -> Vec<u64> {
        self.chats.iter().filter(|(_, m)| m.mine && m.state == state).map(|(n, _)| *n).collect()
    }

    /// The numbers of the own messages that have not arrived: the ones that wait and the refused ones.
    pub fn undelivered(&self) -> (Vec<u64>, Vec<u64>) {
        (self.own_in(WAITS), self.own_in(REFUSED))
    }

    /// The user changes an own message, or takes one out when there is no text: an own one there too
    /// unless `here` is set, and one of the other device only here. Returns the ID of the other device.
    pub fn change(&mut self, n: u64, text: Option<&str>, here: bool) -> Result<String, &'static str> {
        let i = self.chats.iter().position(|(k, _)| *k == n).ok_or("Failed")?;
        let m = &mut self.chats[i].1;
        let (mine, with, mid) = (m.mine, m.with.clone(), m.mid.clone());
        match text {
            Some(t) if !mine || m.file.is_some() || t.trim().is_empty() || t.len() > MAX_BODY => return Err("Failed"),
            Some(t) => (m.body, m.edited) = (t.into(), true),
            None => {
                self.chats.remove(i);
            }
        }
        self.changes += 1;
        if mine && !(text.is_none() && here) {
            self.to_change.retain(|c| c.with != with || c.mid != mid);
            self.to_change.push(Change { with: with.clone(), mid, body: text.map(Into::into) });
            let too_many = self.to_change.len().saturating_sub(KEPT_WITH_ONE);
            self.to_change.drain(..too_many);
            Ok(self.by_node(&with).map(|d| d.card.id.clone()).unwrap_or_default())
        } else {
            Ok(String::new())
        }
    }

    /// What a device has to hear about messages that it has.
    pub fn changes_for(&self, node: &str) -> Vec<Change> {
        self.to_change.iter().filter(|c| c.with == node).take(AT_ONCE).map(|c| Change { with: String::new(), ..c.clone() }).collect()
    }

    pub fn changes_told(&mut self, node: &str, told: &[Change]) {
        self.to_change.retain(|c| c.with != node || !told.iter().any(|t| t.mid == c.mid && t.body == c.body));
    }

    /// Another device changed messages that it wrote. Returns whether one of them is here.
    pub fn were_changed(&mut self, node: &str, all: Vec<Change>) -> bool {
        let mut news = false;
        for c in all.into_iter().take(AT_ONCE) {
            let Some(i) = self.chats.iter().position(|(_, m)| !m.mine && m.with == node && m.mid == c.mid) else { continue };
            let m = &mut self.chats[i].1;
            match c.body {
                Some(t) if m.file.is_some() || t.trim().is_empty() || t.len() > MAX_BODY => continue,
                Some(t) => (m.body, m.edited) = (t, true),
                None => {
                    self.chats.remove(i);
                }
            }
            news = true;
        }
        self.changes += news as u64;
        news
    }

    pub fn clear(&mut self, id: &str) -> bool {
        let Some(node) = self.device(id).map(|d| d.node.clone()) else { return false };
        let before = self.chats.len();
        self.chats.retain(|(_, m)| m.with != node);
        self.chats.len() != before
    }

    /// Leaves out what a version with a shared list wrote, and what nobody needs any more.
    pub fn brought_up(mut self) -> Self {
        self.contacts.retain(|_, d| d.is_friend());
        let nodes: HashSet<&String> = self.contacts.values().map(|d| &d.node).collect();
        self.chats.retain(|(_, m)| nodes.contains(&m.with));
        self
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn node(c: char) -> String {
        c.to_string().repeat(64)
    }

    fn card(id: &str) -> Card {
        Card { id: id.into(), name: format!("{id} name"), os: "Windows".into(), ..Default::default() }
    }

    fn ids(b: &Book) -> Vec<&str> {
        b.devices().map(|d| d.card.id.as_str()).collect()
    }

    fn note(i: usize, body: &str) -> Note {
        Note { mid: format!("{i:032x}"), at: now_ms() / 1000 - 600 + i as u64 / 10, body: body.into() }
    }

    #[test]
    fn only_the_user_puts_a_device_into_the_list() {
        let mut b = Book::default();
        assert!(b.pair(card("phone"), &node('a'), false) && !b.pair(card("phone"), &node('a'), false));
        let d = b.device("PHONE").unwrap();
        assert!(!d.listed && d.known && d.is_friend());
        assert!(b.list("Phone", Card::default()) && b.device("phone").unwrap().listed);
        assert!(b.list("123 456 789", card("x")) && !b.list("  ", Card::default()));
        let d = b.device("123456789").unwrap();
        assert_eq!((d.listed, d.known, d.card.name.as_str(), d.node.as_str()), (true, false, "x name", ""));
        for i in 0..2 * MAX_DEVICES {
            b.list(&format!("d{i}"), Card::default());
        }
        assert_eq!(b.contacts.len(), MAX_DEVICES);
    }

    #[test]
    fn whoever_is_removed_is_a_stranger_again() {
        let mut b = Book::default();
        b.pair(card("phone"), &node('a'), true);
        b.list("phone", Card::default());
        b.say("phone", "x").unwrap();
        assert!(!b.forget("phone"), "it is in the list");
        assert!(b.remove("phone") && !b.remove("phone"));
        assert!(!b.is_friend(&node('a')) && b.messages(0).is_empty());
        b.pair(card("phone"), &node('a'), true);
        assert!(b.forget("phone") && b.device("phone").is_none());
    }

    #[test]
    fn a_claimed_id_takes_nobodys_place() {
        let mut b = Book::default();
        b.pair(card("mama"), &node('a'), true);
        // Somebody with the password says that it is the device of the mother.
        assert!(!b.pair(card("mama"), &node('e'), false));
        assert!(!b.found("mama", &node('e')));
        assert_eq!(b.device("mama").unwrap().node, node('a'));
        // A known device cannot take the ID of another one either.
        b.pair(card("evil"), &node('e'), true);
        assert!(!b.hello(&node('e'), Card { name: String::new(), os: String::new(), ..card("mama") }));
        assert_eq!((b.device("mama").unwrap().node.clone(), b.device("evil").unwrap().node.clone()), (node('a'), node('e')));
        // The computer was set up again: it has the ID and knows the password.
        assert!(!b.pair(card("mama"), &node('b'), true));
        assert_eq!(b.device("mama").unwrap().node, node('b'));
        assert!(!b.is_friend(&node('a')) && !b.is_friend(""));
    }

    #[test]
    fn a_device_from_the_list_is_met_later() {
        let mut b = Book::default();
        b.list("phone", Card::default());
        assert!(b.say("phone", "x").is_err() && !b.is_friend(&node('a')));
        assert!(b.found("Phone", &node('a')) && !b.found("phone", &node('a')) && !b.found("nobody", &node('c')));
        assert!(b.is_friend(&node('a')) && b.say("phone", "x").is_ok());
        // Nobody proved anything yet, so the ID may lead to another device tomorrow.
        assert!(b.found("phone", &node('b')));
    }

    #[test]
    fn a_new_id_keeps_the_name_the_chat_and_the_place_in_the_list() {
        let mut b = Book::default();
        b.pair(card("111222333"), &node('a'), true);
        b.list("111222333", Card::default());
        b.rename("111222333", " Ofis ");
        b.say("111222333", "one").unwrap();
        assert!(b.hello(&node('a'), card("ofis-pc")) && !b.hello(&node('a'), card("ofis-pc")));
        let d = b.device("OFIS-PC").unwrap();
        assert_eq!((d.alias.as_str(), d.listed, b.messages(0)[0].1.as_str(), ids(&b)), ("Ofis", true, "ofis-pc", vec!["ofis-pc"]));
    }

    #[test]
    fn a_card_tells_what_is_new_and_forgets_nothing() {
        let mut b = Book::default();
        let full = Card { macs: vec!["02:00:00:00:00:01".into()], addrs: vec!["192.168.1.5:21287".into()], relay: "https://relay.example./".into(), ..card("pc") };
        b.pair(full.clone(), &node('a'), true);
        // Right after its start it does not know everything yet.
        assert!(!b.hello(&node('a'), card("pc")));
        assert_eq!(b.device("pc").unwrap().card, full);
        assert!(!b.hello(&node('x'), card("stranger")) && b.contacts.len() == 1);
        let bad = Card { name: "a\nb\u{7}".repeat(200), macs: vec!["x".into(), "aa:bb:cc:dd:ee:f0".into()], addrs: vec!["evil".into(), "10.0.0.1:5".into()], relay: "nonsense".into(), ..card("pc") };
        assert!(b.hello(&node('a'), bad));
        let c = &b.device("pc").unwrap().card;
        assert_eq!((c.name.len(), c.macs.len(), c.addrs.len(), c.relay.as_str()), (60, 1, 1, "https://relay.example./"));
    }

    #[test]
    fn a_message_waits_arrives_once_or_is_refused() {
        let (mut pc, mut phone) = (Book::default(), Book::default());
        pc.pair(card("phone"), &node('b'), true);
        phone.pair(card("pc"), &node('a'), true);
        pc.say("phone", "merhaba").unwrap();
        let on_the_way = pc.waiting(&node('b'));
        assert_eq!((on_the_way.len(), pc.undelivered().0.len()), (1, 1));
        assert!(phone.take(&node('a'), on_the_way.clone()) && !phone.take(&node('a'), on_the_way.clone()));
        pc.mark(&on_the_way, ARRIVED);
        assert!(pc.waiting(&node('b')).is_empty() && pc.undelivered() == (vec![], vec![]));
        let got = phone.messages(0);
        assert_eq!((got.len(), got[0].1.as_str(), got[0].2.body.as_str(), got[0].2.mine), (1, "pc", "merhaba", false));
        assert!(phone.messages(got[0].0).is_empty());
        pc.say("phone", "two").unwrap();
        pc.mark(&pc.waiting(&node('b')), REFUSED);
        assert_eq!(pc.undelivered().1.len(), 1);
        for bad in ["", "  ", &"x".repeat(MAX_BODY + 1)] {
            assert!(pc.say("phone", bad).is_err());
        }
        assert!(pc.clear("phone") && !pc.clear("phone") && pc.device("phone").is_some());
    }

    #[test]
    fn whoever_wrote_hears_that_it_was_read() {
        let (mut pc, mut phone) = (Book::default(), Book::default());
        pc.pair(card("phone"), &node('b'), true);
        pc.pair(card("other"), &node('c'), true);
        phone.pair(card("pc"), &node('a'), true);
        for text in ["one", "two"] {
            pc.say("phone", text).unwrap();
        }
        let notes = pc.waiting(&node('b'));
        phone.take(&node('a'), notes.clone());
        pc.mark(&notes, ARRIVED);
        // Only what was on the screen.
        assert!(phone.to_tell(&node('a')).is_empty() && phone.read_here("pc", 1) && !phone.read_here("pc", 1));
        let mids = phone.to_tell(&node('a'));
        assert_eq!(mids, [notes[0].mid.clone()]);
        // Another device cannot say it.
        assert!(!pc.were_read(&node('c'), &mids) && pc.own_in(READ).is_empty());
        assert!(pc.were_read(&node('b'), &mids) && !pc.were_read(&node('b'), &mids));
        assert_eq!(pc.own_in(READ), [1]);
        phone.told(&node('a'), &mids);
        assert!(phone.to_tell(&node('a')).is_empty());
        // The answer to the message itself may come later than that.
        pc.mark(&notes, ARRIVED);
        assert_eq!(pc.own_in(READ), [1]);
    }

    #[test]
    fn the_name_of_a_file_is_only_a_name() {
        for (name, clean) in [
            ("Rapor 2026.pdf", "Rapor 2026.pdf"), ("../../x.txt", "x.txt"), ("C:\\Windows\\a.dll", "a.dll"), ("a:b?.txt", "a_b_.txt"),
            ("con.txt", "_con.txt"), ("LPT1", "_LPT1"), ("console.txt", "console.txt"), ("a.txt. . ", "a.txt"), ("..", "file"), ("", "file"),
            ("gpj\u{202e}.exe", "gpj.exe"), (".gitignore", ".gitignore"), ("a\nb.txt", "ab.txt"),
        ] {
            assert_eq!(clean_name(name), clean, "{name:?}");
        }
        let long = clean_name(&format!("{}.docx", "ğ".repeat(500)));
        assert!(long.chars().count() == 105 && long.ends_with(".docx"));
        assert!(is_mid(&"0f".repeat(16)));
        for bad in ["", "../../../../../../../../../../x.x", &"0F".repeat(16), &"0f".repeat(17)] {
            assert!(!is_mid(bad), "{bad}");
        }
    }

    #[test]
    fn old_files_make_room_and_their_messages_stay() {
        let mut b = Book::default();
        b.pair(card("a"), &node('a'), true);
        b.pair(card("b"), &node('b'), true);
        let file = |name: &str| FileInfo { name: name.into(), size: MAX_FILE, ..Default::default() };
        let mid = |i: usize| format!("{i:032x}");
        b.take_file(&node('b'), &mid(99), 5000000000, file("b"));
        b.say_file(&node('a'), &mid(98), file("waits"));
        for i in 0..8 {
            b.take_file(&node('a'), &mid(i), now_ms() / 1000, file("a"));
        }
        let files = b.files();
        assert_eq!((files.len(), b.messages(0).len()), (6, 10));
        // The ones of the other device, the one that still has to go, and the newest.
        for (n, i) in [('b', 99), ('a', 98), ('a', 7)] {
            assert!(files.contains(&file_key(&node(n), &mid(i))), "{n} {i}");
        }
        assert!(b.waiting(&node('a')).is_empty() && b.waiting_file(&node('a')).is_some() && b.has(&node('a'), &mid(0)));
        b.mark_file(&node('a'), &mid(98), TOO_OLD);
        assert!(b.waiting_file(&node('a')).is_none() && b.own_in(TOO_OLD).len() == 1);
    }

    #[test]
    fn nobody_fills_the_book() {
        let mut b = Book::default();
        b.pair(card("a"), &node('a'), true);
        b.pair(card("b"), &node('b'), true);
        b.say("b", "stays").unwrap();
        for i in 0..30 {
            b.take(&node('a'), (0..40).map(|j| note(i * 40 + j, "x")).collect());
        }
        assert_eq!(b.messages(0).iter().filter(|m| m.1 == "a").count(), KEPT_WITH_ONE);
        assert_eq!(b.messages(0).iter().filter(|m| m.1 == "b").count(), 1);
        // More than a person writes in a minute.
        let now = now_ms() / 1000;
        let quick = |i: usize| Note { mid: format!("{:032x}", 1 << 20 | i), at: now, body: "x".into() };
        for i in 0..4 {
            b.take(&node('b'), (0..40).map(|j| quick(i * 40 + j)).collect());
        }
        assert_eq!(b.messages(0).iter().filter(|m| m.1 == "b").count(), 1 + PER_MINUTE);
        let bad = [Note { at: 5, ..note(1, "x") }, Note { mid: "x".into(), ..note(1, "x") }, note(1, ""), note(1, &"x".repeat(MAX_BODY + 1))];
        assert!(bad.into_iter().all(|n| !b.take(&node('b'), vec![n])));
        // A clock that is ahead does not keep a message at the end for ever.
        let mut c = Book::default();
        c.pair(card("a"), &node('a'), true);
        c.take(&node('a'), vec![Note { at: now + 99999, ..note(7, "x") }]);
        assert!(c.messages(0)[0].2.at <= now + 1);
    }

    #[test]
    fn the_file_of_the_shared_list_opens_and_shows_nobody() {
        let old = serde_json::json!({ "devices": { "phone": { "id": "phone", "machine": "m", "gone": false } }, "names": {}, "log": [[3, { "mid": "x" }]], "last": 3, "seen": {} });
        let b = serde_json::from_value::<Book>(old).unwrap().brought_up();
        assert!(b.contacts.is_empty() && b.chats.is_empty() && b.last == 3);
        let mut b = Book::default();
        b.pair(card("phone"), &node('a'), true);
        b.say("phone", "x").unwrap();
        let again: Book = serde_json::from_slice(&serde_json::to_vec(&b).unwrap()).unwrap();
        assert_eq!((again.brought_up().messages(0).len(), b.messages(0).len()), (1, 1));
    }
}
