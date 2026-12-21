// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{BoardRect, DomainResult};

use super::{BoardElement, binding::box_of};
use crate::protocol;

const TEXT_PADDING: f64 = 5.;

fn container_ratio(container: &BoardElement) -> f64 {
    match container.string("type") {
        Some("ellipse") => std::f64::consts::FRAC_1_SQRT_2,
        Some("diamond") => 0.5,
        _ => 1.,
    }
}

pub(super) fn available_width(container: &BoardElement) -> f64 {
    ((box_of(container).width * container_ratio(container)).round() - 2. * TEXT_PADDING).max(1.)
}

pub(super) fn position(container: BoardRect, width: f64, height: f64) -> BoardRect {
    BoardRect {
        x: container.x + (container.width - width) / 2.,
        y: container.y + ((container.height - height) / 2.).max(TEXT_PADDING),
        width,
        height,
    }
}

/// Keep the text measured at the inscribed width. Grow a container when a
/// glyph cannot fit, or when wrapping requires more vertical space.
pub(super) fn reflow(
    container: &BoardElement,
    content: &str,
    font: u16,
    size: f64,
) -> DomainResult<(String, BoardRect, BoardRect)> {
    let (wrapped, width, height) = measure(content, font, size, Some(available_width(container)))?;
    let mut bounds = box_of(container);
    let ratio = container_ratio(container);
    bounds.width = bounds.width.max((width + 2. * TEXT_PADDING) / ratio);
    bounds.height = bounds.height.max((height + 2. * TEXT_PADDING) / ratio);
    if !bounds.is_valid() {
        return Err(protocol("bound whiteboard text exceeds the numeric range"));
    }
    Ok((wrapped, position(bounds, width, height), bounds))
}

/// Helvetica advance widths for printable ASCII in thousandths of an em.
const HELVETICA: [u16; 95] = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556,
    556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667,
    611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667,
    667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500,
    222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
];

fn advance(c: char, font: u16) -> f64 {
    if matches!(c,'\u{300}'..='\u{36f}'|'\u{fe00}'..='\u{fe0f}'|'\u{200d}') {
        return 0.;
    }
    if font == 3 {
        return 0.6;
    }
    match c {
        ' '..='~' => f64::from(HELVETICA[c as usize - 32]) / 1000.,
        '\t' => 1.112,
        '\u{2e80}'..='\u{9fff}' | '\u{ac00}'..='\u{d7af}' | '\u{1f000}'..='\u{1faff}' => 1.,
        _ => 0.556,
    }
}

pub(super) fn measure(
    text: &str,
    font: u16,
    size: f64,
    max_width: Option<f64>,
) -> DomainResult<(String, f64, f64)> {
    let mut lines = Vec::new();
    for paragraph in text.split('\n') {
        let Some(limit) = max_width else {
            lines.push(paragraph.to_owned());
            continue;
        };
        let mut line = String::new();
        let mut width = 0.;
        for token in paragraph.split_inclusive(char::is_whitespace) {
            let w = token.chars().map(|c| advance(c, font) * size).sum::<f64>();
            if !line.is_empty() && width + w > limit {
                lines.push(std::mem::take(&mut line));
                width = 0.;
            }
            if w <= limit {
                line.push_str(token);
                width += w;
                continue;
            }
            for char in token.chars() {
                let w = advance(char, font) * size;
                if !line.is_empty() && width + w > limit {
                    lines.push(std::mem::take(&mut line));
                    width = 0.;
                }
                line.push(char);
                width += w;
            }
        }
        lines.push(line);
    }
    let ratio = match font {
        2 | 7 | 9 => 1.15,
        3 => 1.2,
        _ => 1.25,
    };
    let width = lines
        .iter()
        .map(|line| line.chars().map(|c| advance(c, font) * size).sum::<f64>())
        .fold(0., f64::max);
    let height = lines.len() as f64 * size * ratio;
    if !width.is_finite() || !height.is_finite() {
        return Err(protocol("whiteboard text exceeds the numeric range"));
    }
    Ok((lines.join("\n"), width, height))
}
