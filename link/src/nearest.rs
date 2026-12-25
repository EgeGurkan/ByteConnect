//! Which of the shared relays is the nearest. iroh measures them over a port that some networks block
//! or some relays do not answer, and then takes one on the other side of the world.
use iroh::RelayUrl;
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{lookup_host, TcpStream},
    task::JoinSet,
    time::{timeout, Instant},
};

/// How much longer the others may need for the answer than the first one.
const GRACE: Duration = Duration::from_millis(120);

/// The first words of an encrypted connection. Nothing secret is agreed on, so any kind will do.
#[allow(deprecated)]
fn hello(host: &str) -> Option<Vec<u8>> {
    let c = rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()));
    let c = c.with_safe_default_protocol_versions().ok()?.with_root_certificates(rustls::RootCertStore::empty()).with_no_client_auth();
    let mut c = rustls::ClientConnection::new(Arc::new(c), host.to_owned().try_into().ok()?).ok()?;
    let mut b = vec![];
    c.write_tls(&mut b).ok()?;
    Some(b)
}

/// The time until the relay itself says something. An ad blocker on the phone takes every connection
/// at once, wherever it leads, so that alone would say nothing.
async fn time_to(relay: &RelayUrl) -> Option<Duration> {
    let host = relay.host_str()?.trim_end_matches('.').trim_matches(['[', ']']).to_owned();
    let hello = if relay.scheme() == "https" { hello(&host)? } else { b"GET /ping HTTP/1.0\r\n\r\n".to_vec() };
    // The time for the name says nothing about the way.
    let addr = lookup_host((host, relay.port_or_known_default()?)).await.ok()?.min_by_key(|a| a.is_ipv6())?;
    let start = Instant::now();
    let mut tcp = TcpStream::connect(addr).await.ok()?;
    tcp.write_all(&hello).await.ok()?;
    tcp.read_u8().await.ok()?;
    Some(start.elapsed())
}

/// The relay that answers first, or nothing while there is no internet.
pub async fn find(relays: Vec<RelayUrl>, patience: Duration) -> Option<RelayUrl> {
    let mut asked = JoinSet::new();
    for r in relays {
        asked.spawn(async move { Some((time_to(&r).await?, r)) });
    }
    let mut best: Option<(Duration, RelayUrl)> = None;
    let mut end = Instant::now() + patience;
    while let Ok(Some(done)) = timeout(end.saturating_duration_since(Instant::now()), asked.join_next()).await {
        let Ok(Some(one)) = done else { continue };
        if best.is_none() {
            end = end.min(Instant::now() + GRACE);
        }
        if best.as_ref().map_or(true, |b| one.0 < b.0) {
            best = Some(one);
        }
    }
    best.map(|b| b.1)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[tokio::test]
    async fn a_relay_that_does_not_answer_is_not_the_nearest() {
        let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let here: RelayUrl = format!("https://127.0.0.1:{}", l.local_addr().unwrap().port()).parse().unwrap();
        tokio::spawn(async move {
            while let Ok((mut t, _)) = l.accept().await {
                let mut b = [0; 4096];
                let n = t.read(&mut b).await.unwrap();
                // A TLS record.
                assert!(n > 60 && b[0] == 22);
                t.write_all(&[22]).await.unwrap();
            }
        });
        // This one takes the connection and keeps quiet, like an ad blocker in front of a relay that is off.
        let quiet = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let silent: RelayUrl = format!("https://127.0.0.1:{}", quiet.local_addr().unwrap().port()).parse().unwrap();
        // Nobody listens on the first one, and the second one is nowhere.
        let away: RelayUrl = "https://127.0.0.1:1".parse().unwrap();
        let wrong: RelayUrl = "https://192.0.2.1:9".parse().unwrap();
        let start = Instant::now();
        assert_eq!(find(vec![away.clone(), wrong, silent, here.clone()], Duration::from_secs(5)).await, Some(here));
        assert!(start.elapsed() < Duration::from_millis(1900));
        assert_eq!(find(vec![away], Duration::from_millis(3000)).await, None);
        assert_eq!(find(vec![], Duration::from_secs(5)).await, None);
    }
}
