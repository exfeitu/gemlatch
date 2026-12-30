//! Portable Windows gateway. Only the supervisor binds the public loopback
//! port. The worker's HTTP router is reachable through inherited pipes only.
//! A writer guard serializes workspace ownership across versions.
use super::{AppResult, Cli, MAX_MCP_BODY_BYTES};
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::{ConnectInfo, Request, State},
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    io,
    net::{Ipv4Addr, SocketAddr},
    path::{Path, PathBuf},
    process::Stdio,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    process::{Child, Command},
    sync::{Mutex, RwLock, oneshot},
    time::{sleep, timeout},
};
use tower::ServiceExt;

const MAX_REPLY: usize = 80 * 1024 * 1024;
fn invalid() -> io::Error {
    io::Error::other("gateway handoff rejected")
}

pub(super) fn installation(dir: &Path, worker: bool) -> io::Result<PathBuf> {
    let relay = if worker {
        dir.parent().ok_or_else(invalid)?
    } else {
        dir
    };
    if !relay.ends_with(".runtime/relay") {
        return Err(invalid());
    }
    Ok(relay
        .parent()
        .and_then(Path::parent)
        .ok_or_else(invalid)?
        .to_path_buf())
}

// Keep original host, origin, duplicate and forwarding headers. In particular
// do not promote requests through ngrok to local administration requests.
#[derive(Serialize, Deserialize)]
struct Head {
    id: u64,
    method: String,
    uri: String,
    status: u16,
    headers: Vec<(String, Vec<u8>)>,
}
fn headers(h: &HeaderMap) -> Vec<(String, Vec<u8>)> {
    h.iter()
        .map(|(k, v)| (k.to_string(), v.as_bytes().to_vec()))
        .collect()
}
async fn write_frame(w: &mut (impl AsyncWrite + Unpin), h: &Head, b: &[u8]) -> io::Result<()> {
    let meta = serde_json::to_vec(h)?;
    if meta.len() > 1024 * 1024 || b.len() > MAX_REPLY {
        return Err(invalid());
    }
    w.write_u32(meta.len() as u32).await?;
    w.write_u32(b.len() as u32).await?;
    w.write_all(&meta).await?;
    w.write_all(b).await?;
    w.flush().await
}
type Frame = (Head, Vec<u8>);
async fn read_frame(r: &mut (impl AsyncRead + Unpin), limit: usize) -> io::Result<Frame> {
    let n = r.read_u32().await? as usize;
    let size = r.read_u32().await? as usize;
    if n > 1024 * 1024 || size > limit {
        return Err(invalid());
    }
    let mut meta = vec![0; n];
    r.read_exact(&mut meta).await?;
    let mut data = vec![0; size];
    r.read_exact(&mut data).await?;
    Ok((serde_json::from_slice(&meta)?, data))
}

// The candidate can load its executable, runtime and CLI before draining.
// It may not touch the workspace, rotate keys or recover journals yet.
const MAGIC: &[u8; 8] = b"GLPIPE01";
pub(super) async fn wait_for_activation() -> io::Result<()> {
    let mut out = tokio::io::stdout();
    out.write_all(MAGIC).await?;
    out.flush().await?;
    if tokio::io::stdin().read_u8().await? != 1 {
        return Err(invalid());
    }
    Ok(())
}

pub(super) async fn worker(router: Router) -> AppResult<()> {
    let mut input = tokio::io::stdin();
    let output = Arc::new(Mutex::new(tokio::io::stdout()));
    while let Ok((head, data)) = read_frame(&mut input, MAX_MCP_BODY_BYTES).await {
        let mut builder = Request::builder()
            .method(head.method.as_str())
            .uri(head.uri);
        for (k, v) in head.headers {
            builder = builder.header(k, v);
        }
        let peer = SocketAddr::from((Ipv4Addr::LOCALHOST, 0));
        let req = builder
            .extension(ConnectInfo(peer))
            .body(Body::from(data))?;
        let service = router.clone();
        let out = output.clone();
        tokio::spawn(async move {
            let Ok(response) = service.oneshot(req).await;
            let (parts, body) = response.into_parts();
            let mut h = Head {
                id: head.id,
                method: String::new(),
                uri: String::new(),
                status: parts.status.as_u16(),
                headers: headers(&parts.headers),
            };
            let bytes = to_bytes(body, MAX_REPLY).await.unwrap_or_else(|_| {
                h.status = 502;
                h.headers.clear();
                Default::default()
            });
            if write_frame(&mut *out.lock().await, &h, &bytes)
                .await
                .is_err()
            {
                std::process::exit(1)
            }
        });
    }
    Ok(())
}

struct Backend {
    child: Child,
    tx: Mutex<tokio::process::ChildStdin>,
    pending: Arc<Mutex<HashMap<u64, oneshot::Sender<Frame>>>>,
}
impl Backend {
    async fn prepare(image: &Path, first: bool) -> io::Result<Self> {
        let mut cmd = Command::new(image);
        cmd.arg("--hot-worker");
        for arg in std::env::args_os().skip(1) {
            if arg != "--hot-host"
                && (first || (arg != "--rotate-key" && arg != "--rotate-lead-key"))
            {
                cmd.arg(arg);
            }
        }
        #[cfg(windows)]
        cmd.creation_flags(0x08000000);
        let mut child = cmd
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()?;
        let tx = Mutex::new(child.stdin.take().ok_or_else(invalid)?);
        let mut stdout = child.stdout.take().ok_or_else(invalid)?;
        let mut banner = [0; 8];
        timeout(Duration::from_secs(8), stdout.read_exact(&mut banner)).await??;
        if &banner != MAGIC {
            return Err(invalid());
        }
        let pending = Arc::new(Mutex::new(HashMap::<u64, oneshot::Sender<Frame>>::new()));
        let replies = pending.clone();
        tokio::spawn(async move {
            while let Ok(frame) = read_frame(&mut stdout, MAX_REPLY).await {
                if let Some(sender) = replies.lock().await.remove(&frame.0.id) {
                    let _ = sender.send(frame);
                }
            }
            replies.lock().await.clear();
        });
        Ok(Self { child, tx, pending })
    }
    async fn activate(&self) -> io::Result<()> {
        self.tx.lock().await.write_u8(1).await
    }
    async fn launch(image: &Path, first: bool) -> io::Result<Self> {
        let worker = Self::prepare(image, first).await?;
        worker.activate().await?;
        Ok(worker)
    }
    async fn call(&self, request: Request) -> io::Result<Response> {
        static ID: AtomicU64 = AtomicU64::new(1);
        let id = ID.fetch_add(1, Ordering::Relaxed);
        let (parts, body) = request.into_parts();
        let data = match to_bytes(body, MAX_MCP_BODY_BYTES).await {
            Ok(bytes) => bytes,
            Err(_) => return Ok(StatusCode::PAYLOAD_TOO_LARGE.into_response()),
        };
        let h = Head {
            id,
            method: parts.method.to_string(),
            uri: parts.uri.to_string(),
            status: 0,
            headers: headers(&parts.headers),
        };
        let (tx, rx) = oneshot::channel();
        self.pending.lock().await.insert(id, tx);
        if let Err(e) = write_frame(&mut *self.tx.lock().await, &h, &data).await {
            self.pending.lock().await.remove(&id);
            return Err(e);
        }
        let (reply, body) = rx.await.map_err(|_| invalid())?;
        let mut response = Response::builder().status(reply.status);
        for (k, v) in reply.headers {
            response = response.header(k, v);
        }
        response.body(Body::from(body)).map_err(|_| invalid())
    }
    async fn probe(&self, port: u16, key_file: &Path) -> io::Result<Value> {
        let host = format!("127.0.0.1:{port}");
        let req = Request::builder()
            .uri("/health")
            .header("host", &host)
            .body(Body::empty())
            .unwrap();
        let resp = self.call(req).await?;
        let health: Value = serde_json::from_slice(
            &to_bytes(resp.into_body(), 1024 * 1024)
                .await
                .map_err(|_| invalid())?,
        )?;
        if health["status"] != "ok" {
            return Err(invalid());
        }
        let key = std::fs::read_to_string(key_file)?;
        let init = json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{
            "protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"readiness","version":"1"}}});
        let req = Request::builder()
            .method("POST")
            .uri("/mcp")
            .header("host", host)
            .header("authorization", format!("Bearer {}", key.trim()))
            .header("accept", "application/json, text/event-stream")
            .header("content-type", "application/json")
            .body(Body::from(init.to_string()))
            .map_err(|_| invalid())?;
        let resp = self.call(req).await?;
        let reply: Value = serde_json::from_slice(
            &to_bytes(resp.into_body(), 1024 * 1024)
                .await
                .map_err(|_| invalid())?,
        )?;
        if reply["result"]["protocolVersion"] != "2025-11-25" {
            return Err(invalid());
        }
        Ok(health)
    }
}

type Gateway = Arc<RwLock<Backend>>;
async fn forward(State(gateway): State<Gateway>, req: Request) -> Response {
    // Finish submitted operations even if a client disconnects. A cancelled
    // pipe write could corrupt framing; a replay could execute a tool twice.
    tokio::spawn(async move {
        let running = gateway.read().await;
        running.call(req).await
    })
    .await
    .ok()
    .and_then(Result::ok)
    .unwrap_or_else(|| StatusCode::BAD_GATEWAY.into_response())
}

fn digest(data: &[u8]) -> String {
    use std::fmt::Write;
    Sha256::digest(data)
        .iter()
        .fold(String::with_capacity(64), |mut s, b| {
            write!(&mut s, "{b:02x}").unwrap();
            s
        })
}
struct Image {
    dir: tempfile::TempDir,
    hash: String,
}
impl Image {
    fn copy(root: &Path, relay: &Path) -> io::Result<Self> {
        let dir = tempfile::Builder::new()
            .prefix("worker-")
            .tempdir_in(relay)?;
        let bytes = std::fs::read(root.join("gemlatch.exe"))?;
        let hash = digest(&bytes);
        std::fs::write(dir.path().join("gemlatch.exe"), bytes)?;
        Ok(Self { dir, hash })
    }
    fn path(&self) -> PathBuf {
        self.dir.path().join("gemlatch.exe")
    }
}

struct Host {
    root: PathBuf,
    relay: PathBuf,
    port: u16,
    key: PathBuf,
    active: Image,
    health: Value,
    gateway: Gateway,
}
fn same_policy(old: &Value, new: &Value) -> bool {
    [
        "root",
        "delegate",
        "web_lead",
        "shell_exec",
        "read_image",
        "redaction",
        "fs_mode",
        "max_global_workers",
        "extra_read_roots_count",
        "tool_names",
        "unrestricted_fs",
    ]
    .iter()
    .all(|key| old[key] == new[key])
}
impl Host {
    async fn verify(&self, worker: &Backend) -> io::Result<Value> {
        let value = timeout(Duration::from_secs(4), worker.probe(self.port, &self.key)).await??;
        if !same_policy(&self.health, &value) {
            return Err(invalid());
        }
        Ok(value)
    }
    async fn switch(&mut self, pending: &Path, request: &str) -> io::Result<()> {
        // The installer controls only a digest and version, never an executable
        // path. A different or expired transaction must not activate this image.
        let parts: Vec<_> = request.split_whitespace().collect();
        if parts.len() != 4
            || parts[0] != std::process::id().to_string()
            || parts[1] != self.active.hash
            || self.health["delegate"] != false
            || self.health["web_lead"] != false
        {
            return Err(invalid());
        }
        let candidate = Image::copy(&self.root, &self.relay)?;
        if candidate.hash != parts[2] || candidate.hash == self.active.hash {
            return Err(invalid());
        }
        let mut green = Backend::prepare(&candidate.path(), false).await?;
        let gateway = self.gateway.clone();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(12);
        let mut backend = loop {
            if let Ok(lock) = gateway.try_write() {
                break lock;
            }
            if tokio::time::Instant::now() >= deadline {
                let _ = green.child.kill().await;
                return Err(io::ErrorKind::WouldBlock.into());
            }
            sleep(Duration::from_millis(25)).await;
        };
        let still_current =
            || std::fs::read_to_string(pending.join("switch")).is_ok_and(|r| r == request);
        if !still_current() {
            return Err(invalid());
        }
        let current = self.verify(&backend).await?;
        if current["active_task_id"] != Value::Null
            || current["in_flight_calls"] != 0
            || current["active_leases"]
                .as_array()
                .is_none_or(|a| !a.is_empty())
        {
            let _ = green.child.kill().await;
            return Err(io::ErrorKind::WouldBlock.into());
        }
        // No requests are in the old worker. Keep the listener and every
        // client keep-alive open while the workspace lock changes hands.
        backend.child.kill().await?;
        let result = async {
            *backend = green;
            backend.activate().await?;
            let next = self.verify(&backend).await?;
            if next["version"] != parts[3] {
                return Err(invalid());
            }
            for _ in 0..3 {
                sleep(Duration::from_millis(150)).await;
                self.verify(&backend).await?;
            }
            if !still_current() {
                return Err(invalid());
            }
            let ack = pending.join("accepted.tmp");
            std::fs::write(&ack, request)?;
            std::fs::rename(ack, pending.join("accepted"))?;
            for _ in 0..120 {
                if pending.join("committed").exists() || !still_current() {
                    if digest(&std::fs::read(self.root.join("gemlatch.exe"))?) == candidate.hash {
                        return Ok(next);
                    }
                    return Err(invalid());
                }
                sleep(Duration::from_millis(25)).await;
            }
            Err(invalid())
        }
        .await;
        match result {
            Ok(next) => {
                self.active = candidate;
                self.health = next;
                Ok(())
            }
            Err(err) => {
                let _ = backend.child.kill().await;
                *backend = Backend::launch(&self.active.path(), false).await?;
                self.verify(&backend).await?;
                Err(err)
            }
        }
    }
    async fn watch(mut self) -> io::Result<()> {
        let pending = self.root.join(".runtime/updates/pending");
        let mut failures = 0;
        let mut last = tokio::time::Instant::now();
        loop {
            sleep(Duration::from_millis(150)).await;
            if let Ok(r) = std::fs::read_to_string(pending.join("switch"))
                && !pending.join("committed").exists()
                && !pending.join("rejected").exists()
                && !pending.join("busy").exists()
                && let Err(err) = self.switch(&pending, &r).await
                && std::fs::read_to_string(pending.join("switch")).is_ok_and(|v| v == r)
            {
                let name = if err.kind() == io::ErrorKind::WouldBlock {
                    "busy"
                } else {
                    "rejected"
                };
                let _ = std::fs::write(pending.join(name), r);
            }
            if let Ok(mut backend) = self.gateway.try_write()
                && backend.child.try_wait()?.is_some()
            {
                if last.elapsed() > Duration::from_secs(60) {
                    failures = 0
                }
                last = tokio::time::Instant::now();
                failures += 1;
                if failures > 3 {
                    return Err(invalid());
                }
                *backend = Backend::launch(&self.active.path(), false).await?;
                self.verify(&backend).await?;
            }
        }
    }
}

pub(super) async fn serve(cli: Cli) -> AppResult<()> {
    if cli.host != "127.0.0.1" || cli.port == 0 || cli.root.is_none() {
        return Err(invalid().into());
    }
    let exe = std::env::current_exe()?;
    let relay = exe.parent().ok_or_else(invalid)?.to_path_buf();
    let root = installation(&relay, false)?;
    let key = cli.key_file.ok_or_else(invalid)?;
    if !super::same_key_path(&key, &root.join(".runtime/secret.key"))
        || !cli
            .allowlist
            .is_some_and(|p| super::same_key_path(&p, &root.join("allowlist.toml")))
    {
        return Err(invalid().into());
    }
    let socket = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, cli.port)).await?;
    let active = Image::copy(&root, &relay)?;
    let worker = Backend::launch(&active.path(), true).await?;
    let health = timeout(Duration::from_secs(10), worker.probe(cli.port, &key)).await??;
    let gateway = Arc::new(RwLock::new(worker));
    let app = Router::new().fallback(forward).with_state(gateway.clone());
    let host = Host {
        root,
        relay,
        key,
        port: cli.port,
        active,
        health,
        gateway,
    };
    tokio::select! {
        result=axum::serve(socket,app).into_future()=>result?,
        result=host.watch()=>result?,
        _=tokio::signal::ctrl_c()=>{}
    }
    Ok(())
}
