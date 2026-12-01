use betterchat_companion::{
    Core,
    credentials::{CredentialKey, CredentialStore, OsCredentialStore, Secret},
    providers::Service,
    state::{Grant, SessionKey},
};
use std::{
    io::{self, BufRead},
    path::Path,
};

fn service(value: &str) -> Result<Service, &'static str> {
    match value {
        "discord" => Ok(Service::Discord),
        "slack" => Ok(Service::Slack),
        "telegram" => Ok(Service::Telegram),
        _ => Err("unknown_provider"),
    }
}

fn run() -> Result<(), &'static str> {
    let mut args = std::env::args_os().skip(1);
    let mode = args
        .next()
        .ok_or("usage: betterchat-companion init|run EXCHANGE")?;
    let path = args.next().ok_or("missing exchange directory")?;
    if args.next().is_some() || (mode != "init" && mode != "run") {
        return Err("usage: betterchat-companion init|run EXCHANGE");
    }
    let core = if mode == "init" {
        Core::initialize(Path::new(&path))
    } else {
        Core::open(Path::new(&path))
    }?;
    if mode == "init" {
        println!("Initialized");
        return Ok(());
    }
    println!("BetterChat ready. Type help for commands.");
    for input in io::stdin().lock().lines() {
        let line = input.map_err(|_| "input_error")?;
        let (cmd, tail) = line.trim().split_once(' ').unwrap_or((line.trim(), ""));
        let result = (|| -> Result<(), &'static str> {
            match cmd {
                "help" => println!(
                    "status | outcome COMMAND_ID | confirm GRANT_JSON | confirm-session GRANT_JSON | pair SERVICE | binding SERVICE | grants SESSION_JSON | revoke GRANT_ID | credential KEY | credential-status KEY | connect SERVICE | test [SERVER,ACCOUNT,GRANT_ID] | pause | resume | quit"
                ),
                "status" => println!("{:?} {:?}", core.status()?, core.capabilities()),
                "outcome" => println!("{:?}", core.command_status(tail)?),
                "confirm" | "confirm-session" => {
                    let grant: Grant = serde_json::from_str(tail).map_err(|_| "invalid_grant")?;
                    if cmd == "confirm-session" {
                        core.confirm_session(&grant)?;
                    } else {
                        core.confirm(&grant)?;
                    }
                }
                "grants" => {
                    let session: SessionKey =
                        serde_json::from_str(tail).map_err(|_| "invalid_session")?;
                    println!(
                        "{}",
                        serde_json::to_string(&core.grants(&session)?)
                            .map_err(|_| "invalid_grant")?
                    );
                }
                "revoke" => core.revoke(tail)?,
                "credential" | "credential-status" => {
                    let key = match tail {
                        "discord-bot" => CredentialKey::DiscordBot,
                        "slack-app" => CredentialKey::SlackApp,
                        "slack-bot" => CredentialKey::SlackBot,
                        "telegram-bot" => CredentialKey::TelegramBot,
                        _ => return Err("unknown_credential"),
                    };
                    if cmd == "credential-status" {
                        println!("{:?}", OsCredentialStore.status(key));
                    } else {
                        let secret = Secret::new(
                            rpassword::prompt_password("Token: ")
                                .map_err(|_| "terminal_required")?,
                        );
                        core.store_credential(key, secret)
                            .map_err(|error| error.message())?;
                    }
                }
                "connect" => core.connect(service(tail)?)?,
                "pair" => println!("{}", core.begin_pairing(service(tail)?)?),
                "binding" => match core.controller_binding(service(tail)?)? {
                    Some(b) => println!(
                        "installation={} controller={} private_conversation={}",
                        b.installation, b.controller, b.conversation
                    ),
                    None => println!("Unpaired"),
                },
                "pause" => core.pause()?,
                "resume" => core.resume()?,
                "test" => {
                    let [server, account, id]: [String; 3] =
                        serde_json::from_str(tail).map_err(|_| "invalid_test")?;
                    println!(
                        "{}",
                        core.test_message(&SessionKey { server, account }, &id)?
                    );
                }
                "quit" => (),
                _ => return Err("unknown_command"),
            }
            Ok(())
        })();
        if let Err(e) = result {
            eprintln!("{e}")
        }
        if cmd == "quit" {
            break;
        }
    }
    Ok(())
}
fn main() {
    if let Err(reason) = run() {
        eprintln!("{reason}");
        std::process::exit(1)
    }
}
