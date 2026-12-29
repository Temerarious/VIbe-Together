//! Draws the app for the phone's screen (512 x 1024 RGBA8), from what the
//! script says is on it. The script's own panel (`draw_phone_panel`) has the
//! same layout, for a VIbe that cannot draw on the phone.

use std::sync::OnceLock;

use ab_glyph::{point, Font, FontRef, GlyphId, PxScale, ScaleFont};
use serde::Deserialize;

pub const W: usize = 512;
pub const H: usize = 1024;

type Rgb = [u8; 3];
const BG_TOP: Rgb = [0x10, 0x13, 0x1A];
const BG_BOTTOM: Rgb = [0x1B, 0x1F, 0x2C];
const TEXT: Rgb = [0xF4, 0xF5, 0xF8];
const MUTED: Rgb = [0x9A, 0xA1, 0xB2];
const ACCENT: Rgb = [0x8E, 0x6B, 0xFF];
const ROW: Rgb = [0x24, 0x29, 0x37];
const LINE: Rgb = [0x33, 0x39, 0x4A];
const STRIP: Rgb = [0x14, 0x16, 0x20];

const MARGIN: f32 = 28.0;
const TABS_Y: f32 = 128.0;
const TABS_H: f32 = 52.0;
const ROWS_Y: f32 = 204.0;
const ROW_H: f32 = 70.0;
const FOOTER_Y: f32 = 968.0;

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Screen {
    pub title: String,
    pub tabs: Vec<String>,
    pub tab: usize,
    /// Absent: the tabs are chosen, not a row.
    pub selected: Option<usize>,
    pub banner: Option<String>,
    pub footer: Option<String>,
    pub rows: Vec<Row>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Row {
    pub kind: String,
    pub label: String,
    pub detail: Option<String>,
    pub on: bool,
    pub choices: Vec<String>,
    pub value: usize,
}

fn font() -> &'static FontRef<'static> {
    static FONT: OnceLock<FontRef<'static>> = OnceLock::new();
    FONT.get_or_init(|| FontRef::try_from_slice(include_bytes!("../assets/Inter.ttf")).expect("the built-in font"))
}

/// The screens' font can draw this character.
pub fn can_draw(c: char) -> bool {
    font().glyph_id(c) != GlyphId(0)
}

/// The font's size is its em; ab_glyph's is ascent to descent.
fn scale(size: f32) -> PxScale {
    let f = font();
    PxScale::from(size * f.height_unscaled() / f.units_per_em().unwrap_or(2048.0))
}

fn measure(text: &str, size: f32) -> f32 {
    let f = font().as_scaled(scale(size));
    let mut last = None;
    text.chars().fold(0.0, |x, c| {
        let id = f.glyph_id(c);
        let k = last.replace(id).map_or(0.0, |l| f.kern(l, id));
        x + k + f.h_advance(id)
    })
}

/// `text`, cut with an ellipsis to `max` wide.
fn fit(text: &str, size: f32, max: f32) -> String {
    if measure(text, size) <= max {
        return text.to_owned();
    }
    let mut t: Vec<char> = text.chars().collect();
    while t.pop().is_some() {
        let s = t.iter().collect::<String>().trim_end().to_owned() + "…";
        if measure(&s, size) <= max {
            return s;
        }
    }
    String::new()
}

struct Painter {
    px: Vec<u8>,
    /// The first row for the list, so the chosen row is always on the screen.
    scroll: usize,
}

impl Painter {
    fn blend(&mut self, x: i32, y: i32, c: Rgb, a: f32) {
        if a <= 0.0 || x < 0 || y < 0 || x as usize >= W || y as usize >= H {
            return;
        }
        let at = (y as usize * W + x as usize) * 4;
        for (p, c) in self.px[at..at + 3].iter_mut().zip(c) {
            *p = (f32::from(*p) + (f32::from(c) - f32::from(*p)) * a.min(1.0)).round() as u8;
        }
    }

    fn rect(&mut self, [x, y, w, h]: [f32; 4], c: Rgb, a: f32, round: f32) {
        let r = round.min(w / 2.0).min(h / 2.0);
        let (cx, cy) = (x + w / 2.0, y + h / 2.0);
        for py in y.floor() as i32..(y + h).ceil() as i32 {
            for px in x.floor() as i32..(x + w).ceil() as i32 {
                let qx = (px as f32 + 0.5 - cx).abs() - w / 2.0 + r;
                let qy = (py as f32 + 0.5 - cy).abs() - h / 2.0 + r;
                let d = qx.max(0.0).hypot(qy.max(0.0)) + qx.max(qy).min(0.0) - r;
                self.blend(px, py, c, (0.5 - d).clamp(0.0, 1.0) * a);
            }
        }
    }

    /// Text with its baseline at `y`, cut at `max` wide.
    fn text(&mut self, x: f32, y: f32, size: f32, c: Rgb, text: &str, max: f32, bold: bool) {
        let text = fit(text, size, max);
        let f = font().as_scaled(scale(size));
        for dx in if bold { &[0.0, 0.7][..] } else { &[0.0][..] } {
            let (mut at, mut last) = (x + dx, None);
            for ch in text.chars() {
                let id = f.glyph_id(ch);
                at += last.replace(id).map_or(0.0, |l| f.kern(l, id));
                let glyph = id.with_scale_and_position(scale(size), point(at, y));
                at += f.h_advance(id);
                if let Some(o) = font().outline_glyph(glyph) {
                    let b = o.px_bounds();
                    o.draw(|gx, gy, a| self.blend(b.min.x as i32 + gx as i32, b.min.y as i32 + gy as i32, c, a));
                }
            }
        }
    }

    fn strip(&mut self, names: &[String], chosen: usize, [x, y, w, h]: [f32; 4], alpha: f32) {
        let each = w / names.len().max(1) as f32;
        for (i, name) in names.iter().enumerate() {
            let (at, on) = (x + each * i as f32, i == chosen);
            if on {
                self.rect([at + 1.0, y, each - 2.0, h], ACCENT, alpha, h / 2.0);
            }
            let tw = measure(name, 21.0).min(each - 12.0);
            self.text(at + (each - tw) / 2.0, y + h / 2.0 + 8.0, 21.0, if on { TEXT } else { MUTED }, name, each - 12.0, on);
        }
    }

    fn row(&mut self, row: &Row, y: f32, chosen: bool) {
        let w = W as f32 - 2.0 * MARGIN;
        match row.kind.as_str() {
            "header" => {
                self.text(MARGIN + 4.0, y + 46.0, 17.0, ACCENT, &row.label.to_uppercase(), w - 8.0, true);
                self.rect([MARGIN + 4.0, y + 58.0, w - 8.0, 1.0], LINE, 1.0, 0.0);
            }
            "info" => {
                let dw = row.detail.as_ref().map_or(0.0, |d| measure(d, 18.0).min(180.0) + 12.0);
                self.text(MARGIN + 4.0, y + 42.0, 20.0, MUTED, &row.label, w - 8.0 - dw, false);
                if let Some(d) = &row.detail {
                    self.text(MARGIN + w - 4.0 - dw + 12.0, y + 42.0, 18.0, MUTED, d, 180.0, false);
                }
            }
            "subtabs" => {
                let (y0, h) = (y + 7.0, ROW_H - 14.0);
                self.rect([MARGIN, y0, w, h], if chosen { TEXT } else { ACCENT }, 1.0, h / 2.0);
                self.rect([MARGIN + 3.0, y0 + 3.0, w - 6.0, h - 6.0], STRIP, 1.0, (h - 6.0) / 2.0);
                self.strip(&row.choices, row.value, [MARGIN + 6.0, y0 + 7.0, w - 12.0, h - 14.0], 1.0);
            }
            kind => {
                self.rect([MARGIN, y + 6.0, w, ROW_H - 12.0], if chosen { ACCENT } else { ROW }, 1.0, 16.0);
                let mut right = 18.0;
                let detail = row.detail.as_deref().unwrap_or("");
                if kind == "toggle" {
                    let (tx, ty) = (MARGIN + w - 74.0, y + 21.0);
                    let back = if !row.on { LINE } else if chosen { TEXT } else { ACCENT };
                    self.rect([tx, ty, 56.0, 28.0], back, 1.0, 14.0);
                    let knob = if row.on { tx + 30.0 } else { tx + 2.0 };
                    self.rect([knob, ty + 2.0, 24.0, 24.0], if row.on && chosen { ACCENT } else { TEXT }, 1.0, 12.0);
                    right = 86.0;
                } else if kind == "choice" {
                    let vw = measure(detail, 20.0).min(200.0);
                    let x = MARGIN + w - 22.0 - vw;
                    self.text(x - 20.0, y + 43.0, 22.0, TEXT, "‹", 16.0, false);
                    self.text(x, y + 43.0, 20.0, TEXT, detail, 200.0, false);
                    self.text(MARGIN + w - 18.0, y + 43.0, 22.0, TEXT, "›", 16.0, false);
                    right = vw + 52.0;
                } else if !detail.is_empty() {
                    let dw = measure(detail, 18.0).min(180.0);
                    self.text(MARGIN + w - 18.0 - dw, y + 43.0, 18.0, if chosen { TEXT } else { MUTED }, detail, 180.0, false);
                    right = dw + 28.0;
                }
                self.text(MARGIN + 18.0, y + 43.0, 21.0, TEXT, &row.label, w - 18.0 - right - 10.0, chosen);
            }
        }
    }
}

/// The picture; `scroll` is kept between pictures.
pub fn draw(screen: &Screen, scroll: &mut usize) -> Vec<u8> {
    let mut p = Painter { px: vec![255; W * H * 4], scroll: *scroll };
    for (y, line) in p.px.chunks_exact_mut(W * 4).enumerate() {
        let t = y as f32 / (H - 1) as f32;
        let c: Vec<u8> = BG_TOP.iter().zip(BG_BOTTOM).map(|(a, b)| (f32::from(*a) + (f32::from(b) - f32::from(*a)) * t) as u8).collect();
        line.chunks_exact_mut(4).for_each(|px| px[..3].copy_from_slice(&c));
    }
    let w = W as f32 - 2.0 * MARGIN;
    p.text(MARGIN, 92.0, 34.0, TEXT, &screen.title, w, true);
    let on_tabs = screen.selected.is_none();
    p.rect([MARGIN, TABS_Y, w, TABS_H], ROW, 1.0, TABS_H / 2.0);
    p.strip(&screen.tabs, screen.tab, [MARGIN + 3.0, TABS_Y + 4.0, w - 6.0, TABS_H - 8.0], if on_tabs { 1.0 } else { 0.6 });
    if on_tabs {
        p.text(9.0, TABS_Y + 34.0, 24.0, MUTED, "‹", 16.0, false);
        p.text(W as f32 - 23.0, TABS_Y + 34.0, 24.0, MUTED, "›", 16.0, false);
    }
    let mut top = ROWS_Y;
    if let Some(banner) = screen.banner.as_deref().filter(|b| !b.is_empty()) {
        p.rect([MARGIN, top, w, 96.0], ROW, 1.0, 18.0);
        p.text(MARGIN + 20.0, top + 38.0, 18.0, MUTED, "Look", w - 40.0, false);
        p.text(MARGIN + 20.0, top + 74.0, 28.0, TEXT, banner, w - 40.0, true);
        top += 116.0;
    }
    let fits = (((FOOTER_Y - 40.0 - top) / ROW_H) as usize).max(1);
    let chosen = screen.selected.unwrap_or(0);
    p.scroll = if on_tabs { 0 } else { p.scroll.clamp((chosen + 1).saturating_sub(fits), chosen) };
    p.scroll = p.scroll.min(screen.rows.len().saturating_sub(fits));
    for (i, row) in screen.rows.iter().enumerate().skip(p.scroll).take(fits) {
        p.row(row, top + (i - p.scroll) as f32 * ROW_H, screen.selected == Some(i));
    }
    if screen.rows.len() > fits {
        let (track, n) = (fits as f32 * ROW_H, screen.rows.len() as f32);
        let bar = (track * fits as f32 / n).max(24.0);
        let at = (track - bar) * p.scroll as f32 / (n - fits as f32);
        p.rect([W as f32 - 12.0, top + at, 4.0, bar], LINE, 1.0, 2.0);
    }
    if let Some(footer) = &screen.footer {
        let fw = measure(footer, 18.0).min(w);
        p.text((W as f32 - fw) / 2.0, FOOTER_Y, 18.0, MUTED, footer, w, false);
    }
    *scroll = p.scroll;
    p.px
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_text_is_cut_to_its_room() {
        let t = fit("Join a lobby with a very long name", 21.0, 150.0);
        assert!(t.ends_with('…') && measure(&t, 21.0) <= 150.0, "{t}");
        assert_eq!(fit("Short", 21.0, 150.0), "Short");
    }

    #[test]
    fn the_chosen_row_is_always_shown() {
        let rows = (0..40).map(|i| Row { kind: "action".into(), label: i.to_string(), ..Row::default() }).collect();
        let mut s = Screen { tabs: vec!["A".into()], rows, selected: Some(39), ..Screen::default() };
        let mut scroll = 0;
        assert_eq!(draw(&s, &mut scroll).len(), W * H * 4);
        assert_eq!(scroll, 30);
        s.selected = Some(3);
        draw(&s, &mut scroll);
        assert_eq!(scroll, 3);
        s.rows.truncate(2);
        s.selected = Some(500);
        draw(&s, &mut scroll);
        assert_eq!(scroll, 0);
    }
}
