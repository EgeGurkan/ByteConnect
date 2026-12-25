//! A plain desktop for as long as somebody is connected who asked for it. There is less to send then, and
//! nothing moves behind the windows.
use crate::platform::WallPaperRemover;
use hbb_common::{config, config::Config, log};
use std::{collections::HashSet, sync::Mutex};

lazy_static::lazy_static! {
    static ref WANTED: Mutex<HashSet<i32>> = Default::default();
    static ref REMOVER: Mutex<Option<WallPaperRemover>> = Default::default();
}

/// This computer wants it for everybody who connects.
pub fn always() -> bool {
    config::option2bool("allow-remove-wallpaper", &Config::get_option("allow-remove-wallpaper"))
}

/// A connection asks for it, or does not any more.
pub fn want(conn: i32, on: bool) {
    let changed = {
        let mut wanted = WANTED.lock().unwrap();
        if on { wanted.insert(conn) } else { wanted.remove(&conn) }
    };
    if changed {
        // Windows tells every window about it, and the slowest one decides how long that takes.
        std::thread::spawn(settle);
    }
}

fn settle() {
    // One after the other, each with what is wanted by then.
    let mut remover = REMOVER.lock().unwrap();
    let wanted = !WANTED.lock().unwrap().is_empty();
    if !wanted {
        *remover = None;
    } else if remover.is_none() {
        match WallPaperRemover::new() {
            Ok(r) => *remover = Some(r),
            Err(e) => log::info!("wallpaper stays: {e}"),
        }
    }
}

/// The program ends. No output from here on.
pub fn give_back() {
    if let Ok(mut r) = REMOVER.try_lock() {
        *r = None;
    }
}
