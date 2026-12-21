// SPDX-License-Identifier: EUPL-1.2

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
) -> (String, f64, f64) {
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
    (lines.join("\n"), width, lines.len() as f64 * size * ratio)
}
