//! The directory is authoritative. The WAL database is disposable and never
//! placed inside the folder being indexed. Read connections don't wait for scans.
use crate::markdown;
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{self, Read},
    path::{Component, Path, PathBuf},
    sync::{
        Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc::{self, SyncSender},
    },
    thread,
    time::{Duration, SystemTime},
};

pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
const TEXT_LIMIT: u64 = 4 * 1024 * 1024;
const BATCH: usize = 256;

#[derive(Default, Serialize, Debug)]
pub struct Progress {
    pub busy: bool,
    pub visited: usize,
    pub indexed: usize,
    pub failed: usize,
    pub deferred: usize,
    pub total: usize,
}

#[derive(Default)]
struct Counters {
    busy: AtomicBool,
    visited: AtomicUsize,
    indexed: AtomicUsize,
    failed: AtomicUsize,
    deferred: AtomicUsize,
    total: AtomicUsize,
}

pub struct Vault {
    root: PathBuf,
    db: PathBuf,
    writer: Mutex<Connection>,
    counters: Counters,
    cancel: AtomicBool,
}

#[derive(Serialize, Debug, Default)]
pub struct Entry {
    pub path: String,
    pub directory: bool,
    pub snippet: String,
    pub target: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time: Option<i64>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum SearchScope {
    All,
    Names,
    Contents,
    Sidebar,
    QuickOpen,
}

#[derive(Clone, Copy, Debug, Default, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SortKey {
    #[default]
    Name,
    Type,
    Modified,
    Created,
}

#[derive(Clone, Copy, Debug, Default, Deserialize)]
#[serde(default)]
pub struct TreeOrder {
    pub key: SortKey,
    pub descending: bool,
}

#[derive(Clone, Copy, Eq, PartialEq, Debug)]
struct Stamp {
    changed: i64,
    size: u64,
    offline: bool,
}

#[derive(Default, Serialize)]
pub struct Candidates {
    paths: Vec<String>,
    next: Option<String>,
    deferred: usize,
    oversized: usize,
}

struct ReadJob {
    item: fs::DirEntry,
    path: String,
    previous: Option<Stamp>,
}

struct Record {
    path: String,
    stamp: Stamp,
    body: String,
    catalog: markdown::Catalog,
}

fn stamp(m: &fs::Metadata) -> Stamp {
    // File Provider placeholders must remain searchable by name without
    // downloading the contents of an entire cloud folder during a scan.
    #[cfg(any(target_os = "macos", target_os = "ios"))]
    let offline = {
        #[cfg(target_os = "ios")]
        use std::os::ios::fs::MetadataExt;
        #[cfg(target_os = "macos")]
        use std::os::macos::fs::MetadataExt;
        const SF_DATALESS: u32 = 0x40000000;
        m.st_flags() & SF_DATALESS != 0
    };
    #[cfg(not(any(target_os = "macos", target_os = "ios")))]
    let offline = false;
    let changed = m
        .modified()
        .ok()
        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos() as i64)
        .unwrap_or_default();
    Stamp {
        changed,
        size: m.len(),
        offline,
    }
}

pub fn is_markdown(path: &Path) -> bool {
    matches!(
        extension(path).as_str(),
        "md" | "mdx" | "markdown" | "mdown" | "mkd" | "markdn"
    )
}

fn extension(path: &Path) -> String {
    path.extension()
        .and_then(|p| p.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase()
}

fn skip_body(path: &Path) -> bool {
    matches!(
        extension(path).as_str(),
        "png"
            | "jpg"
            | "jpeg"
            | "webp"
            | "tif"
            | "tiff"
            | "heic"
            | "heif"
            | "gif"
            | "avif"
            | "ico"
            | "icns"
            | "bmp"
            | "psd"
            | "raw"
            | "dng"
            | "exr"
            | "mp4"
            | "mpg"
            | "mkv"
            | "mov"
            | "avi"
            | "webm"
            | "m4v"
            | "mp3"
            | "m4a"
            | "wav"
            | "aif"
            | "aiff"
            | "aac"
            | "alac"
            | "flac"
            | "ogg"
            | "caf"
            | "obj"
            | "stl"
            | "usdz"
            | "glb"
            | "ply"
            | "fbx"
            | "blend"
            | "pdf"
            | "epub"
            | "zip"
            | "gz"
            | "xz"
            | "7z"
            | "rar"
            | "tar"
            | "dmg"
            | "pkg"
            | "doc"
            | "docx"
            | "ppt"
            | "pptx"
            | "xls"
            | "xlsx"
            | "pages"
            | "numbers"
            | "key"
            | "rtfd"
            | "sqlite"
            | "db"
            | "sqlite3"
            | "o"
            | "a"
            | "dylib"
            | "ttf"
            | "otf"
            | "woff"
            | "woff2"
            | "class"
            | "bin"
    )
}

fn read_content(path: &Path, info: Stamp) -> io::Result<String> {
    if info.offline || info.size == 0 || skip_body(path) {
        return Ok(String::new());
    }
    let mut bytes = Vec::with_capacity(info.size.min(TEXT_LIMIT) as usize);
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    options
        .open(path)?
        .take(TEXT_LIMIT)
        .read_to_end(&mut bytes)?;
    if bytes.starts_with(&[255, 254, 0, 0]) || bytes.starts_with(&[0, 0, 254, 255]) {
        let little = bytes[0] == 255;
        let content: Option<String> = bytes[4..]
            .as_chunks::<4>()
            .0
            .iter()
            .map(|&part| {
                let value = if little {
                    u32::from_le_bytes(part)
                } else {
                    u32::from_be_bytes(part)
                };
                char::from_u32(value).filter(|&c| c != '\0')
            })
            .collect();
        return Ok(content.unwrap_or_default());
    }
    if bytes.starts_with(&[255, 254]) || bytes.starts_with(&[254, 255]) {
        let little = bytes[0] == 255;
        let units: Vec<_> = bytes[2..]
            .as_chunks::<2>()
            .0
            .iter()
            .map(|p| {
                if little {
                    u16::from_le_bytes([p[0], p[1]])
                } else {
                    u16::from_be_bytes([p[0], p[1]])
                }
            })
            .collect();
        return Ok(String::from_utf16_lossy(&units));
    }
    if bytes.contains(&0) {
        return Ok(String::new());
    }
    if bytes.starts_with(&[239, 187, 191]) {
        bytes.drain(..3);
    }
    if let Err(e) = std::str::from_utf8(&bytes) {
        if e.error_len().is_some() {
            return Ok(String::new());
        }
        bytes.truncate(e.valid_up_to());
    }
    Ok(String::from_utf8(bytes).unwrap_or_default())
}

fn hidden(name: &str) -> bool {
    name.starts_with('.') || name == "node_modules" || name == "__pycache__"
}

fn stem(path: &str) -> String {
    Path::new(path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(path)
        .to_lowercase()
}

pub fn decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(text.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let (Some(a), Some(b)) = (
                (bytes[i + 1] as char).to_digit(16),
                (bytes[i + 2] as char).to_digit(16),
            )
        {
            out.push((a * 16 + b) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| text.to_owned())
}

fn link_path(s: &str) -> String {
    decode(s.split('#').next().unwrap_or_default().trim())
}

fn connect(path: &Path) -> Result<Connection> {
    let c = Connection::open(path)?;
    c.busy_timeout(Duration::from_secs(4))?;
    c.execute_batch(
        "PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY;",
    )?;
    Ok(c)
}

impl Vault {
    pub fn new(folder: &Path, db: &Path) -> Result<Self> {
        let root = fs::canonicalize(folder)?;
        if !root.is_dir() {
            return Err("Choose an existing folder".into());
        }
        fs::read_dir(&root)?;
        if let Some(parent) = db.parent() {
            fs::create_dir_all(parent)?;
        }
        let c = connect(db)?;
        c.execute_batch("PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS files (
                id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, folded TEXT NOT NULL,
                stem TEXT NOT NULL, changed INTEGER NOT NULL, size INTEGER NOT NULL, offline INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS files_by_stem ON files(stem);
            CREATE INDEX IF NOT EXISTS files_by_name ON files(folded);
            CREATE INDEX IF NOT EXISTS files_by_date ON files(changed DESC, path);
            CREATE TABLE IF NOT EXISTS folders (
                path TEXT PRIMARY KEY, name TEXT NOT NULL, folded TEXT NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS links (
                source INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                name TEXT NOT NULL, target TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS links_by_name ON links(name);
            CREATE INDEX IF NOT EXISTS links_by_source ON links(source);
            CREATE TABLE IF NOT EXISTS properties (
                source INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
                key TEXT NOT NULL, value TEXT NOT NULL, display TEXT NOT NULL,
                PRIMARY KEY(source,key,value)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS properties_by_value ON properties(key,value,source);
            CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(path, body, tokenize='unicode61 remove_diacritics 2');
            ")?;
        let version: i64 = c.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if version < 2 {
            // Re-read existing notes once to populate the new property index.
            c.execute_batch(
                "BEGIN IMMEDIATE; UPDATE files SET changed=-1; PRAGMA user_version=2; COMMIT;",
            )?;
        }
        let count: usize = c.query_row("SELECT count(*) FROM files", [], |r| r.get(0))?;
        let counters = Counters::default();
        counters.total.store(count, Ordering::Relaxed);
        Ok(Self {
            root,
            db: db.to_owned(),
            writer: Mutex::new(c),
            counters,
            cancel: AtomicBool::new(false),
        })
    }

    pub fn cancel(&self) {
        self.cancel.store(true, Ordering::Release);
    }
    pub fn progress(&self) -> Progress {
        let c = &self.counters;
        Progress {
            busy: c.busy.load(Ordering::Acquire),
            visited: c.visited.load(Ordering::Relaxed),
            indexed: c.indexed.load(Ordering::Relaxed),
            failed: c.failed.load(Ordering::Relaxed),
            deferred: c.deferred.load(Ordering::Relaxed),
            total: c.total.load(Ordering::Relaxed),
        }
    }

    fn absolute(&self, path: &str) -> Result<PathBuf> {
        let relative = Path::new(path);
        if relative
            .components()
            .any(|v| !matches!(v, Component::Normal(_)))
        {
            return Err("Invalid relative path".into());
        }
        let resolved = fs::canonicalize(self.root.join(relative))?;
        if !resolved.starts_with(&self.root) {
            return Err("Path is outside this folder".into());
        }
        Ok(resolved)
    }

    pub fn list(&self, path: &str) -> Result<Vec<Entry>> {
        self.list_sorted(path, TreeOrder::default())
    }

    pub fn list_sorted(&self, path: &str, order: TreeOrder) -> Result<Vec<Entry>> {
        let mut entries = Vec::new();
        for item in fs::read_dir(self.absolute(path)?)? {
            let Ok(item) = item else {
                continue;
            };
            let Ok(name) = item.file_name().into_string() else {
                continue;
            };
            if hidden(&name) {
                continue;
            }
            let Ok(t) = item.file_type() else {
                continue;
            };
            if !t.is_dir() && !t.is_file() {
                continue;
            }
            let rel = if path.is_empty() {
                name
            } else {
                format!("{path}/{name}")
            };
            entries.push(Entry {
                path: rel,
                directory: t.is_dir(),
                // Name/type listings use directory entries alone. Never open
                // file data (including provider placeholders) for sorting.
                time: match order.key {
                    SortKey::Modified => item.metadata().ok().map(|m| stamp(&m).changed),
                    SortKey::Created => item
                        .metadata()
                        .and_then(|m| m.created())
                        .ok()
                        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
                        .map(|d| d.as_nanos() as i64),
                    _ => None,
                },
                ..Default::default()
            });
        }
        match order.key {
            SortKey::Name => {
                entries.sort_by_cached_key(|item| (!item.directory, item.path.to_lowercase()))
            }
            SortKey::Type => entries.sort_by_cached_key(|item| {
                let extension = if item.directory {
                    String::new()
                } else {
                    Path::new(&item.path)
                        .extension()
                        .and_then(|v| v.to_str())
                        .unwrap_or("")
                        .to_lowercase()
                };
                (!item.directory, extension, item.path.to_lowercase())
            }),
            SortKey::Modified | SortKey::Created => entries.sort_by(|a, b| {
                b.directory
                    .cmp(&a.directory)
                    .then_with(|| a.time.cmp(&b.time))
                    .then_with(|| a.path.cmp(&b.path))
            }),
        }
        if order.descending {
            let folders = entries.partition_point(|item| item.directory);
            entries[..folders].reverse();
            entries[folders..].reverse();
        }
        Ok(entries)
    }

    fn record(&self, path: String, info: Stamp) -> Result<Record> {
        let full = self.root.join(&path);
        let body = read_content(&full, info)?;
        let catalog = if is_markdown(&full) {
            markdown::catalog(&body)
        } else {
            markdown::Catalog::default()
        };
        Ok(Record {
            path,
            stamp: info,
            body,
            catalog,
        })
    }

    fn commit_batch(&self, c: &mut Connection, pending: &mut Vec<Record>) -> Result<()> {
        if pending.is_empty() {
            return Ok(());
        }
        let n = pending.len();
        let tx = c.transaction()?;
        {
            let mut replace = tx.prepare_cached("INSERT INTO files(path,folded,stem,changed,size,offline)
                VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(path) DO UPDATE SET
                changed=excluded.changed, size=excluded.size, offline=excluded.offline RETURNING id")?;
            let mut del_properties = tx.prepare_cached("DELETE FROM properties WHERE source=?")?;
            let mut add_property = tx.prepare_cached(
                "INSERT OR IGNORE INTO properties(source,key,value,display) VALUES(?1,?2,?3,?4)",
            )?;
            let mut del_links = tx.prepare_cached("DELETE FROM links WHERE source=?")?;
            let mut add_search = tx.prepare_cached(
                "INSERT OR REPLACE INTO search(rowid,path,body) VALUES(?1,?2,?3)",
            )?;
            let mut add_link =
                tx.prepare_cached("INSERT INTO links(source,name,target) VALUES(?1,?2,?3)")?;
            for record in pending.drain(..) {
                let m = record.stamp;
                let id: i64 = replace.query_row(
                    params![
                        record.path,
                        record.path.to_lowercase(),
                        stem(&record.path),
                        m.changed,
                        m.size,
                        m.offline
                    ],
                    |row| row.get(0),
                )?;
                del_links.execute([id])?;
                del_properties.execute([id])?;
                for (key, value) in record.catalog.properties {
                    add_property.execute(params![id, key, value.to_lowercase(), value])?;
                }
                add_search.execute(params![id, record.path, record.body])?;
                let mut seen = HashSet::new();
                for link in record.catalog.links {
                    let dest = link_path(&link);
                    if dest.is_empty()
                        || dest.contains("://")
                        || dest.starts_with("mailto:")
                        || !seen.insert(link.clone())
                    {
                        continue;
                    }
                    add_link.execute(params![id, stem(&dest), link])?;
                }
            }
        }
        tx.commit()?;
        self.counters.indexed.fetch_add(n, Ordering::Relaxed);
        Ok(())
    }

    /// Reconcile a snapshot without reading unmodified file bodies. Every batch
    /// publishes atomically. A cancelled or incomplete walk never prunes files.
    pub fn scan(&self) -> Result<Progress> {
        let mut c = self.writer.lock().map_err(|_| "Cache unavailable")?;
        for counter in [
            &self.counters.visited,
            &self.counters.indexed,
            &self.counters.failed,
            &self.counters.deferred,
        ] {
            counter.store(0, Ordering::Relaxed);
        }
        self.counters.busy.store(true, Ordering::Release);
        let result = self.walk(&mut c);
        self.counters.busy.store(false, Ordering::Release);
        result?;
        Ok(self.progress())
    }

    fn walk(&self, c: &mut Connection) -> Result<()> {
        let mut previous = {
            let mut q = c.prepare("SELECT path,changed,size,offline,id FROM files")?;
            q.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    (
                        Stamp {
                            changed: r.get(1)?,
                            size: r.get(2)?,
                            offline: r.get(3)?,
                        },
                        r.get::<_, i64>(4)?,
                    ),
                ))
            })?
            .collect::<rusqlite::Result<HashMap<_, _>>>()?
        };
        // File reads run independently of SQLite. Two bounded queues prevent
        // a large vault from filling RAM, even when the next files are huge.
        let mut folders = HashSet::new();
        let complete = thread::scope(|scope| -> Result<bool> {
            let concurrency =
                thread::available_parallelism().map_or(4, |n| (n.get() / 2).clamp(2, 6));
            let (publish, records) = mpsc::sync_channel::<Record>(16);
            let mut senders = Vec::with_capacity(concurrency);
            for _ in 0..concurrency {
                let (send, jobs) = mpsc::sync_channel::<ReadJob>(64);
                senders.push(send);
                let publish = publish.clone();
                scope.spawn(move || {
                    for job in jobs {
                        if self.cancel.load(Ordering::Acquire) {
                            return;
                        }
                        match self.read_changed(job) {
                            Ok(Some(record)) => {
                                if publish.send(record).is_err() {
                                    return;
                                }
                            }
                            Ok(None) => (),
                            Err(_) => {
                                self.counters.failed.fetch_add(1, Ordering::Relaxed);
                            }
                        }
                    }
                });
            }
            drop(publish);
            let inventory = scope.spawn(|| self.enumerate(&mut previous, &mut folders, senders));
            let mut pending = Vec::with_capacity(BATCH);
            let mut bytes = 0;
            for record in records {
                if self.cancel.load(Ordering::Acquire) {
                    return Ok(false);
                }
                bytes += record.body.len();
                pending.push(record);
                if pending.len() >= BATCH || bytes >= 8 * 1024 * 1024 {
                    self.commit_batch(c, &mut pending)?;
                    bytes = 0;
                }
            }
            self.commit_batch(c, &mut pending)?;
            inventory
                .join()
                .map_err(|_| "The directory walk stopped unexpectedly")?
        })?;
        if !self.cancel.load(Ordering::Acquire) {
            let prior = c
                .prepare("SELECT path FROM folders")?
                .query_map([], |row| row.get(0))?
                .collect::<rusqlite::Result<HashSet<String>>>()?;
            let tx = c.transaction()?;
            // Empty folders have no file rows. Publish just the changes from
            // this walk and never infer removals from an incomplete scan.
            {
                let mut add = tx.prepare("INSERT INTO folders(path,name,folded) VALUES (?,?,?)")?;
                for path in folders.difference(&prior) {
                    let name = path.rsplit('/').next().unwrap_or(path);
                    add.execute(params![path, name.to_lowercase(), path.to_lowercase()])?;
                }
            }
            if complete {
                for path in prior.difference(&folders) {
                    tx.prepare_cached("DELETE FROM folders WHERE path=?")?
                        .execute([path])?;
                }
                for (_, id) in previous.into_values() {
                    tx.prepare_cached("DELETE FROM search WHERE rowid=?")?
                        .execute([id])?;
                    tx.prepare_cached("DELETE FROM files WHERE id=?")?
                        .execute([id])?;
                }
            }
            tx.commit()?;
        }
        self.count(c)
    }

    fn read_changed(&self, job: ReadJob) -> Result<Option<Record>> {
        let info = stamp(&job.item.metadata()?);
        if info.offline {
            self.counters.deferred.fetch_add(1, Ordering::Relaxed);
        }
        if job.previous == Some(info) {
            return Ok(None);
        }
        self.record(job.path, info).map(Some)
    }

    fn enumerate(
        &self,
        previous: &mut HashMap<String, (Stamp, i64)>,
        folders: &mut HashSet<String>,
        senders: Vec<SyncSender<ReadJob>>,
    ) -> Result<bool> {
        let mut dirs = vec![self.root.clone()];
        let mut complete = true;
        let mut next = 0;
        while let Some(dir) = dirs.pop() {
            let items = match fs::read_dir(&dir) {
                Ok(items) => items,
                Err(e) if dir == self.root => return Err(e.into()),
                Err(_) => {
                    complete = false;
                    self.counters.failed.fetch_add(1, Ordering::Relaxed);
                    continue;
                }
            };
            for item in items {
                if self.cancel.load(Ordering::Acquire) {
                    return Ok(false);
                }
                let Ok(item) = item else {
                    complete = false;
                    continue;
                };
                let Ok(name) = item.file_name().into_string() else {
                    continue;
                };
                if hidden(&name) {
                    continue;
                }
                let Ok(t) = item.file_type() else {
                    complete = false;
                    continue;
                };
                if t.is_dir() {
                    let child = item.path();
                    folders.insert(
                        child
                            .strip_prefix(&self.root)?
                            .to_string_lossy()
                            .into_owned(),
                    );
                    dirs.push(child);
                    continue;
                }
                if !t.is_file() {
                    continue;
                }
                let path = item
                    .path()
                    .strip_prefix(&self.root)?
                    .to_string_lossy()
                    .to_string();
                let old = previous.remove(&path).map(|(stamp, _)| stamp);
                self.counters.visited.fetch_add(1, Ordering::Relaxed);
                if senders[next]
                    .send(ReadJob {
                        item,
                        path,
                        previous: old,
                    })
                    .is_err()
                {
                    return Ok(false);
                }
                next = (next + 1) % senders.len();
            }
        }
        Ok(complete)
    }

    fn count(&self, c: &Connection) -> Result<()> {
        let n = c.query_row("SELECT count(*) FROM files", [], |r| r.get(0))?;
        self.counters.total.store(n, Ordering::Relaxed);
        Ok(())
    }

    /// FSEvents supplies only changed paths. Directory events or a dropped
    /// event stream are reconciled by scan() at the native boundary.
    pub fn refresh(&self, paths: &[String]) -> Result<bool> {
        let mut c = self.writer.lock().map_err(|_| "Cache unavailable")?;
        let mut pending = Vec::new();
        let mut bytes = 0;
        let mut full_scan = false;
        for path in paths {
            if path.split('/').any(hidden) {
                continue;
            }
            if self.cancel.load(Ordering::Acquire) {
                break;
            }
            // A case-insensitive volume may still open the old spelling
            // after a move. Keep only the canonical directory entry, just
            // as a full walk does. Never index a symlink via an alias.
            let requested = self.root.join(path);
            let resolved = self.absolute(path);
            let alias = resolved.as_ref().is_ok_and(|p| p != &requested);
            match resolved {
                Ok(p) if p.is_file() && !alias => {
                    // Replacing a folder by a file also retires its descendants.
                    if c.prepare_cached("SELECT 1 FROM folders WHERE path=?")?
                        .exists([path])?
                    {
                        full_scan = true;
                    }
                    let info = stamp(&p.metadata()?);
                    let unchanged = c.query_row("SELECT 1 FROM files WHERE path=? AND changed=? AND size=? AND offline=?",
                        params![path,info.changed,info.size,info.offline], |_|Ok(())).optional()?.is_some();
                    if unchanged {
                        continue;
                    }
                    let record = self.record(path.clone(), info)?;
                    bytes += record.body.len();
                    pending.push(record);
                    if pending.len() >= BATCH || bytes > 8 * 1024 * 1024 {
                        self.commit_batch(&mut c, &mut pending)?;
                        bytes = 0;
                    }
                }
                Ok(p) if p.is_dir() => full_scan = true,
                _ if alias || !requested.try_exists()? => {
                    let tx = c.transaction()?;
                    if tx.execute("DELETE FROM folders WHERE path=?", [path])? > 0 {
                        full_scan = true;
                    }
                    let id: Option<i64> = tx
                        .query_row("SELECT id FROM files WHERE path=?", [path], |r| r.get(0))
                        .optional()?;
                    if let Some(id) = id {
                        tx.execute("DELETE FROM search WHERE rowid=?", [id])?;
                        tx.execute("DELETE FROM files WHERE id=?", [id])?;
                    } else if tx
                        .query_row(
                            "SELECT 1 FROM files WHERE path>=?1 AND path<?2 LIMIT 1",
                            params![format!("{path}/"), format!("{path}0")],
                            |_| Ok(()),
                        )
                        .optional()?
                        .is_some()
                    {
                        full_scan = true;
                    }
                    tx.commit()?;
                }
                _ => (),
            }
        }
        self.commit_batch(&mut c, &mut pending)?;
        self.count(&c)?;
        Ok(full_scan)
    }

    fn property_search(
        c: &Connection,
        name: &str,
        value: Option<&str>,
        limit: usize,
    ) -> Result<Vec<Entry>> {
        let mut q = c.prepare(if value.is_some() {
            "SELECT files.path,p.display FROM properties p JOIN files ON files.id=p.source
             WHERE p.key=?1 AND p.value=?2 LIMIT ?3"
        } else {
            "SELECT files.path,p.display FROM properties p JOIN files ON files.id=p.source
             WHERE p.key=?1 AND ?2 IS NULL LIMIT ?3"
        })?;
        let entries = q.query_map(params![name, value, limit], |r| {
            let display: String = r.get(1)?;
            Ok(Entry {
                path: r.get(0)?,
                snippet: if name.is_empty() {
                    format!("#{display}")
                } else {
                    format!("{name} · {display}")
                },
                target: if value.is_some() && !display.is_empty() {
                    display
                } else {
                    name.to_owned()
                },
                ..Default::default()
            })
        })?;
        Ok(entries.collect::<rusqlite::Result<_>>()?)
    }

    /// Use the reconciled cache to filter paths and content off the main
    /// thread. The editor rereads every candidate under file coordination
    /// before presenting changes. Never use a cached body to overwrite a file.
    pub fn candidates(&self, options: crate::find::Options) -> Result<Candidates> {
        const PAGE: usize = 500;
        let after = options.after_path.clone();
        let filter = crate::find::FolderPattern::new(options)?;
        let c = connect(&self.db)?;
        let mut q = c.prepare(
            // Seek from the last reviewed path. OFFSET would skip entries
            // when the preceding page's edits remove matches from the index.
            "SELECT files.path,files.size,files.offline,search.body
            FROM files CROSS JOIN search ON files.id=search.rowid
            WHERE files.path > ?1 ORDER BY files.path",
        )?;
        let mut rows = q.query([after])?;
        let mut result = Candidates::default();
        while let Some(row) = rows.next()? {
            if self.cancel.load(Ordering::Acquire) {
                return Err("The folder was closed.".into());
            }
            let path = row.get_ref(0)?.as_str()?;
            if !filter.accepts(path) || skip_body(Path::new(path)) {
                continue;
            }
            if row.get::<_, bool>(2)? {
                result.deferred += 1;
                continue;
            }
            let size: u64 = row.get(1)?;
            if size > 16 * 1024 * 1024 {
                result.oversized += 1;
                continue;
            }
            // Larger files have only a prefix in FTS. Recheck them from
            // disk, including matches after the indexing boundary.
            if size <= TEXT_LIMIT {
                let body = row.get_ref(3)?.as_str()?;
                if (body.is_empty() && size > 0) || !filter.matches(body) {
                    continue;
                }
            }
            if result.paths.len() == PAGE {
                result.next = result.paths.last().cloned();
                break;
            }
            result.paths.push(path.to_owned());
        }
        Ok(result)
    }

    pub fn search(&self, query: &str, names_only: bool, limit: usize) -> Result<Vec<Entry>> {
        let scope = if names_only {
            SearchScope::Names
        } else {
            SearchScope::All
        };
        self.search_in(query, scope, limit)
    }

    pub(crate) fn search_in(
        &self,
        query: &str,
        scope: SearchScope,
        limit: usize,
    ) -> Result<Vec<Entry>> {
        let c = connect(&self.db)?;
        let limit = limit.clamp(1, 500);
        let mut files = Self::search_files(&c, query, scope, limit)?;
        if !matches!(scope, SearchScope::Sidebar | SearchScope::QuickOpen) {
            return Ok(files);
        }
        // Match folders only for ordinary navigation queries. Link completion,
        // recent files, full-text filters and tag searches stay file-only.
        let key = query.trim().trim_end_matches('/').to_lowercase();
        if key.is_empty()
            || key.starts_with('#')
            || key.starts_with("tag:")
            || key.starts_with("property:")
            || crate::query::has_operators(query)
        {
            return Ok(files);
        }
        let mut statement = c.prepare(
            "SELECT path FROM folders WHERE instr(name,?1)>0
                OR (instr(?1,'/')>0 AND instr(folded,?1)>0)
             ORDER BY name=?1 DESC, folded=?1 DESC, instr(name,?1)=1 DESC, length(path),path LIMIT ?2",
        )?;
        let folders = statement
            .query_map(params![key, limit], |row| {
                Ok(Entry {
                    path: row.get(0)?,
                    directory: true,
                    ..Default::default()
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if !folders.is_empty() {
            let name = |item: &Entry| {
                item.path
                    .rsplit('/')
                    .next()
                    .unwrap_or_default()
                    .to_lowercase()
            };
            let exact = folders
                .partition_point(|folder| name(folder) == key || folder.path.to_lowercase() == key);
            let prefix = files
                .iter()
                .take_while(|file| name(file).starts_with(&key))
                .count();
            let mut folders = folders;
            files.splice(prefix..prefix, folders.drain(exact..));
            files.splice(..0, folders);
            files.truncate(limit);
        }
        Ok(files)
    }

    fn search_files(
        c: &Connection,
        query: &str,
        scope: SearchScope,
        limit: usize,
    ) -> Result<Vec<Entry>> {
        let key = query.trim().to_lowercase();
        let names_only = matches!(scope, SearchScope::Names | SearchScope::QuickOpen);
        let contents_only = scope == SearchScope::Contents;
        if !names_only && crate::query::has_operators(query) {
            return crate::query::search(c, query, limit, contents_only);
        }
        if !names_only {
            if let Some(tag) = key.strip_prefix("tag:").or_else(|| key.strip_prefix('#')) {
                let tag = tag.trim().trim_start_matches('#');
                if !tag.is_empty() {
                    return Self::property_search(c, "", Some(tag), limit);
                }
            }
            if let Some(filter) = key.strip_prefix("property:") {
                let (name, value) = filter
                    .split_once('=')
                    .map_or((filter, None), |(name, v)| (name, Some(v.trim())));
                if !name.trim().is_empty() {
                    return Self::property_search(c, name.trim(), value, limit);
                }
            }
        }
        if key.is_empty() {
            if contents_only {
                return Ok(Vec::new());
            }
            let mut q = c.prepare("SELECT path FROM files ORDER BY changed DESC LIMIT ?")?;
            return Ok(q
                .query_map([limit], |r| {
                    Ok(Entry {
                        path: r.get(0)?,
                        ..Default::default()
                    })
                })?
                .collect::<rusqlite::Result<_>>()?);
        }
        // While typing a link the first letter can match nearly every
        // file. Seek into files_by_stem and rank a bounded prefix sample.
        // Equal stems sort first. A sparse prefix still falls through to
        // the complete path/substring search, including punctuation.
        if names_only {
            let mut q = c.prepare(
                "SELECT path FROM (
                    SELECT path,stem FROM files WHERE stem>=?1 ORDER BY stem LIMIT ?2 OFFSET 0
                ) WHERE instr(stem,?1)=1
                ORDER BY stem=?1 DESC,length(path),path LIMIT ?3",
            )?;
            let candidates = q
                .query_map(params![key, (limit * 8).clamp(64, 1024), limit], |row| {
                    Ok(Entry {
                        path: row.get(0)?,
                        ..Default::default()
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            if candidates.len() == limit {
                return Ok(candidates);
            }
        }
        let mut out = Vec::new();
        let mut seen = HashSet::new();
        // Quick Open has already ranked paths in a separate request. Keep
        // those paths from using up the document search's result budget.
        if !contents_only {
            // Preserve punctuation in file searches (dotted names, #, C++, etc).
            let mut q = c.prepare(
                "SELECT path FROM files WHERE instr(folded,?1)>0
                ORDER BY stem=?1 DESC, instr(stem,?1)=1 DESC, length(path),path LIMIT ?2",
            )?;
            for path in q.query_map(
                params![key, if names_only { limit } else { limit.min(20) }],
                |r| r.get::<_, String>(0),
            )? {
                let path = path?;
                seen.insert(path.clone());
                out.push(Entry {
                    path,
                    ..Default::default()
                });
            }
        }
        let terms = key
            .split(|c: char| !c.is_alphanumeric())
            .filter(|s| !s.is_empty())
            .take(16)
            .collect::<Vec<_>>();
        if !terms.is_empty() && out.len() < limit {
            let mut pattern = terms
                .iter()
                .map(|t| format!("\"{t}\"*"))
                .collect::<Vec<_>>()
                .join(" AND ");
            let preview = if names_only {
                pattern = format!("path : ({pattern})");
                "''"
            } else {
                if contents_only {
                    pattern = format!("body : ({pattern})");
                }
                crate::query::preview(c, terms.iter().copied())?
            };
            // Sorting by FTS rank alone scores every match, even when the UI
            // requests only a few hits. Bound the candidate set for very common
            // words, then sort by relevance inside that set.
            let mut q = c.prepare(&format!(
                "SELECT path, preview FROM (
                SELECT f.path,{preview} AS preview,rank AS score
                FROM search CROSS JOIN files f ON f.id=search.rowid
                WHERE search MATCH ?1 LIMIT 1024 OFFSET 0
            ) ORDER BY score LIMIT ?2",
            ))?;
            for e in q.query_map(params![pattern, limit], |r| {
                let path = r.get(0)?;
                if names_only {
                    return Ok(Entry {
                        path,
                        ..Default::default()
                    });
                }
                Ok(crate::query::preview_entry(
                    path,
                    r.get(1)?,
                    std::iter::once(key.as_str()).chain(terms.iter().copied()),
                ))
            })? {
                let e = e?;
                if seen.insert(e.path.clone()) {
                    out.push(e);
                }
                if out.len() == limit {
                    break;
                }
            }
        }
        Ok(out)
    }

    pub fn resolve(&self, from: &str, target: &str) -> Result<Option<String>> {
        let name = link_path(target);
        if name.is_empty() {
            return Ok(Some(from.to_owned()));
        }
        if name.contains("://") || name.starts_with("mailto:") {
            return Ok(None);
        }
        let parent = Path::new(from).parent().unwrap_or_else(|| Path::new(""));
        let mut candidates = Vec::new();
        if !name.starts_with('/') {
            candidates.push(parent.join(&name));
        }
        candidates.push(PathBuf::from(name.trim_start_matches('/')));
        for path in candidates {
            for suffix in ["", ".md", ".mdx"] {
                let p = self.root.join(format!("{}{suffix}", path.display()));
                if let Ok(full) = fs::canonicalize(p)
                    && full.starts_with(&self.root)
                    && full.is_file()
                {
                    return Ok(Some(
                        full.strip_prefix(&self.root)?
                            .to_string_lossy()
                            .into_owned(),
                    ));
                }
            }
        }
        if name.contains('/') {
            return Ok(None);
        }
        let c = connect(&self.db)?;
        let mut q = c.prepare(
            "SELECT path FROM files WHERE stem=?1 OR stem=?2 ORDER BY length(path),path LIMIT 100",
        )?;
        let expected = name.to_lowercase();
        let mut matches = Vec::new();
        for result in q.query_map(params![stem(&name), expected], |r| r.get::<_, String>(0))? {
            let path = result?;
            let file = path.rsplit('/').next().unwrap_or(&path).to_lowercase();
            if file == expected
                || file == format!("{expected}.md")
                || file == format!("{expected}.mdx")
            {
                matches.push(path);
            }
        }
        Ok(matches.into_iter().next())
    }

    pub fn backlinks(&self, path: &str) -> Result<Vec<Entry>> {
        let c = connect(&self.db)?;
        let mut q = c.prepare(
            "SELECT files.path,links.target FROM links JOIN files ON files.id=links.source
            WHERE links.name=?1 OR links.name=?2 ORDER BY files.path LIMIT 1000",
        )?;
        let mut entries = Vec::new();
        let key = stem(path);
        let alternate = stem(&key);
        for result in q.query_map(params![key, alternate], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })? {
            let (source, target) = result?;
            if self.resolve(&source, &target)?.as_deref() == Some(path) {
                entries.push(Entry {
                    path: source,
                    target,
                    ..Default::default()
                });
                if entries.len() == 200 {
                    break;
                }
            }
        }
        Ok(entries)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn navigation_search_includes_real_folders_and_preserves_file_only_queries() -> Result<()> {
        let t = tempdir()?;
        let dir = t.path().join("Notes");
        let empty = "Shelf/Empty 🌿";
        fs::create_dir_all(dir.join(empty))?;
        fs::create_dir_all(dir.join(".hidden/Empty"))?;
        fs::write(dir.join("Shelf/Paper.md"), "green glass")?;
        fs::write(dir.join("Shelf life.md"), "another note")?;
        let vault = Vault::new(&dir, &t.path().join("cache"))?;
        vault.scan()?;
        for scope in [SearchScope::Sidebar, SearchScope::QuickOpen] {
            for query in ["empty", "🌿", "SHELF/empty 🌿/"] {
                let hits = vault.search_in(query, scope, 10)?;
                assert_eq!(hits.len(), 1);
                assert!(hits[0].directory && hits[0].path == empty);
            }
            let top = vault.search_in("shelf", scope, 1)?;
            assert_eq!(top.len(), 1);
            assert!(top[0].directory && top[0].path == "Shelf");
            for special in [
                "",
                "#Empty",
                "tag:Empty",
                "property:empty",
                "Empty OR glass",
            ] {
                assert!(
                    vault
                        .search_in(special, scope, 10)?
                        .iter()
                        .all(|e| !e.directory)
                );
            }
        }
        for scope in [SearchScope::All, SearchScope::Names, SearchScope::Contents] {
            assert!(vault.search_in("empty", scope, 10)?.is_empty());
        }
        assert_eq!(
            vault.search_in("glass", SearchScope::Sidebar, 10)?[0].path,
            "Shelf/Paper.md"
        );
        fs::rename(dir.join(empty), dir.join("Renamed"))?;
        assert!(vault.refresh(&[empty.to_owned(), "Renamed".to_owned()])?);
        vault.scan()?;
        assert!(
            vault
                .search_in("empty", SearchScope::Sidebar, 10)?
                .is_empty()
        );
        assert!(vault.search_in("renamed", SearchScope::QuickOpen, 10)?[0].directory);
        fs::remove_dir(dir.join("Renamed"))?;
        fs::write(dir.join("Renamed"), "replacement")?;
        assert!(vault.refresh(&["Renamed".to_owned()])?);
        vault.scan()?;
        let hits = vault.search_in("renamed", SearchScope::QuickOpen, 10)?;
        assert_eq!(hits.len(), 1);
        assert!(!hits[0].directory);
        Ok(())
    }

    #[test]
    fn quick_open_searches_body_text_independently_of_paths() -> Result<()> {
        let t = tempdir()?;
        let dir = t.path().join("Notes");
        fs::create_dir_all(&dir)?;
        fs::write(dir.join("Green glass.md"), "red prism")?;
        fs::write(dir.join("🌿.md"), "Red light")?;
        fs::write(
            dir.join("Other.md"),
            "---\ntags: [optics]\n---\nGreen glass 🌿",
        )?;
        let vault = Vault::new(&dir, &t.path().join("cache"))?;
        vault.scan()?;
        let contents = |query| vault.search_in(query, SearchScope::Contents, 20);
        assert!(contents("")?.is_empty());
        assert!(contents("glass prism")?.is_empty());
        for query in [
            "glass",
            "\"green glass\"",
            "green AND glass",
            "green NOT prism",
            "glass OR blue",
            "\"🌿\"",
            "#optics",
            "property:tags",
        ] {
            let hits = contents(query)?;
            assert_eq!(hits.len(), 1, "{query}: {hits:?}");
            assert_eq!(hits[0].path, "Other.md", "{query}");
        }
        assert_eq!(vault.search("glass", false, 20)?.len(), 2);
        assert_eq!(vault.search("\"green glass\"", false, 20)?.len(), 2);
        assert_eq!(vault.search("glass", true, 20)?[0].path, "Green glass.md");
        assert_eq!(contents("gre gla")?[0].target, "Green");
        assert_eq!(contents("#optics")?[0].target, "optics");
        assert_eq!(contents("property:tags")?[0].target, "tags");
        Ok(())
    }

    #[test]
    fn link_suggestions_prioritize_exact_stems_and_fall_back_to_substrings() -> Result<()> {
        let t = tempdir()?;
        let dir = t.path().join("Notes");
        fs::create_dir_all(dir.join("Topics"))?;
        for i in 0..160 {
            fs::write(dir.join(format!("Color {i}.md")), "")?;
        }
        for name in [
            "Topics/Color.md",
            "Topics/Glow.md",
            "Watercolor.md",
            "C++.txt",
            "Ångström.md",
        ] {
            fs::write(dir.join(name), "")?;
        }
        let v = Vault::new(&dir, &t.path().join("cache"))?;
        v.scan()?;
        let hits = v.search("COLOR", true, 6)?;
        assert_eq!(hits.len(), 6);
        assert_eq!(hits[0].path, "Topics/Color.md");
        assert!(hits.iter().all(|e| stem(&e.path).starts_with("color")));
        assert_eq!(v.search("atercol", true, 6)?[0].path, "Watercolor.md");
        assert_eq!(v.search("Topics/Glow", true, 6)?[0].path, "Topics/Glow.md");
        assert_eq!(v.search("C++", true, 1)?[0].path, "C++.txt");
        assert_eq!(v.search("ång", true, 1)?[0].path, "Ångström.md");
        Ok(())
    }
    #[test]
    fn sort_tree_without_reading_files() -> Result<()> {
        let t = tempdir()?;
        let folder = t.path().join("Files");
        fs::create_dir_all(folder.join("Second"))?;
        fs::create_dir(folder.join("First"))?;
        for (i, name) in ["A.txt", "Z.md", "B.MD"].iter().enumerate() {
            fs::File::create(folder.join(name))?
                .set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(i as u64 + 100))?;
        }
        let v = Vault::new(&folder, &t.path().join("cache"))?;
        let order = |key, descending| -> Result<Vec<String>> {
            Ok(v.list_sorted("", TreeOrder { key, descending })?
                .into_iter()
                .map(|e| e.path)
                .collect())
        };
        assert_eq!(
            order(SortKey::Name, true)?,
            ["Second", "First", "Z.md", "B.MD", "A.txt"]
        );
        assert_eq!(
            order(SortKey::Type, false)?,
            ["First", "Second", "B.MD", "Z.md", "A.txt"]
        );
        assert_eq!(
            &order(SortKey::Modified, true)?[2..],
            ["B.MD", "Z.md", "A.txt"]
        );
        assert!(v.list("")?.iter().all(|e| e.time.is_none()));
        Ok(())
    }
    #[test]
    fn page_past_changed_matches_without_skipping_files() -> Result<()> {
        let t = tempdir()?;
        let root = t.path().join("Notes");
        fs::create_dir(&root)?;
        for n in 0..1125 {
            fs::write(root.join(format!("{n:04}.md")), "review")?;
        }
        let v = Vault::new(&root, &t.path().join("cache"))?;
        v.scan()?;
        let page = |after: &str| {
            v.candidates(serde_json::from_value(serde_json::json!({
                "pattern":"review","afterPath":after
            }))?)
        };
        let first = page("")?;
        assert_eq!(first.paths.len(), 500);
        assert_eq!(first.next.as_deref(), Some("0499.md"));
        fs::write(root.join("0001.md"), "edited")?;
        fs::write(root.join("0499.md"), "edited")?;
        v.refresh(&["0001.md".into(), "0499.md".into()])?;
        let second = page(&first.next.unwrap())?;
        assert_eq!(second.paths.first().unwrap(), "0500.md");
        let third = page(&second.next.unwrap())?;
        assert!(third.next.is_none());
        let all: Vec<_> = first
            .paths
            .into_iter()
            .chain(second.paths)
            .chain(third.paths)
            .collect();
        assert_eq!(
            all,
            (0..1125).map(|n| format!("{n:04}.md")).collect::<Vec<_>>()
        );
        Ok(())
    }

    #[test]
    fn folder_search_filters_and_checks_index_limits() -> Result<()> {
        let t = tempdir()?;
        let folder = t.path().join("Notes");
        fs::create_dir_all(folder.join("Daily/old"))?;
        for path in [
            "Note.md",
            "Daily/Note.mdx",
            "Daily/old/01.md",
            "Daily/old/02.MD",
            "Ignore.png",
            "Note.txt",
            "A,B.md",
        ] {
            fs::write(folder.join(path), "🌍\r\nNote-04\r\n")?;
        }
        fs::write(folder.join("nontext"), [0, 42])?;
        fs::write(
            folder.join("late.txt"),
            vec![b'a'; TEXT_LIMIT as usize + 10],
        )?;
        fs::File::create(folder.join("big.txt"))?.set_len(20_000_000)?;
        let v = Vault::new(&folder, &t.path().join("cache"))?;
        v.scan()?;
        let matches = |include: &str, exclude: &str| -> Result<Candidates> {
            v.candidates(serde_json::from_value(serde_json::json!({
                "mode":"regex","pattern":r"^note-(\d+)$","replacement":"$1","include":include,"exclude":exclude
            }))?)
        };
        let all = matches("", "")?;
        assert_eq!(all.oversized, 1);
        assert_eq!(all.paths.len(), 7);
        assert!(all.paths.contains(&"late.txt".to_string()));
        assert_eq!(
            matches("*.md,**/*.mdx", "Daily/old/")?.paths,
            ["A,B.md", "Daily/Note.mdx", "Note.md"]
        );
        assert_eq!(
            matches("/Note.md, Daily/**/0[1-2].md", "**/*2.*")?.paths,
            ["Daily/old/01.md", "Note.md"]
        );
        assert_eq!(matches(r"Daily/*.md, A\,B.md", "")?.paths, ["A,B.md"]);
        assert_eq!(
            matches("*.MD", "**/old/0[!2].md")?.paths,
            ["A,B.md", "Daily/old/02.MD", "Note.md"]
        );
        assert_eq!(matches("./Note.t?t", "")?.paths, ["Note.txt"]);
        assert!(matches("oops[", "").is_err());
        Ok(())
    }

    #[test]
    fn scan_reuse_query_links_delete() -> Result<()> {
        let t = tempdir()?;
        let folder = t.path().join("Archive");
        fs::create_dir_all(folder.join("Light"))?;
        fs::write(
            folder.join("Light/Optics.md"),
            "Fresnel dispersion\n[[Read me#Start]]\n[Notes](../Read%20me.md)",
        )?;
        fs::write(
            folder.join("Read me.md"),
            "# Start\nAn entrée 🧪\n`[[Light/Optics]]`",
        )?;
        fs::write(folder.join("Clip.mp4"), "Fresnel")?;
        fs::write(folder.join(".hidden"), "secret")?;
        fs::write(folder.join("notes.txt"), [255, 254, 97, 0, 98, 0, 99, 0])?;
        let v = Vault::new(&folder, &t.path().join("cache"))?;
        assert_eq!(v.list("")?.len(), 4);
        let m = v.scan()?;
        assert_eq!((m.total, m.indexed), (4, 4));
        assert_eq!(v.search("Fres disp", false, 60)?.len(), 1);
        assert_eq!(v.search("entree", false, 60)?.len(), 1);
        assert_eq!(v.search("abc", false, 60)?.len(), 1);
        assert_eq!(v.search("fres", true, 60)?.len(), 0);
        assert_eq!(v.scan()?.indexed, 0);
        assert_eq!(v.backlinks("Read me.md")?.len(), 2);
        assert!(v.backlinks("Light/Optics.md")?.is_empty());
        assert_eq!(
            v.resolve("Read me.md", "Optics")?.as_deref(),
            Some("Light/Optics.md")
        );
        assert_eq!(v.resolve("Read me.md", "../cache")?, None);
        fs::write(folder.join("Light/Optics.md"), "Ultraviolet")?;
        assert!(!v.refresh(&["Light/Optics.md".into()])?);
        assert_eq!(v.search("Ultrav", false, 60)?.len(), 1);
        assert!(v.backlinks("Read me.md")?.is_empty());
        fs::remove_file(folder.join("Read me.md"))?;
        assert_eq!(v.scan()?.total, 3);
        assert!(v.search("entree", false, 60)?.is_empty());
        Ok(())
    }
}
