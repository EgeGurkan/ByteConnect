//! `ByteConnectLan` runs the room network for the app and for the server. The settings come as
//! lines of JSON and never on the command line, where every program could read them. It ends, and
//! takes the network down, when the program that started it ends.
#![cfg_attr(windows, windows_subsystem = "windows")]
use bytelan::{runtime, set, status, stop, Rooms};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};

#[cfg(windows)]
static HAD_ADAPTER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

async fn serve(input: impl AsyncRead + Unpin, mut output: impl AsyncWrite + Unpin) -> anyhow::Result<()> {
    let mut lines = BufReader::new(input).lines();
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    let mut started = false;
    #[cfg(windows)]
    let mut adapter = false;
    loop {
        tokio::select! {
            l = lines.next_line() => match l {
                // The rooms of this device. Another line comes when that changes, or when a room got a new
                // secret. The program goes on, because Windows would ask the user again for a new one.
                Ok(Some(l)) => {
                    let new: Rooms = serde_json::from_str(&l)?;
                    #[cfg(windows)]
                    {
                        adapter = new.rooms.iter().any(|r| r.has_adapter());
                        HAD_ADAPTER.fetch_or(adapter, std::sync::atomic::Ordering::SeqCst);
                    }
                    tokio::task::spawn_blocking(move || set(&new.rooms)).await?;
                    started = true;
                }
                // The end of the input is the end of the owner.
                _ => return Ok(()),
            },
            _ = tick.tick(), if started => {
                let s = tokio::task::spawn_blocking(status).await?;
                #[cfg(windows)]
                {
                    let open = s.running && adapter;
                    if open {
                        bytelan::prefer_adapter();
                    }
                    bytelan::multi::keep(if open { bytelan::addresses() } else { vec![] });
                    if open || !adapter {
                        // Takes a second, and the state of the rooms must not wait for it.
                        tokio::task::spawn_blocking(move || bytelan::share(open));
                    }
                }
                output.write_all(format!("{}\n", serde_json::to_string(&s)?).as_bytes()).await?;
                output.flush().await?;
            }
        }
    }
}

#[cfg(windows)]
async fn over_pipe(name: &str) -> anyhow::Result<()> {
    let pipe = tokio::net::windows::named_pipe::ClientOptions::new().open(format!(r"\\.\pipe\{name}"))?;
    let (r, w) = tokio::io::split(pipe);
    serve(r, w).await
}

#[cfg(not(windows))]
async fn over_pipe(_: &str) -> anyhow::Result<()> {
    Err(anyhow::anyhow!("Windows only"))
}

fn main() {
    #[cfg(windows)]
    std::thread::spawn(bytelan::ensure_firewall);
    let args: Vec<String> = std::env::args().skip(1).collect();
    let done = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => runtime().block_on(serve(tokio::io::stdin(), tokio::io::stdout())),
        ["--pipe", name] => runtime().block_on(over_pipe(name)),
        _ => Err(anyhow::anyhow!("ByteConnectLan [--pipe NAME]")),
    };
    if std::env::var_os("BYTECONNECT_LAN_DEBUG").is_some() {
        eprintln!("{}", bytelan::events().join("\n"));
    }
    // The input may still be blocked in a thread, so do not wait for the runtime.
    stop();
    #[cfg(windows)]
    if HAD_ADAPTER.load(std::sync::atomic::Ordering::SeqCst) || bytelan::is_shared() {
        bytelan::close_firewall();
        bytelan::share(false);
    }
    if let Err(e) = &done {
        eprintln!("{e:#}");
    }
    std::process::exit(done.is_err() as i32);
}