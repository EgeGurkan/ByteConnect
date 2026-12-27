//! The clipboard between this device and the remote one: text, and files that go piece by piece.
//! Whether any of it works is up to the remote computer too: many companies turn it off there.
use crate::session::Tell;
use ironrdp_client::rdp::RdpInputSender;
use ironrdp_cliprdr::{
    backend::{ClipboardMessage, CliprdrBackend, CliprdrBackendFactory},
    is_windows_device_name,
    pdu::{
        ClipboardFormat, ClipboardFormatId, ClipboardFormatName, ClipboardGeneralCapabilityFlags as Flags, FileContentsFlags,
        FileContentsRequest, FileContentsResponse, FileDescriptor, FormatDataRequest, FormatDataResponse, LockDataId,
        OwnedFormatDataResponse,
    },
};
use serde_json::json;
use std::{
    fs::File,
    io::{Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

/// Longer texts stay where they are.
const MAX_TEXT: usize = 8 << 20;
/// How much of a file one question asks for.
const PIECE: u32 = 256 << 10;
/// More than this nobody gets with one question, whatever it asks for.
const MOST_AT_ONCE: u32 = 8 << 20;
const MOST_FILES: usize = 2000;

struct Fetch {
    stream: u32,
    clip: Option<u32>,
    left: Vec<(i32, FileDescriptor)>,
    file: i32,
    size: u64,
    at: u64,
    part: PathBuf,
    target: PathBuf,
    out: Option<File>,
    dir: PathBuf,
    done: u64,
    total: u64,
    saved: Vec<String>,
}

#[derive(Default)]
struct State {
    sender: Option<RdpInputSender>,
    ready: bool,
    text: Option<String>,
    files: Vec<PathBuf>,
    /// What the remote side has: the files, and the lock that keeps them there.
    theirs: Vec<FileDescriptor>,
    lock: Option<u32>,
    asked_text: bool,
    fetch: Option<Fetch>,
    streams: u32,
}

/// Shared between the session and the app.
#[derive(Clone)]
pub struct Clip {
    pub text: bool,
    pub files: bool,
    state: Arc<Mutex<State>>,
    tell: Tell,
}

impl std::fmt::Debug for Clip {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Clip")
    }
}

/// A name that stays inside of the folder and that every system takes.
pub fn safe_name(name: &str) -> String {
    let last = name.rsplit(['\\', '/']).next().unwrap_or_default();
    let clean: String = last.chars().map(|c| if c.is_control() || r#"<>:"|?*"#.contains(c) { '_' } else { c }).take(180).collect();
    let clean = clean.trim().trim_end_matches(['.', ' ']).to_owned();
    if clean.is_empty() {
        return "dosya".into();
    }
    if is_windows_device_name(&clean) { format!("_{clean}") } else { clean }
}

/// Where a file goes that comes with a folder of its own.
fn place(dir: &Path, f: &FileDescriptor) -> PathBuf {
    let mut at = dir.to_path_buf();
    for part in f.relative_path.as_deref().unwrap_or_default().split(['\\', '/']).filter(|p| !p.is_empty()).take(20) {
        at.push(safe_name(part));
    }
    at.join(safe_name(&f.name))
}

/// The name while a file is on its way.
fn part_of(path: &Path) -> PathBuf {
    path.with_file_name(format!("{}.part", path.file_name().unwrap_or_default().to_string_lossy()))
}

/// Never writes over a file that is there, also not on the way.
fn free(path: &Path) -> PathBuf {
    let taken = |p: &Path| p.exists() || part_of(p).exists();
    if !taken(path) {
        return path.to_path_buf();
    }
    let stem = path.file_stem().unwrap_or_default().to_string_lossy().into_owned();
    let ending = path.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
    (2..).map(|i| path.with_file_name(format!("{stem} ({i}){ending}"))).find(|p| !taken(p)).expect("endless")
}

fn is_dir(f: &FileDescriptor) -> bool {
    f.attributes.map_or(false, |a| a.bits() & 0x10 != 0)
}

impl Clip {
    pub fn new(text: bool, files: bool, tell: Tell) -> Self {
        Self { text, files, state: Default::default(), tell }
    }

    pub fn connect(&self, sender: RdpInputSender) {
        self.state.lock().unwrap().sender = Some(sender);
    }

    fn send(&self, m: ClipboardMessage) {
        let sender = self.state.lock().unwrap().sender.clone();
        if let Some(s) = sender {
            s.send_clipboard(m).ok();
        }
    }

    /// Tells the other side what there is. It asks for the content when somebody pastes.
    fn offer(&self) {
        let (ready, text, files) = {
            let s = self.state.lock().unwrap();
            (s.ready, s.text.is_some(), s.files.clone())
        };
        if !ready {
            return;
        }
        if self.files && !files.is_empty() {
            let all = files.iter().filter_map(|p| Some(FileDescriptor::new(p.file_name()?.to_string_lossy()).with_file_size(p.metadata().ok()?.len())));
            self.send(ClipboardMessage::SendInitiateFileCopy(all.collect()));
        } else {
            let formats = if self.text && text { vec![ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)] } else { vec![] };
            self.send(ClipboardMessage::SendInitiateCopy(formats));
        }
    }

    /// The user copied a text on this device.
    pub fn put_text(&self, text: String) -> bool {
        if !self.text || text.len() > MAX_TEXT {
            return false;
        }
        {
            let mut s = self.state.lock().unwrap();
            if s.text.as_ref() == Some(&text) && s.files.is_empty() {
                return true;
            }
            (s.text, s.files) = (Some(text), vec![]);
        }
        self.offer();
        true
    }

    /// The user chose files on this device. They can be pasted on the other one.
    pub fn put_files(&self, files: Vec<PathBuf>) -> bool {
        let files: Vec<_> = files.into_iter().filter(|f| f.is_file()).take(MOST_FILES).collect();
        if !self.files || files.is_empty() {
            return false;
        }
        self.state.lock().unwrap().files = files;
        self.offer();
        true
    }

    /// Brings the files that were copied on the other device into a folder of this one.
    pub fn fetch(&self, dir: PathBuf) -> bool {
        {
            let mut s = self.state.lock().unwrap();
            if !self.files || s.theirs.is_empty() || s.fetch.is_some() {
                return false;
            }
            let mut left: Vec<_> = s.theirs.iter().cloned().enumerate().map(|(i, f)| (i as i32, f)).filter(|(_, f)| !is_dir(f)).collect();
            left.reverse();
            let total = left.iter().map(|(_, f)| f.file_size.unwrap_or(0)).fold(0, u64::saturating_add);
            let clip = s.lock;
            s.fetch = Some(Fetch { stream: 0, clip, left, file: 0, size: 0, at: 0, part: PathBuf::new(), target: PathBuf::new(), out: None, dir, done: 0, total, saved: vec![] });
        }
        self.next_file();
        true
    }

    pub fn stop_fetch(&self) {
        let old = self.state.lock().unwrap().fetch.take();
        if let Some(f) = old {
            drop(f.out);
            std::fs::remove_file(f.part).ok();
        }
    }

    fn fail(&self, why: &str) {
        self.stop_fetch();
        (self.tell)(json!({ "e": "files-failed", "why": why }));
    }

    fn next_file(&self) {
        let mut done = None;
        let mut failed = None;
        {
            let mut s = self.state.lock().unwrap();
            let Some(f) = s.fetch.as_mut() else { return };
            match f.left.pop() {
                None => done = s.fetch.take().map(|f| f.saved),
                Some((i, d)) => {
                    let target = free(&place(&f.dir, &d));
                    let part = part_of(&target);
                    let made = target.parent().map_or(Ok(()), std::fs::create_dir_all).and_then(|_| File::create_new(&part));
                    match made {
                        Ok(out) => (f.file, f.size, f.at, f.part, f.target, f.out) = (i, d.file_size.unwrap_or(0), 0, part, target, Some(out)),
                        Err(e) => failed = Some(e.to_string()),
                    }
                }
            }
        }
        if let Some(e) = failed {
            return self.fail(&e);
        }
        match done {
            Some(saved) => (self.tell)(json!({ "e": "files-saved", "paths": saved })),
            None => self.next_piece(),
        }
    }

    fn next_piece(&self) {
        let mut finished = None;
        let mut ask = None;
        {
            let mut s = self.state.lock().unwrap();
            s.streams = s.streams.wrapping_add(1).max(1);
            let stream = s.streams;
            let Some(f) = s.fetch.as_mut() else { return };
            if f.at >= f.size {
                f.out = None;
                finished = Some(std::fs::rename(&f.part, &f.target).map(|_| f.saved.push(f.target.to_string_lossy().into_owned())));
            } else {
                f.stream = stream;
                let requested_size = (f.size - f.at).min(PIECE as u64) as u32;
                ask = Some(FileContentsRequest { stream_id: stream, index: f.file, flags: FileContentsFlags::RANGE, position: f.at, requested_size, data_id: f.clip });
            }
        }
        match (finished, ask) {
            (Some(Ok(())), _) => self.next_file(),
            (Some(Err(e)), _) => self.fail(&e.to_string()),
            (_, Some(ask)) => self.send(ClipboardMessage::SendFileContentsRequest(ask)),
            _ => {}
        }
    }

    fn piece(&self, stream: u32, data: Option<&[u8]>) {
        let news = {
            let mut s = self.state.lock().unwrap();
            let Some(f) = s.fetch.as_mut().filter(|f| f.stream == stream) else { return };
            // More than was asked for is not what this side wanted.
            let room = (f.size - f.at).min(PIECE as u64) as usize;
            match data.filter(|d| !d.is_empty() && d.len() <= room) {
                None => Err("refused".to_owned()),
                Some(d) => f.out.as_mut().map_or(Err("closed".into()), |o| o.write_all(d).map_err(|e| e.to_string())).map(|_| {
                    f.at += d.len() as u64;
                    f.done += d.len() as u64;
                    json!({ "e": "files-progress", "done": f.done, "total": f.total })
                }),
            }
        };
        match news {
            Ok(v) => {
                (self.tell)(v);
                self.next_piece();
            }
            Err(e) => self.fail(&e),
        }
    }

    fn serve(&self, r: &FileContentsRequest) -> FileContentsResponse<'static> {
        let path = if self.files { self.state.lock().unwrap().files.get(r.index.max(0) as usize).cloned() } else { None };
        let read = || -> Option<FileContentsResponse<'static>> {
            let path = path?;
            if r.flags.contains(FileContentsFlags::SIZE) {
                return Some(FileContentsResponse::new_size_response(r.stream_id, path.metadata().ok()?.len()));
            }
            let mut f = File::open(path).ok()?;
            f.seek(SeekFrom::Start(r.position)).ok()?;
            let mut b = vec![];
            f.take(r.requested_size.min(MOST_AT_ONCE) as u64).read_to_end(&mut b).ok()?;
            Some(FileContentsResponse::new_data_response(r.stream_id, b))
        };
        read().unwrap_or_else(|| FileContentsResponse::new_error(r.stream_id))
    }
}

ironrdp_core::impl_as_any!(Backend);

#[derive(Debug)]
pub struct Backend(Clip);

impl CliprdrBackendFactory for Clip {
    fn build_cliprdr_backend(&self) -> Box<dyn CliprdrBackend> {
        // The connection is new, so nothing of the old one counts.
        let mut s = self.state.lock().unwrap();
        (s.ready, s.lock, s.asked_text) = (false, None, false);
        s.theirs.clear();
        drop(s);
        Box::new(Backend(self.clone()))
    }
}

impl CliprdrBackend for Backend {
    fn max_message_size(&self) -> Option<usize> {
        Some(4 * MAX_TEXT)
    }

    fn temporary_directory(&self) -> &str {
        "."
    }

    fn client_capabilities(&self) -> Flags {
        let all = Flags::USE_LONG_FORMAT_NAMES;
        if self.0.files {
            all | Flags::STREAM_FILECLIP_ENABLED | Flags::FILECLIP_NO_FILE_PATHS | Flags::CAN_LOCK_CLIPDATA | Flags::HUGE_FILE_SUPPORT_ENABLED
        } else {
            all
        }
    }

    fn on_ready(&mut self) {
        self.0.state.lock().unwrap().ready = true;
        self.0.offer();
    }

    /// The start needs a list, also an empty one.
    fn on_request_format_list(&mut self) {
        let text = self.0.text && self.0.state.lock().unwrap().text.is_some();
        self.0.send(ClipboardMessage::SendInitiateCopy(if text { vec![ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)] } else { vec![] }));
    }

    fn on_process_negotiated_capabilities(&mut self, _: Flags) {}

    fn on_remote_copy(&mut self, formats: &[ClipboardFormat]) {
        let files = formats.iter().find(|f| f.name().map_or(false, |n| *n == ClipboardFormatName::FILE_LIST)).map(|f| f.id());
        let text = formats.iter().any(|f| f.id() == ClipboardFormatId::CF_UNICODETEXT);
        let had = {
            let mut s = self.0.state.lock().unwrap();
            s.asked_text = files.is_none() && text && self.0.text;
            // What was offered from here is not on the remote clipboard any more.
            s.files.clear();
            s.text = None;
            !std::mem::take(&mut s.theirs).is_empty()
        };
        if had {
            (self.0.tell)(json!({ "e": "files", "count": 0, "size": 0, "names": [] }));
        }
        match files {
            Some(id) if self.0.files => self.0.send(ClipboardMessage::SendInitiatePaste(id)),
            None if text && self.0.text => self.0.send(ClipboardMessage::SendInitiatePaste(ClipboardFormatId::CF_UNICODETEXT)),
            _ => {}
        }
    }

    fn on_format_data_request(&mut self, r: FormatDataRequest) {
        let text = if self.0.text && r.format == ClipboardFormatId::CF_UNICODETEXT { self.0.state.lock().unwrap().text.clone() } else { None };
        let answer: OwnedFormatDataResponse = match text {
            // Windows ends its lines with two characters.
            Some(t) => FormatDataResponse::new_unicode_string(&t.replace("\r\n", "\n").replace('\n', "\r\n")),
            None => FormatDataResponse::new_error(),
        };
        self.0.send(ClipboardMessage::SendFormatData(answer));
    }

    fn on_format_data_response(&mut self, r: FormatDataResponse<'_>) {
        let asked = std::mem::take(&mut self.0.state.lock().unwrap().asked_text);
        if !asked || r.is_error() || r.data().len() > 2 * MAX_TEXT {
            return;
        }
        if let Ok(t) = r.to_unicode_string() {
            let t = t.trim_end_matches('\0').replace("\r\n", "\n");
            // It is on both sides now, and does not go back.
            self.0.state.lock().unwrap().text = Some(t.clone());
            (self.0.tell)(json!({ "e": "text", "text": t }));
        }
    }

    fn on_file_contents_request(&mut self, r: FileContentsRequest) {
        let answer = self.0.serve(&r);
        self.0.send(ClipboardMessage::SendFileContentsResponse(answer));
    }

    fn on_file_contents_response(&mut self, r: FileContentsResponse<'_>) {
        self.0.piece(r.stream_id(), (!r.is_error()).then(|| r.data()));
    }

    fn on_lock(&mut self, _: LockDataId) {}

    fn on_unlock(&mut self, _: LockDataId) {}

    fn on_remote_file_list(&mut self, files: &[FileDescriptor], lock: Option<u32>) {
        if !self.0.files || files.len() > MOST_FILES {
            return;
        }
        let real: Vec<_> = files.iter().filter(|f| !is_dir(f)).collect();
        let names: Vec<_> = real.iter().take(3).map(|f| safe_name(&f.name)).collect();
        let size = real.iter().map(|f| f.file_size.unwrap_or(0)).fold(0, u64::saturating_add);
        let count = real.len();
        {
            let mut s = self.0.state.lock().unwrap();
            (s.theirs, s.lock) = (files.to_vec(), lock);
        }
        (self.0.tell)(json!({ "e": "files", "count": count, "size": size, "names": names }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_from_outside_stay_in_the_folder() {
        for (from, to) in [
            (r"..\..\evil.exe", "evil.exe"), ("/etc/passwd", "passwd"), ("a:b?.txt", "a_b_.txt"), ("..", "dosya"), ("", "dosya"), ("x. . ", "x"), ("rapor.pdf", "rapor.pdf"),
        ] {
            assert_eq!(safe_name(from), to);
        }
        assert_ne!(safe_name("CON"), "CON");
        let dir = Path::new("d");
        let f = FileDescriptor::new("a.txt").with_relative_path(r"..\..\x\y");
        let at = place(dir, &f);
        assert!(at.starts_with(dir) && !at.components().any(|c| c.as_os_str() == ".."), "{at:?}");
    }

    #[test]
    fn a_file_that_is_there_stays() {
        let dir = std::env::temp_dir().join(format!("byterdp-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let f = dir.join("a.txt");
        assert_eq!(free(&f), f);
        std::fs::write(&f, "x").unwrap();
        assert_eq!(free(&f), dir.join("a (2).txt"));
        std::fs::write(dir.join("a (2).txt.part"), "x").unwrap();
        assert_eq!(free(&f), dir.join("a (3).txt"));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
