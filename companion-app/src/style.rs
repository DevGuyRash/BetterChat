//! BetterChat's look for the companion window: the in-game Midnight theme's
//! palette, so the window and the chat feel like one product.

use eframe::egui::{self, Color32, CornerRadius, Stroke, Visuals};

pub const BG: Color32 = Color32::from_rgb(13, 18, 31);
pub const PANEL: Color32 = Color32::from_rgb(20, 27, 45);
pub const CARD: Color32 = Color32::from_rgb(26, 35, 58);
pub const BORDER: Color32 = Color32::from_rgb(52, 70, 112);
pub const TEXT: Color32 = Color32::from_rgb(229, 236, 255);
pub const DIM: Color32 = Color32::from_rgb(153, 168, 204);
// At least 4.5:1 against CARD and PANEL (WCAG AA for body text).
pub const FAINT: Color32 = Color32::from_rgb(124, 141, 182);
pub const ACCENT: Color32 = Color32::from_rgb(122, 168, 255);
pub const GOOD: Color32 = Color32::from_rgb(115, 217, 166);
pub const WARN: Color32 = Color32::from_rgb(255, 199, 102);
pub const BAD: Color32 = Color32::from_rgb(255, 115, 128);

pub fn apply(ctx: &egui::Context) {
    let mut v = Visuals::dark();
    v.panel_fill = BG;
    v.window_fill = PANEL;
    v.extreme_bg_color = Color32::from_rgb(9, 13, 23);
    v.faint_bg_color = PANEL;
    v.override_text_color = Some(TEXT);
    v.hyperlink_color = ACCENT;
    v.selection.bg_fill = ACCENT.linear_multiply(0.35);
    v.selection.stroke = Stroke::new(1.0, ACCENT);
    v.window_stroke = Stroke::new(1.0, BORDER);
    let radius = CornerRadius::same(5);
    for w in [
        &mut v.widgets.noninteractive,
        &mut v.widgets.inactive,
        &mut v.widgets.hovered,
        &mut v.widgets.active,
        &mut v.widgets.open,
    ] {
        w.corner_radius = radius;
    }
    v.widgets.noninteractive.bg_stroke = Stroke::new(1.0, BORDER);
    // Inputs and checkboxes sit on cards, so they need their own fill and an
    // outline to be visible against the card.
    v.widgets.inactive.weak_bg_fill = Color32::from_rgb(33, 44, 72);
    v.widgets.inactive.bg_fill = Color32::from_rgb(12, 17, 30);
    v.widgets.inactive.bg_stroke = Stroke::new(1.0, BORDER);
    v.widgets.hovered.weak_bg_fill = Color32::from_rgb(36, 49, 82);
    v.widgets.hovered.bg_stroke = Stroke::new(1.0, ACCENT.linear_multiply(0.7));
    v.widgets.active.weak_bg_fill = Color32::from_rgb(44, 61, 102);
    ctx.set_visuals(v);
    ctx.global_style_mut(|s| {
        s.spacing.item_spacing = egui::vec2(8.0, 7.0);
        s.spacing.button_padding = egui::vec2(10.0, 5.0);
    });
}

/// A card: the frame every service and server section sits in.
pub fn card() -> egui::Frame {
    egui::Frame::new()
        .fill(CARD)
        .stroke(Stroke::new(1.0, BORDER))
        .corner_radius(CornerRadius::same(7))
        .inner_margin(egui::Margin::same(12))
}

/// A coloured state pill, e.g. "Relaying" or "Paused". The tint is light so
/// the text keeps at least 4.5:1 over it; FAINT is too dim for that, so faint
/// pills are drawn in DIM.
pub fn pill(ui: &mut egui::Ui, text: &str, color: Color32) {
    let color = if color == FAINT { DIM } else { color };
    egui::Frame::new()
        .fill(color.linear_multiply(0.08))
        .stroke(Stroke::new(1.0, color))
        .corner_radius(CornerRadius::same(10))
        .inner_margin(egui::Margin::symmetric(10, 3))
        .show(ui, |ui| {
            ui.label(egui::RichText::new(text).color(color).strong());
        });
}

pub fn heading(ui: &mut egui::Ui, text: &str) {
    ui.label(egui::RichText::new(text).size(15.0).strong().color(TEXT));
}

pub fn dim(ui: &mut egui::Ui, text: impl Into<String>) {
    ui.label(egui::RichText::new(text.into()).color(DIM));
}

pub fn faint(ui: &mut egui::Ui, text: impl Into<String>) {
    ui.label(egui::RichText::new(text.into()).color(FAINT).size(13.0));
}
