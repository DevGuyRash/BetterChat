//! The optional tray icon. The window is always the reliable control; when
//! the tray cannot be created (no tray host, a desktop without one), the app
//! simply runs without it and "keep running" is unavailable.

use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, TrayIcon, TrayIconBuilder};

pub enum Action {
    Show,
    TogglePause,
    Quit,
}

pub struct Tray {
    _icon: TrayIcon,
    show: MenuItem,
    pause: MenuItem,
    quit: MenuItem,
}

/// A 32x32 speech bubble in the window's accent colour.
fn icon() -> Option<Icon> {
    const N: u32 = 32;
    let mut rgba = vec![0u8; (N * N * 4) as usize];
    for y in 0..N {
        for x in 0..N {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            // Rounded body from y 4..22, a tail at the lower left.
            let body = (3.0..=29.0).contains(&fx) && (4.0..=22.0).contains(&fy) && {
                let cx = fx.clamp(9.0, 23.0);
                let cy = fy.clamp(10.0, 16.0);
                (fx - cx).powi(2) + (fy - cy).powi(2) <= 36.0
            };
            let tail = fy > 21.0 && fy < 29.0 && fx > 7.0 && fx < 15.0 && (fx - 7.0) > (fy - 21.0);
            if body || tail {
                let i = ((y * N + x) * 4) as usize;
                rgba[i..i + 4].copy_from_slice(&[122, 168, 255, 255]);
            }
        }
    }
    Icon::from_rgba(rgba, N, N).ok()
}

impl Tray {
    pub fn create() -> Option<Self> {
        let show = MenuItem::new("Show BetterChat Relay", true, None);
        let pause = MenuItem::new("Pause relay", true, None);
        let quit = MenuItem::new("Quit", true, None);
        let menu = Menu::new();
        menu.append_items(&[&show, &pause, &PredefinedMenuItem::separator(), &quit])
            .ok()?;
        let icon = TrayIconBuilder::new()
            .with_tooltip("BetterChat Relay")
            .with_icon(icon()?)
            .with_menu(Box::new(menu))
            .build()
            .ok()?;
        Some(Self {
            _icon: icon,
            show,
            pause,
            quit,
        })
    }

    pub fn set_paused(&self, paused: bool) {
        self.pause.set_text(if paused {
            "Resume relay"
        } else {
            "Pause relay"
        });
    }

    pub fn poll(&self) -> Option<Action> {
        let event = MenuEvent::receiver().try_recv().ok()?;
        if event.id == *self.show.id() {
            Some(Action::Show)
        } else if event.id == *self.pause.id() {
            Some(Action::TogglePause)
        } else if event.id == *self.quit.id() {
            Some(Action::Quit)
        } else {
            None
        }
    }
}
