//! BetterChat Relay: the companion's desktop window.
//!
//! Usage: `betterchat-companion-window [GAME_LUA_BETTERCHAT_FOLDER]`. Without
//! an argument it uses `<home>/Zomboid/Lua/BetterChat`, where the game's Lua
//! writes when started without `-cachedir`.

#![cfg_attr(windows, windows_subsystem = "windows")]

mod app;
mod style;
mod tray;

use std::path::PathBuf;

fn default_exchange() -> Option<PathBuf> {
    let home = directories::UserDirs::new()?.home_dir().to_path_buf();
    Some(home.join("Zomboid").join("Lua").join("BetterChat"))
}

fn main() -> eframe::Result {
    let exchange = std::env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .or_else(default_exchange)
        .unwrap_or_else(|| PathBuf::from("Zomboid/Lua/BetterChat"));
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("BetterChat Relay")
            .with_inner_size([980.0, 680.0])
            .with_min_inner_size([720.0, 480.0]),
        // Nothing the window holds (in particular token entry) is saved.
        persist_window: false,
        ..Default::default()
    };
    eframe::run_native(
        "BetterChat Relay",
        options,
        Box::new(move |cc| Ok(Box::new(app::CompanionApp::new(cc, exchange)))),
    )
}
