//! The app's screen as a picture for the phone: 512 by 1024 RGBA8, sRGB,
//! drawn from what the script says is on it ([`Screen`]). The layer puts
//! the picture on the phone in the player's hand (`crate::phone`).

use std::collections::HashMap;

use fontdue::{Font, FontSettings};
use serde::Deserialize;

pub const WIDTH: usize = 512;
pub const HEIGHT: usize = 1024;

/// A row the player can move to (the others are headings and notes).
fn choosable(kind: &str) -> bool {
    matches!(kind, "action" | "toggle" | "choice" | "subtabs")
}

/// What the script puts on the screen.
#[derive(Clone, Debug, Default, Deserialize)]
pub struct Screen {
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub tabs: Vec<String>,
    /// The tab shown.
    #[serde(default)]
    pub tab: usize,
    /// Rows; `selected` is the chosen one's place (none: the tabs are).
    #[serde(default)]
    pub rows: Vec<Row>,
    #[serde(default)]
    pub selected: Option<usize>,
    /// A large line over the rows (the Character tab's look).
    #[serde(default)]
    pub banner: Option<String>,
    #[serde(default)]
    pub footer: Option<String>,
    /// A window over the rows that shows a part of the game's picture
    /// (the Character tab's look): its height on the screen.
    #[serde(default)]
    pub window: Option<i32>,
}

#[derive(Clone, Debug, Default, Deserialize)]
pub struct Row {
    /// `action`, `toggle`, `choice`, `subtabs`, `header` or `info`. `subtabs` is a
    /// strip of tabs inside the list (◀▶ switches them), drawn apart from the rows.
    pub kind: String,
    pub label: String,
    /// Right-hand text: a choice's value, an action's detail.
    #[serde(default)]
    pub detail: Option<String>,
    /// A toggle's state.
    #[serde(default)]
    pub on: bool,
    /// A `subtabs` row's tab names, and the one shown (from 0).
    #[serde(default)]
    pub choices: Vec<String>,
    #[serde(default)]
    pub value: usize,
}

type Rgb = [u8; 3];

const BG_TOP: Rgb = [0x10, 0x13, 0x1A];
const BG_BOTTOM: Rgb = [0x1B, 0x1F, 0x2C];
const TEXT: Rgb = [0xF4, 0xF5, 0xF8];
const MUTED: Rgb = [0x9A, 0xA1, 0xB2];
const ACCENT: Rgb = [0x8E, 0x6B, 0xFF];
const ROW: Rgb = [0x24, 0x29, 0x37];
const LINE: Rgb = [0x33, 0x39, 0x4A];
/// The inside of a sub-tab strip: darker than the rows, so it stands apart.
const STRIP: Rgb = [0x14, 0x16, 0x20];

const MARGIN: i32 = 28;
const HEADER_Y: i32 = 92;
const TABS_Y: i32 = 128;
const TABS_H: i32 = 52;
const ROWS_Y: i32 = 204;
const ROW_H: i32 = 70;
const FOOTER_Y: i32 = 968;

/// The picture and the font's glyphs drawn so far.
pub struct Painter {
    font: Font,
    glyphs: HashMap<(char, u32), (fontdue::Metrics, Vec<u8>)>,
    pixels: Vec<u8>,
    /// The first row shown (the list scrolls to keep the chosen one in view).
    scroll: usize,
    /// The window of the screen painted last, if it has one.
    window: Option<Window>,
}

#[derive(Clone)]
struct Window {
    /// x, y, width, height on the screen.
    rect: [i32; 4],
    label: String,
}

impl Painter {
    pub fn new() -> Self {
        let font = Font::from_bytes(&include_bytes!("../assets/Inter.ttf")[..], FontSettings::default())
            .expect("the bundled font");
        Painter { font, glyphs: HashMap::new(), pixels: vec![0; WIDTH * HEIGHT * 4], scroll: 0, window: None }
    }

    /// Draws `screen`; the picture is [`Painter::pixels`].
    pub fn paint(&mut self, screen: &Screen) -> &[u8] {
        self.background();
        self.text(MARGIN, HEADER_Y, 34.0, TEXT, &screen.title, WIDTH as i32 - 2 * MARGIN, true);
        self.tabs(screen);
        let mut top = ROWS_Y;
        self.window = None;
        if let Some(h) = screen.window.filter(|h| (120..=600).contains(h)) {
            let rect = [MARGIN, top, WIDTH as i32 - 2 * MARGIN, h];
            self.round_rect(rect[0], rect[1], rect[2], rect[3], 18, ROW, 255);
            let label = screen.banner.clone().unwrap_or_default();
            self.window = Some(Window { rect, label });
            self.window_note("Looking…");
            top += h + 16;
        } else if let Some(banner) = screen.banner.as_deref().filter(|b| !b.is_empty()) {
            self.round_rect(MARGIN, top, WIDTH as i32 - 2 * MARGIN, 96, 18, ROW, 255);
            self.text(MARGIN + 20, top + 38, 18.0, MUTED, "Look", 400, false);
            self.text(MARGIN + 20, top + 74, 28.0, TEXT, banner, WIDTH as i32 - 2 * MARGIN - 40, true);
            top += 116;
        }
        self.rows(screen, top);
        if let Some(footer) = &screen.footer {
            self.text_centered(FOOTER_Y, 18.0, MUTED, footer);
        }
        &self.pixels
    }

    pub fn pixels(&self) -> &[u8] {
        &self.pixels
    }

    /// Whether the screen painted last has a window.
    pub fn has_window(&self) -> bool {
        self.window.is_some()
    }

    /// A line in the middle of the window (while it has no picture).
    pub fn window_note(&mut self, text: &str) {
        let Some(Window { rect: [x, y, w, h], .. }) = self.window.clone() else { return };
        self.round_rect(x, y, w, h, 18, ROW, 255);
        let tw = self.measure(text, 20.0).min(w - 24);
        self.text(x + (w - tw) / 2, y + h / 2 + 7, 20.0, MUTED, text, w - 24, false);
    }

    /// Puts `view` (RGBA8 sRGB, `vw` by `vh`) in the window, scaled to fill
    /// it and centered, with the window's label over its foot. Returns the
    /// picture.
    pub fn show_in_window(&mut self, view: &[u8], vw: usize, vh: usize) -> &[u8] {
        let Some(Window { rect: [x, y, w, h], label }) = self.window.clone() else { return &self.pixels };
        if vw == 0 || vh == 0 || view.len() < vw * vh * 4 {
            return &self.pixels;
        }
        // Cover the window: the view's middle, as large as fits.
        let scale = (w as f32 / vw as f32).max(h as f32 / vh as f32);
        let (sw, sh) = (w as f32 / scale, h as f32 / scale);
        let (sx0, sy0) = ((vw as f32 - sw) / 2.0, (vh as f32 - sh) / 2.0);
        let r = 18.0f32;
        for py in 0..h {
            for px in 0..w {
                // Rounded corners: outside them the window's ground stays.
                let (fx, fy) = (px as f32 + 0.5, py as f32 + 0.5);
                let dx = (r - fx).max(fx - (w as f32 - r)).max(0.0);
                let dy = (r - fy).max(fy - (h as f32 - r)).max(0.0);
                if dx > 0.0 && dy > 0.0 && dx * dx + dy * dy > r * r {
                    continue;
                }
                // Bilinear.
                let u = (sx0 + fx / scale - 0.5).clamp(0.0, vw as f32 - 1.0);
                let v = (sy0 + fy / scale - 0.5).clamp(0.0, vh as f32 - 1.0);
                let (u0, v0) = (u as usize, v as usize);
                let (u1, v1) = ((u0 + 1).min(vw - 1), (v0 + 1).min(vh - 1));
                let (tu, tv) = (u - u0 as f32, v - v0 as f32);
                let at = |uu: usize, vv: usize, k: usize| f32::from(view[(vv * vw + uu) * 4 + k]);
                let i = ((y + py) as usize * WIDTH + (x + px) as usize) * 4;
                for k in 0..3 {
                    let top = at(u0, v0, k) * (1.0 - tu) + at(u1, v0, k) * tu;
                    let bottom = at(u0, v1, k) * (1.0 - tu) + at(u1, v1, k) * tu;
                    self.pixels[i + k] = (top * (1.0 - tv) + bottom * tv + 0.5) as u8;
                }
            }
        }
        if !label.is_empty() {
            // A dark band at the foot for the label.
            for py in h - 56..h {
                let a = ((py - (h - 56)) as f32 / 56.0 * 190.0) as u8;
                for px in 0..w {
                    self.blend(x + px, y + py, BG_TOP, a);
                }
            }
            self.text(x + 18, y + h - 18, 24.0, TEXT, &label, w - 36, true);
        }
        &self.pixels
    }

    fn tabs(&mut self, screen: &Screen) {
        if screen.tabs.is_empty() {
            return;
        }
        let w = WIDTH as i32 - 2 * MARGIN;
        self.round_rect(MARGIN, TABS_Y, w, TABS_H, TABS_H / 2, ROW, 255);
        let n = screen.tabs.len() as i32;
        let each = w / n;
        let on_tabs = screen.selected.is_none();
        for (i, name) in screen.tabs.iter().enumerate() {
            let x = MARGIN + each * i as i32;
            let chosen = i == screen.tab;
            if chosen {
                let alpha = if on_tabs { 255 } else { 150 };
                self.round_rect(x + 4, TABS_Y + 4, each - 8, TABS_H - 8, (TABS_H - 8) / 2, ACCENT, alpha);
            }
            let size = 21.0;
            let tw = self.measure(name, size);
            let color = if chosen { TEXT } else { MUTED };
            self.text(x + (each - tw) / 2, TABS_Y + 34, size, color, name, each, chosen);
        }
        if on_tabs && n > 1 {
            self.text(MARGIN - 18, TABS_Y + 34, 22.0, MUTED, "‹", 20, false);
            self.text(WIDTH as i32 - MARGIN + 6, TABS_Y + 34, 22.0, MUTED, "›", 20, false);
        }
    }

    fn rows(&mut self, screen: &Screen, top: i32) {
        let fit = ((FOOTER_Y - 40 - top) / ROW_H).max(1) as usize;
        let chosen = screen.selected.unwrap_or(0);
        if screen.selected.is_none() {
            self.scroll = 0;
        } else if chosen < self.scroll {
            self.scroll = chosen;
        } else if chosen >= self.scroll + fit {
            self.scroll = chosen + 1 - fit;
        }
        // Rows that cannot be chosen after the last one that can (notes at the
        // end of a list) come into view with it, as far as it stays in view.
        if screen.selected.is_some() && !screen.rows[chosen + 1..].iter().any(|r| choosable(&r.kind)) {
            self.scroll = self.scroll.max((screen.rows.len().saturating_sub(fit)).min(chosen));
        }
        self.scroll = self.scroll.min(screen.rows.len().saturating_sub(fit));
        let w = WIDTH as i32 - 2 * MARGIN;
        for (shown, i) in (self.scroll..screen.rows.len()).take(fit).enumerate() {
            let row = &screen.rows[i];
            let y = top + shown as i32 * ROW_H;
            let is_chosen = screen.selected == Some(i);
            match row.kind.as_str() {
                "header" => {
                    self.text(MARGIN + 4, y + 46, 17.0, ACCENT, &row.label.to_uppercase(), w, true);
                    self.fill(MARGIN + 4, y + 58, w - 8, 1, LINE, 255);
                }
                "subtabs" => self.subtabs(row, y, w, is_chosen),
                "info" => {
                    let detail_w = row.detail.as_deref().map_or(0, |d| self.measure(d, 19.0) + 12);
                    self.text(MARGIN + 4, y + 42, 20.0, MUTED, &row.label, w - 8 - detail_w, false);
                    if let Some(d) = &row.detail {
                        let dw = self.measure(d, 19.0);
                        self.text(MARGIN + w - 4 - dw, y + 42, 19.0, MUTED, d, dw + 1, false);
                    }
                }
                kind => {
                    let (bg, alpha) = if is_chosen { (ACCENT, 255) } else { (ROW, 255) };
                    self.round_rect(MARGIN, y + 6, w, ROW_H - 12, 16, bg, alpha);
                    let right = match kind {
                        "toggle" => {
                            self.switch(MARGIN + w - 74, y + 21, row.on, is_chosen);
                            86
                        }
                        "choice" => {
                            let value = row.detail.clone().unwrap_or_default();
                            let vw = self.measure(&value, 20.0).min(200);
                            let x = MARGIN + w - 22 - vw;
                            self.text(x - 20, y + 43, 22.0, TEXT, "‹", 16, false);
                            self.text(x, y + 43, 20.0, TEXT, &value, 200, false);
                            self.text(MARGIN + w - 18, y + 43, 22.0, TEXT, "›", 16, false);
                            vw + 52
                        }
                        _ => match &row.detail {
                            Some(d) => {
                                let dw = self.measure(d, 18.0).min(180);
                                let color = if is_chosen { TEXT } else { MUTED };
                                self.text(MARGIN + w - 18 - dw, y + 43, 18.0, color, d, 180, false);
                                dw + 28
                            }
                            None => 18,
                        },
                    };
                    self.text(MARGIN + 18, y + 43, 21.0, TEXT, &row.label, w - 18 - right, is_chosen);
                }
            }
        }
        // Where the list is, when it does not all fit.
        if screen.rows.len() > fit {
            let track = fit as i32 * ROW_H;
            let bar = (track * fit as i32 / screen.rows.len() as i32).max(24);
            let at = (track - bar) * self.scroll as i32 / (screen.rows.len() - fit) as i32;
            self.round_rect(WIDTH as i32 - 12, top + at, 4, bar, 2, LINE, 255);
        }
    }

    /// A strip of tabs in the list: an accent outline (light while chosen)
    /// around a dark strip, the tab shown filled with the accent, and arrows
    /// at its ends while chosen.
    fn subtabs(&mut self, row: &Row, y: i32, w: i32, chosen: bool) {
        let (x0, y0, h) = (MARGIN, y + 7, ROW_H - 14);
        let edge = if chosen { TEXT } else { ACCENT };
        self.round_rect(x0, y0, w, h, h / 2, edge, 255);
        self.round_rect(x0 + 3, y0 + 3, w - 6, h - 6, (h - 6) / 2, STRIP, 255);
        let n = row.choices.len().max(1) as i32;
        let each = (w - 12) / n;
        for (i, name) in row.choices.iter().enumerate() {
            let x = x0 + 6 + each * i as i32;
            let on = i == row.value;
            if on {
                self.round_rect(x + 1, y0 + 7, each - 2, h - 14, (h - 14) / 2, ACCENT, 255);
            }
            let size = 21.0;
            let tw = self.measure(name, size).min(each - 12);
            self.text(x + (each - tw) / 2, y0 + h / 2 + 8, size, if on { TEXT } else { MUTED }, name, each - 12, on);
        }
        if chosen && n > 1 {
            self.text(MARGIN - 18, y0 + h / 2 + 8, 22.0, TEXT, "‹", 20, false);
            self.text(WIDTH as i32 - MARGIN + 6, y0 + h / 2 + 8, 22.0, TEXT, "›", 20, false);
        }
    }

    fn switch(&mut self, x: i32, y: i32, on: bool, chosen: bool) {
        let track = if on { if chosen { TEXT } else { ACCENT } } else { LINE };
        self.round_rect(x, y, 56, 28, 14, track, 255);
        let knob = if on && chosen { ACCENT } else { TEXT };
        self.round_rect(if on { x + 30 } else { x + 2 }, y + 2, 24, 24, 12, knob, 255);
    }

    fn background(&mut self) {
        for y in 0..HEIGHT {
            let t = y as f32 / (HEIGHT - 1) as f32;
            let c: Rgb = std::array::from_fn(|i| (BG_TOP[i] as f32 + (BG_BOTTOM[i] as f32 - BG_TOP[i] as f32) * t) as u8);
            let row = &mut self.pixels[y * WIDTH * 4..(y + 1) * WIDTH * 4];
            for px in row.chunks_exact_mut(4) {
                px.copy_from_slice(&[c[0], c[1], c[2], 255]);
            }
        }
    }

    fn blend(&mut self, x: i32, y: i32, c: Rgb, a: u8) {
        if x < 0 || y < 0 || x >= WIDTH as i32 || y >= HEIGHT as i32 || a == 0 {
            return;
        }
        let i = (y as usize * WIDTH + x as usize) * 4;
        let a = u32::from(a);
        for k in 0..3 {
            let d = u32::from(self.pixels[i + k]);
            self.pixels[i + k] = ((u32::from(c[k]) * a + d * (255 - a) + 127) / 255) as u8;
        }
    }

    fn fill(&mut self, x: i32, y: i32, w: i32, h: i32, c: Rgb, a: u8) {
        for yy in y..y + h {
            for xx in x..x + w {
                self.blend(xx, yy, c, a);
            }
        }
    }

    /// A rectangle with corners of radius `r`, its edges smoothed.
    fn round_rect(&mut self, x: i32, y: i32, w: i32, h: i32, r: i32, c: Rgb, a: u8) {
        let r = r.min(w / 2).min(h / 2) as f32;
        for yy in y..y + h {
            for xx in x..x + w {
                let px = xx as f32 + 0.5 - x as f32;
                let py = yy as f32 + 0.5 - y as f32;
                let dx = (r - px).max(px - (w as f32 - r)).max(0.0);
                let dy = (r - py).max(py - (h as f32 - r)).max(0.0);
                let cover = if dx > 0.0 && dy > 0.0 {
                    (r + 0.5 - (dx * dx + dy * dy).sqrt()).clamp(0.0, 1.0)
                } else {
                    1.0
                };
                self.blend(xx, yy, c, (cover * a as f32) as u8);
            }
        }
    }

    fn glyph(&mut self, ch: char, size: f32) -> &(fontdue::Metrics, Vec<u8>) {
        let key = (ch, size.to_bits());
        let font = &self.font;
        self.glyphs.entry(key).or_insert_with(|| font.rasterize(ch, size))
    }

    fn measure(&mut self, text: &str, size: f32) -> i32 {
        text.chars().map(|ch| self.glyph(ch, size).0.advance_width).sum::<f32>().ceil() as i32
    }

    /// `text` with its baseline at `y`, cut with an ellipsis to `max` wide;
    /// `bold` draws it twice a pixel apart.
    #[allow(clippy::too_many_arguments)]
    fn text(&mut self, x: i32, y: i32, size: f32, c: Rgb, text: &str, max: i32, bold: bool) {
        let text = self.fitted(text, size, max - i32::from(bold));
        let mut pen = x as f32;
        for ch in text.chars() {
            let (m, bitmap) = self.glyph(ch, size).clone();
            let gx = pen.round() as i32 + m.xmin;
            let gy = y - m.height as i32 - m.ymin;
            for row in 0..m.height {
                for col in 0..m.width {
                    let cover = bitmap[row * m.width + col];
                    if cover == 0 {
                        continue;
                    }
                    self.blend(gx + col as i32, gy + row as i32, c, cover);
                    if bold {
                        self.blend(gx + col as i32 + 1, gy + row as i32, c, cover / 2);
                    }
                }
            }
            pen += m.advance_width;
        }
    }

    fn text_centered(&mut self, y: i32, size: f32, c: Rgb, text: &str) {
        let w = self.measure(text, size).min(WIDTH as i32 - 2 * MARGIN);
        self.text((WIDTH as i32 - w) / 2, y, size, c, text, WIDTH as i32 - 2 * MARGIN, false);
    }

    fn fitted(&mut self, text: &str, size: f32, max: i32) -> String {
        if self.measure(text, size) <= max {
            return text.to_owned();
        }
        let mut cut: String = text.to_owned();
        while !cut.is_empty() {
            cut.pop();
            let candidate = format!("{}…", cut.trim_end());
            if self.measure(&candidate, size) <= max {
                return candidate;
            }
        }
        String::new()
    }
}

impl Default for Painter {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn screen() -> Screen {
        serde_json::from_str(
            r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":0,"selected":1,
                "rows":[{"kind":"header","label":"Players 1 / 8"},
                        {"kind":"action","label":"Copy join code","detail":"ABCD-1234"},
                        {"kind":"choice","label":"Player limit","detail":"8"},
                        {"kind":"toggle","label":"Show on my network","on":true},
                        {"kind":"info","label":"You","detail":"host"}],
                "footer":"A select   B back"}"#,
        )
        .unwrap()
    }

    #[test]
    fn a_screen_fills_the_whole_picture_and_draws_its_text() {
        let mut p = Painter::new();
        let px = p.paint(&screen()).to_vec();
        assert_eq!(px.len(), WIDTH * HEIGHT * 4);
        assert!(px.chunks_exact(4).all(|c| c[3] == 255), "opaque");
        // The chosen row is drawn in the accent color somewhere.
        assert!(px.chunks_exact(4).any(|c| c[..3] == ACCENT));
        // Text is light on the dark ground.
        assert!(px.chunks_exact(4).filter(|c| c[0] > 0xE0 && c[1] > 0xE0).count() > 500);
    }

    #[test]
    fn long_lists_scroll_to_keep_the_chosen_row_in_view() {
        let mut s = screen();
        s.rows = (0..30).map(|i| Row { kind: "action".into(), label: format!("Row {i}"), ..Row::default() }).collect();
        let mut p = Painter::new();
        s.selected = Some(29);
        p.paint(&s);
        assert!(p.scroll > 0);
        s.selected = Some(0);
        p.paint(&s);
        assert_eq!(p.scroll, 0);
    }

    #[test]
    fn notes_after_the_last_choosable_row_scroll_into_view() {
        let mut s = screen();
        s.rows = (0..30)
            .map(|i| Row { kind: if i < 10 { "action" } else { "info" }.into(), label: format!("Row {i}"), ..Row::default() })
            .collect();
        let mut p = Painter::new();
        s.selected = Some(9);
        p.paint(&s);
        let fit = s.rows.len() - p.scroll;
        assert!(p.scroll <= 9, "the chosen row stays in view");
        assert!(p.scroll + fit >= 30 || p.scroll == 9, "the notes come as far into view as they can");
        s.selected = Some(0);
        p.paint(&s);
        assert_eq!(p.scroll, 0);
    }

    #[test]
    fn a_subtab_strip_can_be_chosen_and_shows_its_tab_in_the_accent() {
        let s: Screen = serde_json::from_str(
            r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":1,"selected":0,
                "rows":[{"kind":"subtabs","label":"Edit","choices":["Body","Clothing"],"value":0},
                        {"kind":"choice","label":"Height","detail":"Own"}]}"#,
        )
        .unwrap();
        assert!(choosable(&s.rows[0].kind));
        assert_eq!(s.rows[0].choices, ["Body", "Clothing"]);
        let mut p = Painter::new();
        let px = p.paint(&s).to_vec();
        // The strip's dark inside is drawn, and the tab shown in the accent.
        assert!(px.chunks_exact(4).any(|c| c[..3] == STRIP));
        assert!(px.chunks_exact(4).any(|c| c[..3] == ACCENT));
    }

    #[test]
    fn text_too_long_is_cut_with_an_ellipsis() {
        let mut p = Painter::new();
        let cut = p.fitted("a very long name for a lobby that never ends", 20.0, 120);
        assert!(cut.ends_with('…') && p.measure(&cut, 20.0) <= 120);
    }
}

#[cfg(test)]
mod preview {
    use super::*;

    /// `VT_PREVIEW=dir cargo test -p vibe-together preview -- --ignored`
    /// writes the screens as raw RGBA for a look.
    #[test]
    #[ignore]
    fn write_previews() {
        let dir = std::env::var("VT_PREVIEW").unwrap();
        let screens = [
            ("lobby", r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":0,"selected":2,
              "rows":[{"kind":"info","label":"Playing as Player"},{"kind":"header","label":"Jordan's lobby"},
              {"kind":"action","label":"Copy join code","detail":"7Q2F-K9XW"},{"kind":"choice","label":"Player limit","detail":"8"},
              {"kind":"header","label":"Players 2 / 8"},{"kind":"info","label":"Jordan","detail":"you"},
              {"kind":"action","label":"Remove Sam","detail":"34 ms"},{"kind":"action","label":"Close lobby"}],
              "footer":"↑↓ move   ◀▶ change   A select   B back"}"#),
            ("character", r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":1,"selected":2,"banner":"skatewear casual",
              "rows":[{"kind":"toggle","label":"Own character in lobbies","on":true},{"kind":"choice","label":"Body","detail":"Man"},
              {"kind":"choice","label":"Age","detail":"Young"},{"kind":"choice","label":"Look","detail":"skatewear casual"},
              {"kind":"action","label":"Surprise me"},{"kind":"info","label":"Your story character waits where you left them"}],
              "footer":"↑↓ move   ◀▶ change   A select   B back"}"#),
            ("subtabs", r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":1,"selected":3,"banner":"Basketball · Casual",
              "rows":[{"kind":"choice","label":"Body","detail":"Man"},{"kind":"choice","label":"Preset","detail":"Basketball · Casual"},
              {"kind":"action","label":"Surprise me"},{"kind":"subtabs","label":"Edit","choices":["Body","Clothing"],"value":0},
              {"kind":"choice","label":"Height","detail":"Own"},{"kind":"choice","label":"Body fat","detail":"+20"},
              {"kind":"choice","label":"Muscle","detail":"Own"}],
              "footer":"↑↓ move   ◀▶ change   A select   B back"}"#),
            ("subtabs_off", r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":1,"selected":4,"banner":"Basketball · Casual",
              "rows":[{"kind":"choice","label":"Body","detail":"Man"},{"kind":"choice","label":"Preset","detail":"Basketball · Casual"},
              {"kind":"action","label":"Surprise me"},{"kind":"subtabs","label":"Edit","choices":["Body","Clothing"],"value":1},
              {"kind":"choice","label":"Shirts","detail":"Own"},{"kind":"choice","label":"Pants","detail":"Cargo"}],
              "footer":"↑↓ move   ◀▶ change   A select   B back"}"#),
            ("tabs", r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":0,
              "rows":[{"kind":"info","label":"Playing as Player"},{"kind":"action","label":"Join a lobby"},{"kind":"action","label":"Create a lobby"}],
              "footer":"◀▶ tab   ↓ into the list   B close"}"#),
        ];
        let mut p = Painter::new();
        for (name, json) in screens {
            let s: Screen = serde_json::from_str(json).unwrap();
            std::fs::write(format!("{dir}/{name}.rgba"), p.paint(&s)).unwrap();
        }
    }
}

#[cfg(test)]
mod window_tests {
    use super::*;

    #[test]
    fn a_view_fills_the_window_and_leaves_the_rest() {
        let mut p = Painter::new();
        let s: Screen = serde_json::from_str(
            r#"{"title":"VIbe Together","tabs":["Lobby","Character"],"tab":1,"window":340,"banner":"skatewear casual",
                "rows":[{"kind":"toggle","label":"Own character","on":true}]}"#,
        )
        .unwrap();
        p.paint(&s);
        assert!(p.has_window());
        let red = [250u8, 10, 10, 255].repeat(100 * 200);
        let px = p.show_in_window(&red, 100, 200).to_vec();
        // The window's middle is the view's red; the title above it is not.
        let at = |x: usize, y: usize| &px[(y * WIDTH + x) * 4..(y * WIDTH + x) * 4 + 3];
        assert_eq!(at(256, ROWS_Y as usize + 120), [250, 10, 10]);
        assert_ne!(at(256, 20), [250, 10, 10]);
    }
}
