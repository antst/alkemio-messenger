use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use alkemio_auth::OidcConfig;
use alkemio_cli::file_store::{FileSecureStore, ProfileBinding, ProfileLock};
use alkemio_cli::harness::{
    LiveE2eConfig, LiveTwoPartyE2eConfig, default_graphql_url, default_server_name,
    logout_with_retry, run_live_e2e, run_live_two_party_e2e,
};
use alkemio_cli::loopback::LoopbackCallbackServer;
use alkemio_core::{CoreEvent, EngineConfig, MessengerEngine};
use alkemio_domain::{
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

fn main() {
    let raw_args: Vec<String> = std::env::args().skip(1).collect();
    let (globals, rest) = match parse_globals(&raw_args) {
        Ok(parsed) => parsed,
        Err(err) => {
            eprintln!("error: {err}");
            std::process::exit(1);
        }
    };

    let Some((cmd, cmd_args)) = rest.split_first() else {
        print_usage();
        return;
    };

    if matches!(cmd.as_str(), "help" | "-h" | "--help") {
        print_usage();
        return;
    }

    // Acquire the OS profile lock OUTSIDE the Tokio runtime for every profile-touching
    // subcommand so the lock is NEVER released until AFTER `drop(rt)` shuts down all
    // detached background tasks (including any in-flight `TokenManager` refresh write).
    let needs_profile_lock = !matches!(cmd.as_str(), "e2e-headless" | "e2e-two-party");
    let _profile_lock = if needs_profile_lock {
        match ProfileLock::acquire(&globals.data_dir) {
            Ok(lock) => Some(lock),
            Err(err) => {
                eprintln!("error: {err}");
                std::process::exit(1);
            }
        }
    } else {
        None
    };

    let rt = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(err) => {
            eprintln!("error: build tokio runtime: {err}");
            std::process::exit(1);
        }
    };

    let result = rt.block_on(dispatch(globals, cmd, cmd_args));
    rt.shutdown_timeout(Duration::from_secs(10));

    // Keep `_profile_lock` open until process termination (`process::exit`) so the OS kernel
    // releases the advisory file lock ONLY after every thread in this process (including any
    // blocking `sync_all()` / `rename()` worker that outlived `shutdown_timeout`) has exited.
    let exit_code = match result {
        Ok(()) => 0,
        Err(err) => {
            eprintln!("error: {err}");
            1
        }
    };
    std::mem::forget(_profile_lock);
    std::process::exit(exit_code);
}

async fn dispatch(globals: CliGlobals, cmd: &str, cmd_args: &[String]) -> DomainResult<()> {
    match cmd {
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
        "e2e-two-party" => cmd_e2e_two_party(globals, cmd_args).await,
        other => Err(DomainError::InvalidConfig(format!(
            "unknown subcommand '{other}'. Run `alkemio help` for usage."
        ))),
    }
}

fn env_var_with_legacy(primary: &str, legacy: &str) -> Option<String> {
    std::env::var(primary)
        .ok()
        .or_else(|| std::env::var(legacy).ok())
}

fn parse_globals(args: &[String]) -> DomainResult<(CliGlobals, Vec<String>)> {
    let mut homeserver_raw = env_var_with_legacy("ALKEMIO_HOMESERVER_URL", "AMSG_HOMESERVER_URL")
        .unwrap_or_else(|| "http://localhost:3620".to_string());
    let mut graphql_raw = env_var_with_legacy("ALKEMIO_GRAPHQL_URL", "AMSG_GRAPHQL_URL");
    let mut server_name = env_var_with_legacy("ALKEMIO_SERVER_NAME", "AMSG_SERVER_NAME");
    let mut client_id = env_var_with_legacy("ALKEMIO_OAUTH_CLIENT_ID", "AMSG_OAUTH_CLIENT_ID")
        .unwrap_or_else(|| "alkemio-messenger".to_string());
    let mut data_dir = env_var_with_legacy("ALKEMIO_DATA_DIR", "AMSG_DATA_DIR")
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
    let base = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir);
    resolve_default_data_dir(&base)
}

/// Uses `<home>/.local/share/alkemio` for new installs, while preserving discovery of an
/// existing legacy `<home>/.local/share/amsg-cli` profile whenever the new directory has
/// no `secrets.json` yet (even if it already exists with only lock files). Explicit
/// `--data-dir` (or `ALKEMIO_DATA_DIR` / `AMSG_DATA_DIR`) always wins.
fn resolve_default_data_dir(home: &std::path::Path) -> PathBuf {
    let share = home.join(".local").join("share");
    let current = share.join("alkemio");
    let legacy = share.join("amsg-cli");
    if !current.join("secrets.json").exists() && legacy.join("secrets.json").exists() {
        legacy
    } else {
        current
    }
}

fn require_value(args: &[String], idx: usize, flag: &str) -> DomainResult<String> {
    args.get(idx)
        .cloned()
        .ok_or_else(|| DomainError::InvalidConfig(format!("missing value for {flag}")))
}

struct ProfileContext {
    store: Arc<FileSecureStore>,
    engine: MessengerEngine,
}

async fn finish_with_shutdown<T>(
    engine: &MessengerEngine,
    primary: DomainResult<T>,
) -> DomainResult<T> {
    let shutdown_res = engine.shutdown().await;
    match (primary, shutdown_res) {
        (Ok(val), Ok(())) => Ok(val),
        (Ok(_), Err(shutdown_err)) => Err(DomainError::Storage(format!(
            "command succeeded, but persisting rotated credentials failed during shutdown: {shutdown_err}"
        ))),
        (Err(primary_err), Ok(())) => Err(primary_err),
        (Err(primary_err), Err(shutdown_err)) => Err(DomainError::Storage(format!(
            "{primary_err}; additionally, persisting rotated credentials failed during shutdown: {shutdown_err}"
        ))),
    }
}

fn build_profile(globals: &CliGlobals, redirect_uri: Url) -> DomainResult<ProfileContext> {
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
    Ok(ProfileContext { store, engine })
}

async fn restore_profile(globals: &CliGlobals) -> DomainResult<(ProfileContext, String)> {
    let redirect =
        Url::parse("http://127.0.0.1/callback").expect("valid default loopback redirect");
    let profile = build_profile(globals, redirect)?;

    // Reject cross-server/client mismatches BEFORE restoring or making any HTTP call so a
    // saved bearer token can never be sent to a different `--homeserver` or `--graphql` URL.
    profile.store.verify_binding(&globals.binding())?;

    let Some(session) = profile.engine.restore_session().await? else {
        return Err(DomainError::Unauthenticated(
            "no saved session found — run `alkemio login` first".into(),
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

    let device_id = session.device_id.as_str().to_string();
    Ok((profile, device_id))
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
    let profile = build_profile(&globals, redirect_uri)?;
    profile
        .store
        .verify_binding_if_present(&globals.binding())?;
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
    let session = finish_with_shutdown(
        &profile.engine,
        profile.engine.complete_login(&cb.code, &cb.state).await,
    )
    .await?;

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
    let (profile, _) = restore_profile(&globals).await?;
    let viewer = finish_with_shutdown(&profile.engine, profile.engine.viewer().await).await?;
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

    let (profile, _) = restore_profile(&globals).await?;
    let mut events = profile.engine.try_subscribe()?;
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

    profile.engine.shutdown().await?;
    Ok(())
}

async fn cmd_rooms(globals: CliGlobals) -> DomainResult<()> {
    let (profile, _) = restore_profile(&globals).await?;
    let rooms = finish_with_shutdown(
        &profile.engine,
        profile.engine.cached_conversations(&ChatFilter::All, false),
    )
    .await?;
    if rooms.is_empty() {
        println!("No cached rooms. Run `alkemio sync --seconds 5` first.");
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
        DomainError::InvalidConfig("usage: alkemio timeline <room-uuid> [--limit N]".into())
    })?;
    let room_id = RoomId(parse_uuid(room_raw, "room_id")?);
    let mut limit: u32 = 30;
    if args.len() >= 3 && args[1] == "--limit" {
        limit = args[2]
            .parse()
            .map_err(|_| DomainError::InvalidConfig("invalid --limit".into()))?;
    }

    let (profile, _) = restore_profile(&globals).await?;
    let page = finish_with_shutdown(
        &profile.engine,
        profile
            .engine
            .fetch_room_history(room_id, None, limit)
            .await,
    )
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
            "usage: alkemio send <room-uuid> <text> [--reply-to <event-uuid>] [--thread-root <event-uuid>]"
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

    let (profile, _) = restore_profile(&globals).await?;
    // Subscribe BEFORE enqueueing so a wake-thread creation failure aborts cleanly without
    // durably queueing a message or hiding a queued transaction ID from the caller.
    let mut events = match profile.engine.try_subscribe() {
        Ok(rx) => rx,
        Err(err) => {
            return finish_with_shutdown(&profile.engine, Err(err)).await;
        }
    };
    let body = MessageBody {
        plain: text,
        html: None,
        mentions: Mentions::default(),
    };
    let item = match profile
        .engine
        .enqueue_text_message(room_id, body, reply_to, thread_root)
        .await
    {
        Ok(item) => item,
        Err(err) => {
            return finish_with_shutdown(&profile.engine, Err(err)).await;
        }
    };
    // Drain any synchronous enqueue notification so the loop reacts to worker updates.
    while events.try_recv().is_ok() {}

    // Give the background outbox worker a chance to flush and check for immediate failures,
    // without falsely claiming delivery when the projection page is truncated.
    const PROBE_LIMIT: usize = 500;
    let lookup_echo = || -> DomainResult<(Option<SendState>, bool)> {
        let items = match thread_root {
            Some(root_id) => profile
                .engine
                .cached_thread(room_id, root_id, PROBE_LIMIT)?,
            None => profile.engine.cached_timeline(room_id, None, PROBE_LIMIT)?,
        };
        let truncated = items.len() >= PROBE_LIMIT;
        let state = items
            .iter()
            .find(|m| m.id == item.local_echo_id)
            .map(|m| m.send_state);
        Ok((state, truncated))
    };

    let wait_res = tokio::time::timeout(Duration::from_secs(15), async {
        loop {
            match lookup_echo()? {
                (Some(SendState::Failed), _) => return Ok(Some(SendState::Failed)),
                (Some(SendState::Sent), _) => return Ok(Some(SendState::Sent)),
                (None, false) => return Ok(Some(SendState::Sent)),
                (None, true) => return Ok(None),
                (Some(SendState::LocalEcho), _) => {}
            }
            match events.recv().await {
                Ok(CoreEvent::OutboxUpdated { room_id: ev_room }) if ev_room == room_id => {}
                Ok(_) => {}
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                Err(tokio::sync::broadcast::error::RecvError::Closed) => return Ok(None),
            }
        }
    })
    .await;

    let send_outcome: DomainResult<()> = match wait_res {
        Ok(Ok(Some(SendState::Sent))) => {
            println!("Delivered message txn_id={}", item.txn_id);
            Ok(())
        }
        Ok(Ok(Some(SendState::Failed))) => Err(DomainError::Unavailable(format!(
            "message txn_id={} failed delivery (persisted in local outbox)",
            item.txn_id
        ))),
        Ok(Ok(_)) | Err(_) => {
            println!(
                "Queued durably in local outbox txn_id={} (delivery unconfirmed/pending)",
                item.txn_id
            );
            Ok(())
        }
        Ok(Err(err)) => Err(err),
    };
    finish_with_shutdown(&profile.engine, send_outcome).await
}

async fn cmd_create_dm(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let peer_raw = args
        .first()
        .ok_or_else(|| DomainError::InvalidConfig("usage: alkemio create-dm <peer-uuid>".into()))?;
    let peer = ActorId(parse_uuid(peer_raw, "peer_id")?);
    let (profile, _) = restore_profile(&globals).await?;
    let room_id =
        finish_with_shutdown(&profile.engine, profile.engine.create_direct(peer).await).await?;
    println!("Created DM room_id={}", room_id.0);
    Ok(())
}

async fn cmd_create_group(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let name = args.first().ok_or_else(|| {
        DomainError::InvalidConfig("usage: alkemio create-group <name> [member-uuid...]".into())
    })?;
    let mut members = Vec::new();
    for raw in &args[1..] {
        members.push(ActorId(parse_uuid(raw, "member_id")?));
    }
    let (profile, _) = restore_profile(&globals).await?;
    let room_id = finish_with_shutdown(
        &profile.engine,
        profile
            .engine
            .create_group(Some(name.as_str()), None, &members, None)
            .await,
    )
    .await?;
    println!("Created group room_id={}", room_id.0);
    Ok(())
}

async fn cmd_search(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let query = args
        .first()
        .ok_or_else(|| DomainError::InvalidConfig("usage: alkemio search <query>".into()))?;
    let (profile, _) = restore_profile(&globals).await?;
    let res = finish_with_shutdown(
        &profile.engine,
        profile.engine.search_messages(query, None, 20, None).await,
    )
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
    let (profile, device_id) = restore_profile(&globals).await?;
    let res = logout_with_retry(&profile.engine).await.map_err(|err| {
        DomainError::Unavailable(format!(
            "local credentials cleared, but remote revocation failed after retries for device_id={device_id} ({err}); revoke this device via account management if needed"
        ))
    });
    finish_with_shutdown(&profile.engine, res).await?;
    println!("Logged out cleanly.");
    Ok(())
}

async fn cmd_e2e_headless(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let mut email = env_var_with_legacy("ALKEMIO_LIVE_EMAIL", "AMSG_LIVE_EMAIL")
        .unwrap_or_else(|| "admin@alkem.io".into());
    let mut password = env_var_with_legacy("ALKEMIO_LIVE_PASSWORD", "AMSG_LIVE_PASSWORD");
    let mut test_push = env_var_with_legacy("ALKEMIO_LIVE_TEST_PUSH", "AMSG_LIVE_TEST_PUSH")
        .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));
    let mut disposable_push_account_confirmed = env_var_with_legacy(
        "ALKEMIO_LIVE_DISPOSABLE_PUSH_ACCOUNT",
        "AMSG_LIVE_DISPOSABLE_PUSH_ACCOUNT",
    )
    .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));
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
            "--test-push" => {
                test_push = true;
            }
            "--disposable-push-account" => {
                disposable_push_account_confirmed = true;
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
            "missing --password (or ALKEMIO_LIVE_PASSWORD env var) for e2e-headless".into(),
        )
    })?;

    let run_dir = std::env::temp_dir().join(format!("alkemio-e2e-{}", Uuid::new_v4()));
    let report = run_live_e2e(LiveE2eConfig {
        homeserver_url: globals.homeserver_url,
        graphql_url: globals.graphql_url,
        server_name: globals.server_name,
        client_id: globals.client_id,
        email,
        password,
        data_dir: run_dir.clone(),
        test_push,
        disposable_push_account_confirmed,
        timeout: Duration::from_secs(timeout_secs),
    })
    .await;

    match report {
        Ok(report) => {
            let _ = std::fs::remove_dir_all(&run_dir);
            println!(
                "{}",
                serde_json::to_string_pretty(&report)
                    .map_err(|e| DomainError::Protocol(format!("serialize report: {e}")))?
            );
            Ok(())
        }
        Err(err) => {
            // Only remove the temporary directory when remote cleanup did not fail.
            if !err.to_string().contains("remote logout cleanup") {
                let _ = std::fs::remove_dir_all(&run_dir);
            } else {
                eprintln!(
                    "note: preserved temp run directory at {} for diagnostics",
                    run_dir.display()
                );
            }
            Err(err)
        }
    }
}

async fn cmd_e2e_two_party(globals: CliGlobals, args: &[String]) -> DomainResult<()> {
    let mut alice_email = std::env::var("ALKEMIO_LIVE_ALICE_EMAIL").ok();
    let mut alice_password = std::env::var("ALKEMIO_LIVE_ALICE_PASSWORD").ok();
    let mut bob_email = std::env::var("ALKEMIO_LIVE_BOB_EMAIL").ok();
    let mut bob_password = std::env::var("ALKEMIO_LIVE_BOB_PASSWORD").ok();
    let mut timeout_secs: u64 = 30;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--alice-email" => {
                i += 1;
                alice_email = Some(require_value(args, i, "--alice-email")?);
            }
            "--alice-password" => {
                i += 1;
                alice_password = Some(require_value(args, i, "--alice-password")?);
            }
            "--bob-email" => {
                i += 1;
                bob_email = Some(require_value(args, i, "--bob-email")?);
            }
            "--bob-password" => {
                i += 1;
                bob_password = Some(require_value(args, i, "--bob-password")?);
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
                    "unexpected e2e-two-party argument: {other}"
                )));
            }
        }
        i += 1;
    }

    let alice_email = alice_email.ok_or_else(|| {
        DomainError::InvalidConfig(
            "missing --alice-email (or ALKEMIO_LIVE_ALICE_EMAIL) for e2e-two-party".into(),
        )
    })?;
    let alice_password = alice_password.ok_or_else(|| {
        DomainError::InvalidConfig(
            "missing --alice-password (or ALKEMIO_LIVE_ALICE_PASSWORD) for e2e-two-party".into(),
        )
    })?;
    let bob_email = bob_email.ok_or_else(|| {
        DomainError::InvalidConfig(
            "missing --bob-email (or ALKEMIO_LIVE_BOB_EMAIL) for e2e-two-party".into(),
        )
    })?;
    let bob_password = bob_password.ok_or_else(|| {
        DomainError::InvalidConfig(
            "missing --bob-password (or ALKEMIO_LIVE_BOB_PASSWORD) for e2e-two-party".into(),
        )
    })?;

    let run_dir = std::env::temp_dir().join(format!("alkemio-e2e-2p-{}", Uuid::new_v4()));
    let report = run_live_two_party_e2e(LiveTwoPartyE2eConfig {
        homeserver_url: globals.homeserver_url,
        graphql_url: globals.graphql_url,
        server_name: globals.server_name,
        client_id: globals.client_id,
        alice_email,
        alice_password,
        bob_email,
        bob_password,
        data_dir: run_dir.clone(),
        timeout: Duration::from_secs(timeout_secs),
    })
    .await;

    match report {
        Ok(report) => {
            let _ = std::fs::remove_dir_all(&run_dir);
            println!(
                "{}",
                serde_json::to_string_pretty(&report)
                    .map_err(|e| DomainError::Protocol(format!("serialize report: {e}")))?
            );
            Ok(())
        }
        Err(err) => {
            if !err.to_string().contains("remote logout cleanup") {
                let _ = std::fs::remove_dir_all(&run_dir);
            } else {
                eprintln!(
                    "note: preserved temp run directory at {} for diagnostics",
                    run_dir.display()
                );
            }
            Err(err)
        }
    }
}

fn parse_uuid(raw: &str, label: &str) -> DomainResult<Uuid> {
    Uuid::parse_str(raw).map_err(|_| DomainError::InvalidId(format!("invalid {label} UUID: {raw}")))
}

fn print_usage() {
    println!(
        "alkemio — Alkemio live server-go harness & interactive CLI

GLOBAL OPTIONS (or env vars):
  --homeserver <url>     Homeserver base URL (ALKEMIO_HOMESERVER_URL, default http://localhost:3620)
  --graphql <url>        GraphQL endpoint (ALKEMIO_GRAPHQL_URL, default <homeserver>/graphql)
  --server-name <host>   Matrix server name (ALKEMIO_SERVER_NAME, default derived from homeserver)
  --client-id <id>       OAuth client_id (ALKEMIO_OAUTH_CLIENT_ID, default alkemio-messenger)
  --data-dir <path>      Session & SQLite cache dir (ALKEMIO_DATA_DIR, default ~/.local/share/alkemio)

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
  e2e-headless --email <email> --password <password> [--test-push --disposable-push-account] [--timeout-secs N]
  e2e-two-party --alice-email <e1> --alice-password <p1> --bob-email <e2> --bob-password <p2> [--timeout-secs N]"
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_data_dir_preserves_existing_legacy_amsg_cli_profile() {
        let tmp = std::env::temp_dir().join(format!("alkemio-home-{}", Uuid::new_v4()));
        let share = tmp.join(".local").join("share");
        std::fs::create_dir_all(&share).unwrap();

        // Fresh install: uses `.local/share/alkemio`.
        assert_eq!(resolve_default_data_dir(&tmp), share.join("alkemio"));

        // Legacy profile with saved secrets exists while `alkemio` does not: discovers `amsg-cli`.
        let legacy = share.join("amsg-cli");
        std::fs::create_dir_all(&legacy).unwrap();
        std::fs::write(legacy.join("secrets.json"), "{}").unwrap();
        assert_eq!(resolve_default_data_dir(&tmp), legacy);

        // Even if `.local/share/alkemio` exists with only a lock file (no `secrets.json`),
        // legacy profile discovery still finds `amsg-cli`.
        let current = share.join("alkemio");
        std::fs::create_dir_all(&current).unwrap();
        std::fs::write(current.join(".amsg-cli.lock"), "").unwrap();
        assert_eq!(resolve_default_data_dir(&tmp), legacy);

        // Explicit `--data-dir` remains authoritative.
        let explicit = tmp.join("custom-profile");
        let (globals, rest) = parse_globals(&[
            "--data-dir".into(),
            explicit.to_string_lossy().into_owned(),
            "rooms".into(),
        ])
        .unwrap();
        assert_eq!(globals.data_dir, explicit);
        assert_eq!(rest, vec!["rooms"]);

        // Once `.local/share/alkemio/secrets.json` exists, prefer `alkemio`.
        std::fs::write(current.join("secrets.json"), "{}").unwrap();
        assert_eq!(resolve_default_data_dir(&tmp), current);

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
