//! The control connection to a Cast receiver: JSON messages in small protobuf envelopes over TLS (CASTV2).
use hbb_common::{anyhow::anyhow, bail, ResultType};
use serde_json::{json, Value};
use std::{
    io::{ErrorKind, Read, Write},
    net::{SocketAddr, TcpStream},
    sync::Arc,
    time::Duration,
};

pub const CONNECTION: &str = "urn:x-cast:com.google.cast.tp.connection";
pub const HEARTBEAT: &str = "urn:x-cast:com.google.cast.tp.heartbeat";
pub const RECEIVER: &str = "urn:x-cast:com.google.cast.receiver";
pub const WEBRTC: &str = "urn:x-cast:com.google.cast.webrtc";
/// The device itself, not an app on it.
pub const PLATFORM: &str = "receiver-0";
pub const ME: &str = "sender-0";
const MOST: usize = 64 * 1024;

pub trait Wire: Read + Write + Send {}
impl<T: Read + Write + Send> Wire for T {}

#[derive(Debug, Clone, PartialEq)]
pub struct Message {
    pub from: String,
    pub to: String,
    pub space: String,
    pub body: Value,
}

fn varint(b: &mut Vec<u8>, mut v: u64) {
    while v >= 0x80 {
        b.push(v as u8 | 0x80);
        v >>= 7;
    }
    b.push(v as u8);
}

fn read_varint(b: &[u8], at: &mut usize) -> Option<u64> {
    let mut v = 0u64;
    for shift in (0..64).step_by(7) {
        let x = *b.get(*at)?;
        *at += 1;
        v |= ((x & 0x7f) as u64) << shift;
        if x < 0x80 {
            return Some(v);
        }
    }
    None
}

impl Message {
    pub fn new(from: &str, to: &str, space: &str, body: Value) -> Self {
        Self { from: from.into(), to: to.into(), space: space.into(), body }
    }

    /// With its length in front.
    pub fn pack(&self) -> Vec<u8> {
        let mut b = vec![0, 0, 0, 0, 0x08, 0];
        for (field, text) in [(2u8, self.from.as_str()), (3, &self.to), (4, &self.space)] {
            b.push(field << 3 | 2);
            varint(&mut b, text.len() as u64);
            b.extend(text.as_bytes());
        }
        // The body is text.
        b.extend([0x28, 0, 0x32]);
        let body = self.body.to_string();
        varint(&mut b, body.len() as u64);
        b.extend(body.as_bytes());
        let n = (b.len() - 4) as u32;
        b[..4].copy_from_slice(&n.to_be_bytes());
        b
    }

    /// Without the length. A message with a body that is not JSON is `None`.
    pub fn unpack(b: &[u8]) -> Option<Self> {
        let mut m = Self::new("", "", "", Value::Null);
        let mut at = 0;
        while at < b.len() {
            let key = read_varint(b, &mut at)?;
            match key & 7 {
                0 => {
                    read_varint(b, &mut at)?;
                }
                2 => {
                    let n = usize::try_from(read_varint(b, &mut at)?).ok()?;
                    let part = b.get(at..at.checked_add(n)?)?;
                    at += n;
                    let text = || String::from_utf8_lossy(part).into_owned();
                    match key >> 3 {
                        2 => m.from = text(),
                        3 => m.to = text(),
                        4 => m.space = text(),
                        6 => m.body = serde_json::from_slice(part).ok()?,
                        _ => {}
                    }
                }
                1 => at += 8,
                5 => at += 4,
                _ => return None,
            }
        }
        m.body.is_object().then_some(m)
    }

    pub fn kind(&self) -> &str {
        self.body["type"].as_str().or_else(|| self.body["responseType"].as_str()).unwrap_or_default()
    }
}

pub struct Talk {
    wire: Box<dyn Wire>,
    half: Vec<u8>,
}

impl Talk {
    /// A receiver has a certificate that only Google can check, and it is a device of this network.
    pub fn open(to: SocketAddr) -> ResultType<Self> {
        let tcp = TcpStream::connect_timeout(&to, Duration::from_secs(5))?;
        tcp.set_nodelay(true).ok();
        tcp.set_read_timeout(Some(Duration::from_secs(6)))?;
        tcp.set_write_timeout(Some(Duration::from_secs(6)))?;
        let name = rustls::pki_types::ServerName::IpAddress(to.ip().into());
        let config = Arc::new(hbb_common::verifier::client_config(true)?);
        let mut tls = rustls::ClientConnection::new(config, name)?;
        let mut t = &tcp;
        while tls.is_handshaking() {
            tls.complete_io(&mut t)?;
        }
        tcp.set_read_timeout(Some(Duration::from_millis(50)))?;
        Ok(Self::over(rustls::StreamOwned::new(tls, tcp)))
    }

    /// `wire` must not wait long when there is nothing to read.
    pub fn over(wire: impl Wire + 'static) -> Self {
        Self { wire: Box::new(wire), half: vec![] }
    }

    pub fn say(&mut self, from: &str, to: &str, space: &str, body: Value) -> ResultType<()> {
        self.wire.write_all(&Message::new(from, to, space, body).pack())?;
        self.wire.flush()?;
        Ok(())
    }

    /// The next message, if one is there. A question whether this side still lives is answered here.
    pub fn hear(&mut self) -> ResultType<Option<Message>> {
        loop {
            if self.half.len() >= 4 {
                let n = u32::from_be_bytes([self.half[0], self.half[1], self.half[2], self.half[3]]) as usize;
                if n > MOST {
                    bail!("not a cast receiver");
                }
                if self.half.len() >= 4 + n {
                    let m = Message::unpack(&self.half[4..4 + n]);
                    self.half.drain(..4 + n);
                    let Some(m) = m else { continue };
                    if m.space == HEARTBEAT && m.kind() == "PING" {
                        self.say(&m.to, &m.from, HEARTBEAT, json!({ "type": "PONG" }))?;
                    }
                    return Ok(Some(m));
                }
            }
            let mut b = [0u8; 4096];
            match self.wire.read(&mut b) {
                Ok(0) => return Err(anyhow!("closed")),
                Ok(n) => self.half.extend(&b[..n]),
                Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted) => return Ok(None),
                Err(e) => return Err(e.into()),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_envelope_comes_out_as_it_went_in() {
        let m = Message::new(ME, PLATFORM, RECEIVER, json!({ "type": "LAUNCH", "text": "x".repeat(300) }));
        let b = m.pack();
        assert_eq!(u32::from_be_bytes([b[0], b[1], b[2], b[3]]) as usize, b.len() - 4);
        assert_eq!(Message::unpack(&b[4..]), Some(m));
        for n in 0..b.len() - 4 {
            let _ = Message::unpack(&b[4..4 + n]);
        }
        assert_eq!(Message::unpack(&[0x32, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f]), None);
    }
}
