//! The files of messages. One goes over a stream of its own from device to device, waits for whoever is
//! away and goes on where it was cut off.
//!
//! Here a file has a number for a name and no ending, so nothing opens or starts it by accident. The app
//! hands a file in and takes it out over the local entry (`put` and `get`). The engine may run with more
//! rights than the user, so it never opens a path that somebody gives it.
use crate::{
    book::{Book, clean_name, file_key, is_mid, FileInfo, Message, ARRIVED, LOST, MAX_FILE, REFUSED, TOO_OLD},
    engine::{no, Engine, Touch},
    keys::{hex, random_hex},
    room::{Line, Room},
    wire,
};
use anyhow::{bail, Context, Result};
use iroh::endpoint::{Connection, RecvStream, SendStream};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt},
    net::TcpStream,
    time::{timeout, Instant},
};

const CHUNK: usize = 32 << 10;
/// Nothing moved for that long.
const STUCK: Duration = Duration::from_secs(30);
/// The other device answers with how much it has. This bit marks the last answer: 0 when all is well.
const END: u64 = 1 << 63;
/// What was cut off is kept that long, so that it can go on.
const HALF: Duration = Duration::from_secs(3 * 24 * 3600);

#[derive(Default)]
pub struct Files {
    /// When the next try is, by the key of the other device.
    touch: Mutex<HashMap<String, Touch>>,
    /// How much of a file the other device has, in percent.
    sent: Mutex<HashMap<String, u8>>,
    /// Files that are being written. Nobody sweeps them away.
    busy: Mutex<HashSet<String>>,
    /// Devices that send a file at the moment. One at a time.
    senders: Mutex<HashSet<String>>,
    /// Files of rooms that are complete on the disk.
    here: Mutex<HashSet<String>>,
}

impl Files {
    pub fn may_try(&self, node: &str) -> bool {
        self.touch.lock().unwrap().get(node).map_or(true, Touch::due)
    }

    pub fn percent(&self, key: &str) -> Option<u8> {
        self.sent.lock().unwrap().get(key).copied()
    }
}

/// Takes a name out of a set again, however the work ends.
struct Held<'a>(&'a Mutex<HashSet<String>>, String);

impl<'a> Held<'a> {
    fn new(set: &'a Mutex<HashSet<String>>, name: &str) -> Option<Self> {
        set.lock().unwrap().insert(name.to_owned()).then(|| Self(set, name.to_owned()))
    }
}

impl Drop for Held<'_> {
    fn drop(&mut self) {
        self.0.lock().unwrap().remove(&self.1);
    }
}

/// What the sender says first.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
struct Offer {
    mid: String,
    at: u64,
    name: String,
    size: u64,
    sha: String,
}

impl Engine {
    fn file_dir(&self) -> PathBuf {
        PathBuf::from(self.settings().dir).join("files")
    }

    /// Removes the files that belong to no message any more.
    pub(crate) fn sweep_files(&self) {
        let Ok(all) = std::fs::read_dir(self.file_dir()) else { return };
        let all: Vec<_> = all.flatten().collect();
        // In this order: a file that is done gets into the book before it is free.
        let busy = self.files.busy.lock().unwrap().clone();
        let mut needed = self.book.lock().unwrap().files();
        needed.extend(self.lines_with_files().iter().map(|(rid, l, _)| l.key(rid)));
        for f in all {
            let name = f.file_name().to_string_lossy().into_owned();
            let key = name.split('.').next().unwrap_or_default();
            if busy.contains(key) || key == name && needed.contains(key) {
                continue;
            }
            let young = || f.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).map_or(true, |t| t < HALF);
            if key != name && young() {
                continue;
            }
            std::fs::remove_file(f.path()).ok();
        }
    }

    // ---- between the app and the engine on this device ----

    /// The user sends a file: `{ to, name, size }`, and then what is in it.
    pub(crate) async fn put_file(self: &Arc<Self>, v: &Value, mut tcp: TcpStream) -> Result<()> {
        let size = v["size"].as_u64().unwrap_or(0);
        if let Some(rid) = v["rid"].as_str() {
            return self.put_in_room(rid, size, v["name"].as_str().unwrap_or_default(), tcp).await;
        }
        let with = match self.book.lock().unwrap().met(v["to"].as_str().unwrap_or_default()) {
            _ if size == 0 => Err("file-empty"),
            _ if size > MAX_FILE => Err("file-too-big"),
            with => with,
        };
        let with = match with {
            Ok(with) => with,
            Err(e) => return wire::write_line(&mut tcp, &json!({ "error": e })).await,
        };
        let mid = random_hex(16);
        let key = file_key(&with, &mid);
        let _busy = Held::new(&self.files.busy, &key);
        let Some(sha) = self.take_from_app(&key, size, &mut tcp).await? else { return Ok(()) };
        let name = clean_name(v["name"].as_str().unwrap_or_default());
        self.book.lock().unwrap().say_file(&with, &mid, FileInfo { name, size, sha, gone: false });
        self.files.touch.lock().unwrap().remove(&with);
        self.hurry_to(v["to"].as_str().unwrap_or_default());
        self.news();
        wire::write_line(&mut tcp, &json!({ "ok": true })).await
    }

    /// Writes what the app hands in to the disk. Returns its digest, or nothing after telling the app.
    async fn take_from_app(&self, key: &str, size: u64, tcp: &mut TcpStream) -> Result<Option<String>> {
        let (new, done) = (self.file_dir().join(format!("{key}.new")), self.file_dir().join(key));
        wire::write_line(tcp, &json!({ "ok": true })).await?;
        let taken = async {
            tokio::fs::create_dir_all(self.file_dir()).await?;
            let (mut f, mut sha, mut left) = (File::create(&new).await?, Sha256::new(), size);
            let mut b = vec![0; CHUNK];
            while left > 0 {
                let most = b.len().min(left as usize);
                let n = timeout(STUCK, tcp.read(&mut b[..most])).await??;
                if n == 0 {
                    bail!("cut off");
                }
                sha.update(&b[..n]);
                f.write_all(&b[..n]).await?;
                left -= n as u64;
            }
            f.flush().await?;
            drop(f);
            tokio::fs::rename(&new, &done).await?;
            anyhow::Ok(hex(&sha.finalize()))
        }
        .await;
        match taken {
            Ok(sha) => Ok(Some(sha)),
            Err(_) => {
                tokio::fs::remove_file(&new).await.ok();
                wire::write_line(tcp, &json!({ "error": "file-not-taken" })).await.ok();
                Ok(None)
            }
        }
    }

    /// A file for everybody in a room. Each member fetches it.
    async fn put_in_room(self: &Arc<Self>, rid: &str, size: u64, name: &str, mut tcp: TcpStream) -> Result<()> {
        let rid = match self.which_room(rid) {
            _ if size == 0 => Err("file-empty".to_owned()),
            _ if size > MAX_FILE => Err("file-too-big".to_owned()),
            rid => rid,
        };
        let rid = match rid {
            Ok(rid) => rid,
            Err(e) => return wire::write_line(&mut tcp, &json!({ "error": e })).await,
        };
        let id = random_hex(12);
        let key = Line { id: id.clone(), ..Default::default() }.key(&rid);
        let _busy = Held::new(&self.files.busy, &key);
        let Some(sha) = self.take_from_app(&key, size, &mut tcp).await? else { return Ok(()) };
        self.room_for_file(&rid, size);
        let info = FileInfo { name: clean_name(name), size, sha, gone: false };
        let said = self.say_in_room(&rid, |r, me| r.say_file(me, id, info));
        wire::write_line(&mut tcp, &said.map_or_else(|e| json!({ "error": e }), |()| json!({ "ok": true }))).await
    }

    /// The user opens the file of a message, or of a line in a room.
    pub(crate) async fn get_file(&self, v: &Value, mut tcp: TcpStream) -> Result<()> {
        let file = if let Some(rid) = v["rid"].as_str() {
            let l = self.line_number(rid, v["line"].as_u64().unwrap_or(0));
            l.and_then(|l| Some((l.key(rid), l.file.clone().filter(|f| !f.gone)?)))
        } else {
            let m = self.book.lock().unwrap().message(v.as_u64().unwrap_or(0)).cloned();
            m.and_then(|m| Some((m.key(), m.file.clone().filter(|f| !f.gone)?)))
        };
        let opened = match file {
            Some((key, info)) => File::open(self.file_dir().join(key)).await.ok().map(|f| (f, info)),
            None => None,
        };
        let Some((mut f, info)) = opened else {
            return wire::write_line(&mut tcp, &json!({ "error": "file-gone" })).await;
        };
        wire::write_line(&mut tcp, &json!({ "ok": true, "name": info.name, "size": info.size })).await?;
        let mut b = vec![0; CHUNK];
        loop {
            let n = f.read(&mut b).await?;
            if n == 0 {
                return Ok(tcp.shutdown().await?);
            }
            timeout(STUCK, tcp.write_all(&b[..n])).await??;
        }
    }

    // ---- between the devices ----

    /// Sends what waits for the device at the other end.
    pub(crate) async fn send_files(self: Arc<Self>, c: Connection) {
        let who = c.remote_id().to_string();
        if self.book.lock().unwrap().waiting_file(&who).is_none() {
            return;
        }
        {
            let mut all = self.files.touch.lock().unwrap();
            let t = all.entry(who.clone()).or_default();
            if !t.due() {
                return;
            }
            t.busy = true;
        }
        let mut ok = true;
        while ok {
            let Some(m) = self.book.lock().unwrap().waiting_file(&who) else { break };
            let state = self.send_file(&c, &m).await;
            self.files.sent.lock().unwrap().remove(&m.key());
            match state {
                Ok(state) => self.book.lock().unwrap().mark_file(&who, &m.mid, state),
                Err(_) => ok = false,
            }
            self.news();
        }
        if let Some(t) = self.files.touch.lock().unwrap().get_mut(&who) {
            t.done(ok);
        }
    }

    async fn send_file(self: &Arc<Self>, c: &Connection, m: &Message) -> Result<u8> {
        let (key, info) = (m.key(), m.file.clone().context("no file")?);
        let Ok(mut f) = File::open(self.file_dir().join(&key)).await else { return Ok(LOST) };
        let _load = self.load(c);
        let offer = Offer { mid: m.mid.clone(), at: m.at, name: info.name, size: info.size, sha: info.sha };
        let (mut s, mut r, reply) = self.ask(c, "file", json!(offer)).await?;
        if reply["ok"] != true {
            return match reply["e"].as_str().unwrap_or_default() {
                "stranger" => Ok(REFUSED),
                "not here" => Ok(TOO_OLD),
                "bad" => Ok(LOST),
                _ => bail!("not now"),
            };
        }
        if reply["done"] == true {
            return Ok(ARRIVED);
        }
        // A session on the same connection goes first.
        s.set_priority(-10).ok();
        let mut sent = reply["have"].as_u64().unwrap_or(0).min(info.size);
        f.seek(std::io::SeekFrom::Start(sent)).await?;
        let (mut there, mut told) = (sent, Instant::now());
        let mut b = vec![0; CHUNK];
        // The answers are read whole, so waiting for one of them never stops in the middle of it.
        let (tell, mut answers) = tokio::sync::mpsc::unbounded_channel();
        let reads = async move {
            while let Ok(n) = r.read_u64().await {
                tell.send(n).ok();
            }
            drop(tell);
            std::future::pending::<()>().await;
        };
        let work = async {
            loop {
                // On the shared relay only a little is on the way, or a session on it would stand still.
                if sent < info.size && sent.saturating_sub(there) < wire::room(c) {
                    let n = f.read(&mut b).await?;
                    if n == 0 {
                        return anyhow::Ok(LOST);
                    }
                    timeout(STUCK, s.write_all(&b[..n])).await??;
                    sent += n as u64;
                    if sent >= info.size {
                        s.finish().ok();
                    }
                }
                let wait = sent >= info.size || sent.saturating_sub(there) >= wire::room(c);
                let answer = if wait { timeout(STUCK, answers.recv()).await?.context("cut off")? } else { answers.try_recv().unwrap_or(there) };
                if answer & END != 0 {
                    return Ok(if answer == END { ARRIVED } else { LOST });
                }
                there = answer;
                self.files.sent.lock().unwrap().insert(key.clone(), (there * 100 / info.size).min(100) as u8);
                if told.elapsed() > Duration::from_millis(700) {
                    told = Instant::now();
                    self.changed();
                }
            }
        };
        tokio::select! {
            done = work => done,
            _ = reads => bail!("cut off"),
        }
    }

    /// A friend sends a file.
    pub(crate) async fn file_called(self: &Arc<Self>, c: &Connection, v: Value, mut s: SendStream, mut r: RecvStream) -> Result<()> {
        let who = c.remote_id().to_string();
        let o: Offer = serde_json::from_value(v).unwrap_or_default();
        if !is_mid(&o.mid) || o.size == 0 || o.size > MAX_FILE || o.sha.len() != 64 || Book::is_old(o.at) {
            wire::send(&mut s, &no("bad")).await?;
            return Ok(s.finish()?);
        }
        let (known, flood) = {
            let b = self.book.lock().unwrap();
            (b.has(&who, &o.mid), b.is_flood(&who))
        };
        if known {
            wire::send(&mut s, &json!({ "ok": true, "done": true })).await?;
            return Ok(s.finish()?);
        }
        let one = Held::new(&self.files.senders, &who);
        if flood || one.is_none() {
            wire::send(&mut s, &no("busy")).await?;
            return Ok(s.finish()?);
        }
        let key = file_key(&who, &o.mid);
        let _busy = Held::new(&self.files.busy, &key);
        let _load = self.load(c);
        let (part, done) = (self.file_dir().join(format!("{key}.part")), self.file_dir().join(&key));
        tokio::fs::create_dir_all(self.file_dir()).await?;
        self.drop_other_parts(&who, &key);
        let mut f = tokio::fs::OpenOptions::new().create(true).truncate(false).read(true).write(true).open(&part).await?;
        let mut sha = Sha256::new();
        let mut have = 0u64;
        let mut b = vec![0; CHUNK];
        // What is there from the last time counts too.
        loop {
            let n = f.read(&mut b).await?;
            if n == 0 {
                break;
            }
            sha.update(&b[..n]);
            have += n as u64;
        }
        if have > o.size {
            f.set_len(0).await?;
            f.seek(std::io::SeekFrom::Start(0)).await?;
            (have, sha) = (0, Sha256::new());
        }
        wire::send(&mut s, &json!({ "ok": true, "have": have })).await?;
        while have < o.size {
            let most = b.len().min((o.size - have) as usize);
            let n = match timeout(STUCK, r.read(&mut b[..most])).await {
                Ok(Ok(Some(n))) => n,
                // The rest comes the next time.
                _ => {
                    f.flush().await?;
                    bail!("cut off");
                }
            };
            sha.update(&b[..n]);
            f.write_all(&b[..n]).await?;
            have += n as u64;
            s.write_u64(have).await?;
        }
        f.flush().await?;
        f.sync_all().await.ok();
        drop(f);
        if hex(&sha.finalize()) != o.sha {
            tokio::fs::remove_file(&part).await.ok();
            s.write_u64(END | 1).await?;
            return Ok(s.finish()?);
        }
        tokio::fs::rename(&part, &done).await?;
        {
            let mut book = self.book.lock().unwrap();
            // The user may have removed the device while the file came.
            if book.by_node(&who).is_some() {
                let info = FileInfo { name: clean_name(&o.name), size: o.size, sha: o.sha, gone: false };
                book.take_file(&who, &o.mid, o.at, info);
            }
        }
        self.news();
        s.write_u64(END).await?;
        s.finish()?;
        Ok(())
    }

    // ---- the files of rooms ----

    /// Asks the members for the files that are not here yet, one after the other in each room.
    pub(crate) fn tend_room_files(self: &Arc<Self>) {
        for (rid, line, nodes) in self.lines_with_files() {
            let key = line.key(&rid);
            if self.is_here(&key) || self.files.busy.lock().unwrap().contains(&key) || !self.files.may_try(&key) {
                continue;
            }
            let live: Vec<Connection> = nodes.into_iter().filter_map(|n| self.live(n)).collect();
            let turn = format!("room {rid}");
            if live.is_empty() || !self.files.senders.lock().unwrap().insert(turn.clone()) {
                continue;
            }
            let me = self.clone();
            tokio::spawn(async move {
                {
                    let _turn = Held(&me.files.senders, turn);
                    let mut ok = false;
                    for c in live {
                        ok = me.fetch_file(&c, &rid, &line).await.is_ok();
                        if ok {
                            break;
                        }
                    }
                    me.files.sent.lock().unwrap().remove(&key);
                    me.files.touch.lock().unwrap().entry(key).or_default().done(ok);
                    me.news();
                }
                // The next one of the room.
                me.stir_soon();
            });
        }
    }

    /// Whether a file is complete on the disk. Looking there every time would be a lot.
    fn is_here(&self, key: &str) -> bool {
        let mut here = self.files.here.lock().unwrap();
        if here.len() > 20_000 {
            here.clear();
        }
        here.contains(key) || self.file_dir().join(key).exists() && here.insert(key.to_owned())
    }

    /// By the number of the line: how much of its file is here in percent, or -1 when it made place.
    pub(crate) fn missing_files(&self, r: &Room, lines: &[(u64, String)]) -> Value {
        let mut all = serde_json::Map::new();
        for (n, id) in lines {
            let Some(l) = r.chat.iter().find(|l| l.id == *id) else { continue };
            let Some(f) = &l.file else { continue };
            let key = l.key(&r.rid);
            if f.gone {
                all.insert(n.to_string(), json!(-1));
            } else if !self.is_here(&key) {
                all.insert(n.to_string(), json!(self.files.percent(&key).unwrap_or(0)));
            }
        }
        Value::Object(all)
    }

    async fn fetch_file(self: &Arc<Self>, c: &Connection, rid: &str, line: &Line) -> Result<()> {
        let (key, info) = (line.key(rid), line.file.clone().context("no file")?);
        let _busy = Held::new(&self.files.busy, &key).context("busy")?;
        let _load = self.load(c);
        tokio::fs::create_dir_all(self.file_dir()).await?;
        let (part, done) = (self.file_dir().join(format!("{key}.part")), self.file_dir().join(&key));
        let mut f = tokio::fs::OpenOptions::new().create(true).truncate(false).read(true).write(true).open(&part).await?;
        let (mut sha, mut have, mut b) = (Sha256::new(), 0u64, vec![0; CHUNK]);
        loop {
            let n = f.read(&mut b).await?;
            if n == 0 {
                break;
            }
            sha.update(&b[..n]);
            have += n as u64;
        }
        if have > info.size {
            f.set_len(0).await?;
            f.seek(std::io::SeekFrom::Start(0)).await?;
            (have, sha) = (0, Sha256::new());
        }
        let v = json!({ "op": "file", "rid": rid, "line": line.id, "have": have });
        let (_s, mut r, reply) = self.ask(c, "room", v).await?;
        if reply["ok"] != true {
            bail!("not there");
        }
        let mut told = Instant::now();
        while have < info.size {
            let most = b.len().min((info.size - have) as usize);
            let n = match timeout(STUCK, r.read(&mut b[..most])).await {
                Ok(Ok(Some(n))) => n,
                _ => {
                    f.flush().await?;
                    bail!("cut off");
                }
            };
            sha.update(&b[..n]);
            f.write_all(&b[..n]).await?;
            have += n as u64;
            self.files.sent.lock().unwrap().insert(key.clone(), (have * 100 / info.size) as u8);
            if told.elapsed() > Duration::from_millis(700) {
                told = Instant::now();
                self.changed();
            }
        }
        f.flush().await?;
        f.sync_all().await.ok();
        drop(f);
        if hex(&sha.finalize()) != info.sha {
            tokio::fs::remove_file(&part).await.ok();
            bail!("not what it should be");
        }
        self.room_for_file(rid, 0);
        Ok(tokio::fs::rename(&part, &done).await?)
    }

    /// A member wants a file of the room.
    pub(crate) async fn room_file_called(self: &Arc<Self>, c: &Connection, who: &str, v: &Value, mut s: SendStream) -> Result<()> {
        let rid = v["rid"].as_str().unwrap_or_default();
        let line = self.line_for(rid, v["line"].as_str().unwrap_or_default(), who);
        let file = line.and_then(|l| Some((l.key(rid), l.file.clone()?.size)));
        let opened = match file {
            Some((key, size)) => File::open(self.file_dir().join(key)).await.ok().map(|f| (f, size)),
            None => None,
        };
        let have = v["have"].as_u64().unwrap_or(0);
        let Some((mut f, _)) = opened.filter(|(_, size)| have <= *size) else {
            wire::send(&mut s, &no("not there")).await?;
            return Ok(s.finish()?);
        };
        let _load = self.load(c);
        wire::send(&mut s, &json!({ "ok": true })).await?;
        s.set_priority(-10).ok();
        f.seek(std::io::SeekFrom::Start(have)).await?;
        let mut b = vec![0; CHUNK];
        loop {
            let n = f.read(&mut b).await?;
            if n == 0 {
                s.finish()?;
                timeout(STUCK, s.stopped()).await.ok();
                return Ok(());
            }
            timeout(STUCK, s.write_all(&b[..n])).await??;
        }
    }

    /// A device has one unfinished file here, so nobody fills the disk with halves.
    fn drop_other_parts(&self, node: &str, key: &str) {
        let Ok(all) = std::fs::read_dir(self.file_dir()) else { return };
        for f in all.flatten() {
            let name = f.file_name().to_string_lossy().into_owned();
            if name.ends_with(".part") && name.starts_with(&file_key(node, "")) && !name.starts_with(key) {
                std::fs::remove_file(f.path()).ok();
            }
        }
    }
}
