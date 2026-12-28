//! How two devices talk on a stream: short JSON notes with their length in front, and after that, for
//! remote control and the LAN bridge, the bytes of a connection of the app.
use anyhow::{bail, Context, Result};
use iroh::endpoint::{Connection, RecvStream, SendStream};
use serde::{de::DeserializeOwned, Serialize};
use std::{
    sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering::SeqCst},
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
    sync::{mpsc, Notify},
    time::{timeout, Instant},
};

pub const NOTE_TIMEOUT: Duration = Duration::from_secs(10);
/// Enough for the list of devices with all kept messages.
pub const MAX_NOTE: usize = 8 << 20;
/// What a device that this one does not know may say. Its questions are short.
pub const MAX_FROM_STRANGER: usize = 64 << 10;
pub const TOO_LONG: &str = "note too long";

pub async fn send<T: Serialize>(s: &mut SendStream, note: &T) -> Result<()> {
    let mut b = vec![0u8; 4];
    serde_json::to_writer(&mut b, note)?;
    let len = b.len() - 4;
    if len > MAX_NOTE {
        bail!(TOO_LONG);
    }
    b[..4].copy_from_slice(&(len as u32).to_be_bytes());
    s.write_all(&b).await?;
    Ok(())
}

pub async fn receive<T: DeserializeOwned>(r: &mut RecvStream, max: usize) -> Result<T> {
    timeout(NOTE_TIMEOUT, async {
        let mut n = [0; 4];
        r.read_exact(&mut n).await?;
        let n = u32::from_be_bytes(n) as usize;
        if n > max {
            bail!(TOO_LONG);
        }
        // The length is only a claim. Memory is taken for what really arrives.
        let mut b = Vec::with_capacity(n.min(CHUNK));
        (&mut *r).take(n as u64).read_to_end(&mut b).await?;
        if b.len() != n {
            bail!("note cut off");
        }
        Ok(serde_json::from_slice(&b)?)
    })
    .await
    .context("no note")?
}

/// Whether the two devices talk to each other directly, and how long a packet takes there and back.
pub fn way(c: &Connection) -> (bool, u32) {
    let paths = c.paths();
    let best = paths.iter().find(|p| p.is_selected()).or_else(|| paths.iter().next());
    best.map_or((false, 0), |p| (p.is_ip(), p.rtt().as_millis() as u32))
}

const CHUNK: usize = 32 << 10;
const ACK: u32 = 1 << 31;
/// The shared relay is slow. More than this on the way would only make every click late.
const ROOM_RELAYED: u64 = 48 << 10;
const ROOM_DIRECT: (u64, u64) = (512 << 10, 6 << 20);
/// Both sides say all the time that they are there. When that stops, the stream stands still, even if
/// other packets pass, and only a new one helps. The app connects again by itself.
const BEAT: Duration = Duration::from_millis(if cfg!(test) { 500 } else { 4_000 });
const SILENT: Duration = Duration::from_secs(if cfg!(test) { 8 } else { 14 });
/// No device sends more than that before the app on the other side took it.
const MOST_WAITING: u64 = 8 << 20;

/// How much may be on the way that the app on the other side did not take yet.
pub(crate) fn room(c: &Connection) -> u64 {
    match way(c) {
        (false, _) => ROOM_RELAYED,
        // 100 MB per second for the time that a packet takes there and back.
        (true, ms) => (100_000 * (ms as u64 + 1)).clamp(ROOM_DIRECT.0, ROOM_DIRECT.1),
    }
}

/// Carries a connection of the app. Both sides say how much they passed on, so what one side writes
/// too much waits in the app, which then sends smaller pictures, and not in a long queue on the way.
pub async fn pipe(c: &Connection, mut s: SendStream, mut r: RecvStream, tcp: TcpStream) -> Result<()> {
    tcp.set_nodelay(true).ok();
    let (mut from_app, mut to_app) = tcp.into_split();
    let (passed_on, mut acks) = mpsc::unbounded_channel::<u32>();
    let (sent, taken, more) = (AtomicU64::new(0), AtomicU64::new(0), Notify::new());

    // Reading never waits for the app. An app that is busy with writing does not read, and what it
    // waits for is said behind the bytes that it did not read yet.
    // Reuse a bounded pool of read buffers (no batching, immediate forwarding) to avoid per-chunk
    // heap churn during high-FPS screen sharing and LAN transfers.
    const MAX_POOL: usize = 32;
    let (queue, mut waiting) = mpsc::unbounded_channel::<Vec<u8>>();
    let (pool_tx, mut pool_rx) = mpsc::unbounded_channel::<Vec<u8>>();
    let pooled = AtomicUsize::new(0);
    let held = AtomicU64::new(0);
    // Older versions do not say that they are there, so silence means nothing until the first time.
    let (start, heard, beats) = (Instant::now(), AtomicU64::new(0), AtomicBool::new(false));
    let read = {
        let (taken, more, held, heard, beats, pooled) = (&taken, &more, &held, &heard, &beats, &pooled);
        async move {
            loop {
                let mut head = [0; 4];
                r.read_exact(&mut head).await?;
                heard.store(start.elapsed().as_millis() as u64, SeqCst);
                let head = u32::from_be_bytes(head);
                if head == ACK {
                    beats.store(true, SeqCst);
                }
                if head & ACK != 0 {
                    taken.fetch_add((head & !ACK) as u64, SeqCst);
                    more.notify_one();
                    continue;
                }
                let mut left = head as usize;
                if left > CHUNK || held.fetch_add(head as u64, SeqCst) > MOST_WAITING {
                    bail!("too much");
                }
                while left > 0 {
                    let mut b = match pool_rx.try_recv() {
                        Ok(buf) => {
                            pooled.fetch_sub(1, SeqCst);
                            buf
                        }
                        Err(_) => Vec::with_capacity(CHUNK),
                    };
                    b.resize(left, 0);
                    let Some(n) = r.read(&mut b).await? else { bail!("cut off") };
                    b.truncate(n);
                    left -= n;
                    queue.send(b).ok();
                }
            }
            #[allow(unreachable_code)]
            anyhow::Ok(())
        }
    };
    let pass_on = async {
        while let Some(mut b) = waiting.recv().await {
            let n = b.len();
            to_app.write_all(&b).await?;
            held.fetch_sub(n as u64, SeqCst);
            passed_on.send(n as u32).ok();
            if b.capacity() >= CHUNK && pooled.fetch_add(1, SeqCst) < MAX_POOL {
                b.clear();
                pool_tx.send(b).ok();
            } else if b.capacity() >= CHUNK {
                pooled.fetch_sub(1, SeqCst);
            }
        }
        anyhow::Ok(())
    };
    let incoming = async {
        tokio::pin!(pass_on);
        let end = tokio::select! {
            end = read => end,
            gone = &mut pass_on => return gone,
        };
        // The other side is done. The app still gets what came until then.
        timeout(Duration::from_secs(3), pass_on).await.ok();
        end
    };
    let silence = async {
        loop {
            tokio::time::sleep(SILENT / 14).await;
            let quiet = start.elapsed().saturating_sub(Duration::from_millis(heard.load(SeqCst)));
            if beats.load(SeqCst) && quiet > SILENT {
                bail!("nothing came for {quiet:?}");
            }
        }
        #[allow(unreachable_code)]
        anyhow::Ok(())
    };
    let outgoing = async {
        let mut b = vec![0; 4 + CHUNK];
        let mut beat = tokio::time::interval(BEAT);
        beat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut cached_room = room(c);
        let mut room_at = Instant::now();
        loop {
            if room_at.elapsed() >= Duration::from_millis(200) {
                cached_room = room(c);
                room_at = Instant::now();
            }
            let on_the_way = sent.load(SeqCst).saturating_sub(taken.load(SeqCst));
            let mut free = cached_room.saturating_sub(on_the_way).min(CHUNK as u64) as usize;
            if free == 0 {
                cached_room = room(c);
                room_at = Instant::now();
                free = cached_room.saturating_sub(on_the_way).min(CHUNK as u64) as usize;
            }
            tokio::select! {
                biased;
                n = acks.recv() => {
                    let Some(mut n) = n else { return Ok(()) };
                    while let Ok(m) = acks.try_recv() {
                        n += m;
                    }
                    s.write_all(&(ACK | n).to_be_bytes()).await?;
                }
                _ = beat.tick() => s.write_all(&ACK.to_be_bytes()).await?,
                n = from_app.read(&mut b[4..4 + free]), if free > 0 => {
                    let n = n?;
                    if n == 0 {
                        s.finish().ok();
                        // What was sent last still has to arrive.
                        timeout(Duration::from_secs(3), s.stopped()).await.ok();
                        return anyhow::Ok(());
                    }
                    b[..4].copy_from_slice(&(n as u32).to_be_bytes());
                    s.write_all(&b[..4 + n]).await?;
                    sent.fetch_add(n as u64, SeqCst);
                }
                _ = more.notified(), if free == 0 => {}
                // A direct way that was found in the meantime has more room.
                _ = tokio::time::sleep(Duration::from_millis(100)), if free == 0 => {}
            }
        }
    };
    tokio::select! {
        done = incoming => done,
        done = outgoing => done,
        dead = silence => dead,
    }
}

/// One line of JSON from another part of the app on this device.
pub async fn read_line(tcp: &mut TcpStream) -> Result<serde_json::Value> {
    timeout(Duration::from_secs(5), async {
        let mut line = Vec::new();
        loop {
            match tcp.read_u8().await? {
                b'\n' => return Ok(serde_json::from_slice(&line)?),
                b => line.push(b),
            }
            if line.len() > 2048 {
                bail!("line too long");
            }
        }
    })
    .await
    .context("no line")?
}

pub async fn write_line(tcp: &mut TcpStream, v: &serde_json::Value) -> Result<()> {
    Ok(tcp.write_all(format!("{v}\n").as_bytes()).await?)
}
