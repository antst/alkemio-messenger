use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use amsg_auth::OidcConfig;
use amsg_cli::file_store::{FileSecureStore, ProfileBinding, ProfileLock};
use amsg_cli::harness::{LiveE2eConfig, default_graphql_url, default_server_name, run_live_e2e};
use amsg_cli::loopback::LoopbackCallbackServer;
use amsg_core::{CoreEvent, EngineConfig, MessengerEngine};
use amsg_domain::{
    ActorId, ChatFilter, DomainError, DomainResult, Mentions, MessageBody, MessageId, RoomId,
    SendState,
};
use url::Url;
use uuid::Uuid;

#[derive(Debug, Clone)]
struct CliGlobals {
    homeserver_url: Url,
    graphql_url: Url,
    server_name: String,
    client_id: String,
    data_dir: PathBuf,
}

impl CliGlobals {
    fn binding(&self) -> ProfileBinding {
        ProfileBinding {
            homeserver_url: self.homeserver_url.to_string(),
            graphql_url: self.graphql_url.to_string(),
            server_name: self.server_name.clone(),
            client_id: self.client_id.clone(),
        }
    }
}

#[tokio::main]
async fn main() {
    if let Err(err) = run().await {
        eprintln!("error: {err}");
        std::process::exit(1);
    }
}

async fn run() -> DomainResult<()> {
    let raw_args: Vec<String> = std::env::args().skip(1).collect();
    let (globals, rest) = parse_globals(&raw_args)?;

    let Some((cmd, cmd_args)) = rest.split_first() else {
        print_usage();
        return Ok(());
    };

    match cmd.as_str() {
        "help" | "-h" | "--help" => {
            print_usage();
            Ok(())
        }
        "login" => cmd_login(globals, cmd_args).await,
        "whoami" => cmd_whoami(globals).await,
        "sync" => cmd_sync(globals, cmd_args).await,
        "rooms" => cmd_rooms(globals).await,
        "timeline" => cmd_timeline(globals, cmd_args).await,
        "send" => cmd_send(globals, cmd_args).await,
        "create-dm" => cmd_create_dm(globals, cmd_args).await,
        "create-group" => cmd_create_group(globals, cmd_args).await,
        "search" => cmd_search(globals, cmd_args).await,
        "logout" => cmd_logout(globals).await,
        "e2e-headless" => cmd_e2e_headless(globals, cmd_args).await,
        other => Err(DomainError::InvalidConfig(format!(
            "unknown subcommand '{other}'. Run `amsg-cli help` for usage."
        ))),
    }
}

fn parse_globals(args: &[String]) -> DomainResult<(CliGlobals, Vec<String>)> {
    let mut homeserver_raw = std::env::var("AMSG_HOMESERVER_URL")
        .unwrap_or_else(|_| "http://localhost:3620".to_string());
    let mut graphql_raw = std::env::var("AMSG_GRAPHQL_URL").ok();
    let mut server_name = std::env::var("AMSG_SERVER_NAME").ok();
    let mut client_id =
        std::env::var("AMSG_OAUTH_CLIENT_ID").unwrap_or_else(|_| "alkemio-messenger".to_string());
    let mut data_dir = std::env::var("AMSG_DATA_DIR")
        .ok()
        .map(PathBuf::from)
        .unwrap_or_else(default_data_dir);

    let mut rest = Vec::new();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--homeserver" => {
                i += 1;
                homeserver_raw = require_value(args, i, "--homeserver")?;
            }
            "--graphql" => {
                i += 1;
                graphql_raw = Some(require_value(args, i, "--graphql")?);
            }
            "--server-name" => {
                i += 1;
                server_name = Some(require_value(args, i, "--server-name")?);
            }
            "--client-id" => {
                i += 1;
                client_id = require_value(args, i, "--client-id")?;
            }
            "--data-dir" => {
                i += 1;
                data_dir = PathBuf::from(require_value(args, i, "--data-dir")?);
            }
            _ => {
                rest.extend_from_slice(&args[i..]);
                break;
            }
        }
        i += 1;
    }

    let homeserver_url = Url::parse(&homeserver_raw).map_err(|e| {
        DomainError::InvalidConfig(format!("invalid --homeserver {homeserver_raw}: {e}"))
    })?;
    let graphql_url = match graphql_raw {
        Some(raw) => Url::parse(&raw)
            .map_err(|e| DomainError::InvalidConfig(format!("invalid --graphql {raw}: {e}")))?,
        None => default_graphql_url(&homeserver_url)?,
    };
    let server_name = match server_name {
        Some(s) if !s.trim().is_empty() => s,
        _ => default_server_name(&homeserver_url)?,
    };

    Ok((
        CliGlobals {
            homeserver_url,
            graphql_url,
            server_name,
            client_id,
            data_dir,
        },
        rest,
    ))
}

fn default_data_dir() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join(".local")
        .join("share")
        .join("amsg-cli")
}

fn require_value(args: &[String], idx: usize, flag: &str) -> DomainResult<String> {
    args.get(idx)
        .cloned()
        .ok_or_else(|| DomainError::InvalidConfig(format!("missing value for {flag}")))
}

struct LockedProfile {
    _lock: ProfileLock,
    store: Arc<FileSecureStore>,
    engine: MessengerEngine,
}

fn build_locked_engine(globals: &CliGlobals, redirect_uri: Url) -> DomainResult<LockedProfile> {
    let lock = ProfileLock::acquire(&globals.data_dir)?;
    let store = Arc::new(FileSecureStore::new(globals.data_dir.join("secrets.json"))?);
    let engine = MessengerEngine::new(
        EngineConfig::new(
            globals.homeserver_url.clone(),
            globals.graphql_url.clone(),
            globals.server_name.clone(),
            globals.data_dir.clone(),
            OidcConfig {
                client_id: globals.client_id.clone(),
                redirect_uri,
                audiences: Vec::new(),
            },
        ),
        store.clone(),
    )?;
    Ok(LockedProfile {
        _lock: lock,
        store,
        engine,
    })
}

async fn restore_locked_engine(globals: &CliGlobals) -> DomainResult<LockedProfile> {
    let redirect =
        Url::parse("http://127.0.0.1/callback").expect("valid default loopback redirect");
    let profile = build_locked_engine(globals, redirect)?;

    // Reject cross-server/client mismatches BEFORE restoring or making any HTTP call so a
    // saved bearer token can never be sent to a different `--homeserver` or `--graphql` URL.
    profile.store.verify_binding(&globals.binding())?;

    let Some(session) = profile.engine.restore_session().await? else {
        return Err(DomainError::Unauthenticated(
            "no saved session found — run `amsg-cli login` first".into(),
        ));
    };

    if session.homeserver_url != globals.homeserver_url
        || session.graphql_url != globals.graphql_url
        || session.server_name != globals.server_name
    {
        return Err(DomainError::InvalidConfig(
            "saved session server metadata does not match CLI flags; log out or use a separate --data-dir"
                .into(),
        ));
    }

    Ok(profile)
}

async fn cmd_login(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let mut timeout_secs: u64 = 180;
    let mut i = 0;
    while i < args.len() {
        if args[i] == "--timeout-secs" {
            i += 1;
            let raw = require_value(args, i, "--timeout-secs")?;
            timeout_secs = raw.parse().map_err(|_| {
                DomainError::InvalidConfig(format!("invalid --timeout-secs: {raw}"))
            })?;
        } else {
            return Err(DomainError::InvalidConfig(format!(
                "unexpected login argument: {}",
                args[i]
            )));
        }
        i += 1;
    }

    let loopback = LoopbackCallbackServer::bind().await?;
    let redirect_uri = loopback.redirect_uri().clone();
    let profile = build_locked_engine(&globals, redirect_uri)?;
    let auth_req = profile.engine.begin_login().await?;

    println!("Open this URL in your browser to sign in:");
    println!("  {}", auth_req.authorize_url);
    println!(
        "Waiting for callback on {} (timeout {}s)...",
        loopback.redirect_uri(),
        timeout_secs
    );

    let cb = loopback
        .wait_for_callback(&auth_req.state, Duration::from_secs(timeout_secs))
        .await?;
    let session = profile.engine.complete_login(&cb.code, &cb.state).await?;
    profile.store.save_binding(&globals.binding())?;

    println!("Signed in successfully:");
    println!("  actor_id:       {}", session.actor_id.0);
    println!("  matrix_user_id: {}", session.matrix_user_id);
    println!("  device_id:      {}", session.device_id.as_str());
    println!(
        "  refresh_token:  {}",
        if session.refresh_token.is_some() {
            "present"
        } else {
            "none"
        }
    );
    Ok(())
}

async fn cmd_whoami(globals: CliGlobals) -> DomainResult<()> {
    let profile = restore_locked_engine(&globals).await?;
    let viewer = profile.engine.viewer().await?;
    println!("actor_id:               {}", viewer.actor_id.0);
    println!("matrix_user_id:         {}", viewer.matrix_user_id);
    println!("unread_notifications:   {}", viewer.unread_notifications);
    println!("second_factor_required: {}", viewer.second_factor_required);
    Ok(())
}

async fn cmd_sync(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let mut seconds: Option<u64> = None;
    let mut i = 0;
    while i < args.len() {
        if args[i] == "--seconds" {
            i += 1;
            let raw = require_value(args, i, "--seconds")?;
            seconds =
                Some(raw.parse().map_err(|_| {
                    DomainError::InvalidConfig(format!("invalid --seconds: {raw}"))
                })?);
        } else {
            return Err(DomainError::InvalidConfig(format!(
                "unexpected sync argument: {}",
                args[i]
            )));
        }
        i += 1;
    }

    let profile = restore_locked_engine(&globals).await?;
    let mut events = profile.engine.subscribe();
    profile.engine.start_sync().await?;
    println!("Sliding Sync started (press Ctrl-C to stop)...");

    let deadline = seconds.map(|s| tokio::time::Instant::now() + Duration::from_secs(s));
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => {
                println!("Stopping sync...");
                break;
            }
            _ = async {
                match deadline {
                    Some(d) => tokio::time::sleep_until(d).await,
                    None => std::future::pending::<()>().await,
                }
            } => {
                println!("Sync duration elapsed.");
                break;
            }
            ev = events.recv() => match ev {
                Ok(CoreEvent::SyncStatusChanged(st)) => println!("[sync] status={st:?}"),
                Ok(CoreEvent::RoomsUpdated(rooms)) => println!("[sync] rooms_updated count={}", rooms.len()),
                Ok(CoreEvent::TimelineUpdated { room_id }) => println!("[sync] timeline_updated room={}", room_id.0),
                Ok(CoreEvent::OutboxUpdated { room_id }) => println!("[sync] outbox_updated room={}", room_id.0),
                Ok(CoreEvent::CallStateChanged { room_id, active }) => println!("[sync] call room={} active={active}", room_id.0),
                Ok(CoreEvent::Error { message }) => eprintln!("[sync] error: {message}"),
                Ok(_) => {}
                Err(tokio::sync::broadcast::error::RecvError::Lagged(n)) => eprintln!("[sync] lagged {n} events"),
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    }

    profile.engine.stop_sync().await;
    Ok(())
}

async fn cmd_rooms(globals: CliGlobals) -> DomainResult<()> {
    let profile = restore_locked_engine(&globals).await?;
    let rooms = profile
        .engine
        .cached_conversations(&ChatFilter::All, false)?;
    if rooms.is_empty() {
        println!("No cached rooms. Run `amsg-cli sync --seconds 5` first.");
        return Ok(());
    }
    for r in rooms {
        println!(
            "{} | {:?} | unread={} | pinned={} | {} | last={:?}",
            r.id.0,
            r.kind,
            r.unread_count,
            r.is_pinned,
            r.title,
            r.last_message_preview.as_deref().unwrap_or("")
        );
    }
    Ok(())
}

async fn cmd_timeline(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let room_raw = args.first().ok_or_else(|| {
        DomainError::InvalidConfig("usage: amsg-cli timeline <room-uuid> [--limit N]".into())
    })?;
    let room_id = RoomId(parse_uuid(room_raw, "room_id")?);
    let mut limit: u32 = 30;
    if args.len() >= 3 && args[1] == "--limit" {
        limit = args[2]
            .parse()
            .map_err(|_| DomainError::InvalidConfig("invalid --limit".into()))?;
    }

    let profile = restore_locked_engine(&globals).await?;
    let page = profile
        .engine
        .fetch_room_history(room_id, None, limit)
        .await?;
    for item in page.items {
        println!(
            "{} | sender={} | ts={} | {:?}",
            item.id.0, item.sender_id.0, item.timestamp_ms, item.content
        );
    }
    Ok(())
}

async fn cmd_send(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    if args.len() < 2 {
        return Err(DomainError::InvalidConfig(
            "usage: amsg-cli send <room-uuid> <text> [--reply-to <event-uuid>] [--thread-root <event-uuid>]"
                .into(),
        ));
    }
    let room_id = RoomId(parse_uuid(&args[0], "room_id")?);
    let text = args[1].clone();
    let mut reply_to = None;
    let mut thread_root = None;
    let mut i = 2;
    while i < args.len() {
        match args[i].as_str() {
            "--reply-to" => {
                i += 1;
                reply_to = Some(MessageId(parse_uuid(
                    &require_value(args, i, "--reply-to")?,
                    "reply_to",
                )?));
            }
            "--thread-root" => {
                i += 1;
                thread_root = Some(MessageId(parse_uuid(
                    &require_value(args, i, "--thread-root")?,
                    "thread_root",
                )?));
            }
            other => {
                return Err(DomainError::InvalidConfig(format!(
                    "unexpected send argument: {other}"
                )));
            }
        }
        i += 1;
    }

    let profile = restore_locked_engine(&globals).await?;
    let mut events = profile.engine.subscribe();
    let body = MessageBody {
        plain: text,
        html: None,
        mentions: Mentions::default(),
    };
    let item = profile
        .engine
        .enqueue_text_message(room_id, body, reply_to, thread_root)
        .await?;

    // Wait for the outbox worker to report terminal delivery outcome for this room.
    let wait_res = tokio::time::timeout(Duration::from_secs(15), async {
        loop {
            match events.recv().await {
                Ok(CoreEvent::OutboxUpdated { room_id: ev_room })
                | Ok(CoreEvent::TimelineUpdated { room_id: ev_room })
                    if ev_room == room_id =>
                {
                    let timeline = profile.engine.cached_timeline(room_id, None, 50)?;
                    match timeline.iter().find(|m| m.id == item.local_echo_id) {
                        None => return Ok(SendState::Sent),
                        Some(echo) if echo.send_state == SendState::Failed => {
                            return Ok(SendState::Failed);
                        }
                        Some(_) => continue,
                    }
                }
                Ok(_) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                    return Ok(SendState::LocalEcho);
                }
            }
        }
    })
    .await;

    match wait_res {
        Ok(Ok(SendState::Sent)) => {
            println!("Delivered message txn_id={}", item.txn_id);
            Ok(())
        }
        Ok(Ok(SendState::Failed)) => Err(DomainError::Unavailable(format!(
            "message txn_id={} failed delivery (persisted in local outbox)",
            item.txn_id
        ))),
        Ok(Ok(SendState::LocalEcho)) | Err(_) => {
            println!(
                "Queued durably in local outbox txn_id={} (delivery still pending)",
                item.txn_id
            );
            Ok(())
        }
        Ok(Err(err)) => Err(err),
    }
}

async fn cmd_create_dm(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let peer_raw = args.first().ok_or_else(|| {
        DomainError::InvalidConfig("usage: amsg-cli create-dm <peer-uuid>".into())
    })?;
    let peer = ActorId(parse_uuid(peer_raw, "peer_id")?);
    let profile = restore_locked_engine(&globals).await?;
    let room_id = profile.engine.create_direct(peer).await?;
    println!("Created DM room_id={}", room_id.0);
    Ok(())
}

async fn cmd_create_group(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let name = args.first().ok_or_else(|| {
        DomainError::InvalidConfig("usage: amsg-cli create-group <name> [member-uuid...]".into())
    })?;
    let mut members = Vec::new();
    for raw in &args[1..] {
        members.push(ActorId(parse_uuid(raw, "member_id")?));
    }
    let profile = restore_locked_engine(&globals).await?;
    let room_id = profile
        .engine
        .create_group(Some(name.as_str()), None, &members, None)
        .await?;
    println!("Created group room_id={}", room_id.0);
    Ok(())
}

async fn cmd_search(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let query = args
        .first()
        .ok_or_else(|| DomainError::InvalidConfig("usage: amsg-cli search <query>".into()))?;
    let profile = restore_locked_engine(&globals).await?;
    let res = profile
        .engine
        .search_messages(query, None, 20, None)
        .await?;
    for hit in res.hits {
        println!(
            "room={} event={} rank={:.2} | {:?}",
            hit.room_id.0, hit.message.id.0, hit.rank, hit.message.content
        );
    }
    Ok(())
}

async fn cmd_logout(globals: CliGlobals) -> DomainResult<()> {
    let profile = restore_locked_engine(&globals).await?;
    profile.engine.logout().await?;
    profile.store.clear_binding()?;
    println!("Logged out cleanly.");
    Ok(())
}

async fn cmd_e2e_headless(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let mut email = std::env::var("AMSG_LIVE_EMAIL").unwrap_or_else(|_| "admin@alkem.io".into());
    let mut password = std::env::var("AMSG_LIVE_PASSWORD").ok();
    let mut test_push = true;
    let mut timeout_secs: u64 = 30;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--email" => {
                i += 1;
                email = require_value(args, i, "--email")?;
            }
            "--password" => {
                i += 1;
                password = Some(require_value(args, i, "--password")?);
            }
            "--no-push" => {
                test_push = false;
            }
            "--timeout-secs" => {
                i += 1;
                let raw = require_value(args, i, "--timeout-secs")?;
                timeout_secs = raw.parse().map_err(|_| {
                    DomainError::InvalidConfig(format!("invalid --timeout-secs: {raw}"))
                })?;
            }
            other => {
                return Err(DomainError::InvalidConfig(format!(
                    "unexpected e2e-headless argument: {other}"
                )));
            }
        }
        i += 1;
    }

    let password = password.ok_or_else(|| {
        DomainError::InvalidConfig(
            "missing --password (or AMSG_LIVE_PASSWORD env var) for e2e-headless".into(),
        )
    })?;

    let run_dir = std::env::temp_dir().join(format!("amsg-e2e-{}", Uuid::new_v4()));
    let report = run_live_e2e(LiveE2eConfig {
        homeserver_url: globals.homeserver_url,
        graphql_url: globals.graphql_url,
        server_name: globals.server_name,
        client_id: globals.client_id,
        email,
        password,
        data_dir: run_dir.clone(),
        test_push,
        timeout: Duration::from_secs(timeout_secs),
    })
    .await;
    let _ = std::fs::remove_dir_all(&run_dir);

    let report = report?;
    println!(
        "{}",
        serde_json::to_string_pretty(&report)
            .map_err(|e| DomainError::Protocol(format!("serialize report: {e}")))?
    );
    Ok(())
}

fn parse_uuid(raw: &str, label: &str) -> DomainResult<Uuid> {
    Uuid::parse_str(raw).map_err(|_| DomainError::InvalidId(format!("invalid {label} UUID: {raw}")))
}

fn print_usage() {
    println!(
        "amsg-cli — Alkemio Messenger live server-go harness & interactive CLI

GLOBAL OPTIONS (or env vars):
  --homeserver <url>     Homeserver base URL (AMSG_HOMESERVER_URL, default http://localhost:3620)
  --graphql <url>        GraphQL endpoint (AMSG_GRAPHQL_URL, default <homeserver>/graphql)
  --server-name <host>   Matrix server name (AMSG_SERVER_NAME, default derived from homeserver)
  --client-id <id>       OAuth client_id (AMSG_OAUTH_CLIENT_ID, default alkemio-messenger)
  --data-dir <path>      Session & SQLite cache dir (AMSG_DATA_DIR, default ~/.local/share/amsg-cli)

SUBCOMMANDS:
  login [--timeout-secs N]
  whoami
  sync [--seconds N]
  rooms
  timeline <room-uuid> [--limit N]
  send <room-uuid> <text> [--reply-to <event-uuid>] [--thread-root <event-uuid>]
  create-dm <peer-uuid>
  create-group <name> [member-uuid...]
  search <query>
  logout
  e2e-headless --email <email> --password <password> [--no-push] [--timeout-secs N]"
    );
}
