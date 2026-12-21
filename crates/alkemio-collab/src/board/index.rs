// SPDX-License-Identifier: EUPL-1.2

// Base-62 variable-length integer and midpoint algorithm from the CC0
// fractional-indexing package by David Greenspan.
use alkemio_domain::DomainResult;

use crate::protocol;

const DIGITS: &[u8] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const LOWEST: &str = "A00000000000000000000000000";

fn digit(ch: u8) -> usize {
    DIGITS.binary_search(&ch).expect("validated digit")
}

fn parts(key: &str) -> DomainResult<(&str, &str)> {
    let len = match key.as_bytes().first() {
        Some(head @ b'a'..=b'z') => usize::from(head - b'a') + 2,
        Some(head @ b'A'..=b'Z') => usize::from(b'Z' - head) + 2,
        _ => return Err(protocol("invalid fractional index head")),
    };
    if key.len() < len
        || !key.bytes().all(|c| c.is_ascii_alphanumeric())
        || key[len..].ends_with('0')
        || key == LOWEST
    {
        return Err(protocol("invalid fractional index"));
    }
    Ok(key.split_at(len))
}

fn move_integer(key: &str, up: bool) -> Option<String> {
    let mut bytes = key.as_bytes().to_vec();
    let limit = if up { 61 } else { 0 };
    let wrap = if up { b'0' } else { b'z' };
    for ch in bytes[1..].iter_mut().rev() {
        let n = digit(*ch);
        if n != limit {
            *ch = DIGITS[if up { n + 1 } else { n - 1 }];
            return String::from_utf8(bytes).ok();
        }
        *ch = wrap;
    }
    let head = bytes[0];
    match (head, up) {
        (b'Z', true) => return Some("a0".into()),
        (b'a', false) => return Some("Zz".into()),
        (b'z', true) | (b'A', false) => return None,
        _ => {}
    }
    bytes[0] = if up { head + 1 } else { head - 1 };
    if up == head.is_ascii_lowercase() {
        bytes.push(wrap);
    } else {
        bytes.pop();
    }
    String::from_utf8(bytes).ok()
}

fn middle(mut left: &[u8], mut right: Option<&[u8]>) -> String {
    let mut result = String::new();
    loop {
        if let Some(b) = right {
            let prefix = b
                .iter()
                .enumerate()
                .take_while(|(i, ch)| left.get(*i).copied().unwrap_or(b'0') == **ch)
                .count();
            result.extend(b[..prefix].iter().map(|&ch| char::from(ch)));
            left = &left[prefix.min(left.len())..];
            right = Some(&b[prefix..]);
        }
        let a = left.first().map_or(0, |&ch| digit(ch));
        let b = right.map_or(DIGITS.len(), |b| digit(b[0]));
        if b - a > 1 {
            result.push(char::from(DIGITS[(a + b).div_ceil(2)]));
            return result;
        }
        if let Some(b) = right.filter(|b| b.len() > 1) {
            result.push(char::from(b[0]));
            return result;
        }
        result.push(char::from(DIGITS[a]));
        left = left.get(1..).unwrap_or_default();
        right = None;
    }
}

/// Generates an Excalidraw-compatible order key strictly between its neighbours.
pub fn index_between(left: Option<&str>, right: Option<&str>) -> DomainResult<String> {
    if matches!((left, right), (Some(a), Some(b)) if a >= b) {
        return Err(protocol("fractional index neighbours must be ordered"));
    }
    let a = left.map(parts).transpose()?;
    let b = right.map(parts).transpose()?;
    match (a, b) {
        (None, None) => Ok("a0".into()),
        (None, Some((integer, fraction))) => {
            if integer == LOWEST {
                Ok(format!(
                    "{integer}{}",
                    middle(&[], Some(fraction.as_bytes()))
                ))
            } else if fraction.is_empty() {
                move_integer(integer, false).ok_or_else(|| protocol("no preceding index"))
            } else {
                Ok(integer.into())
            }
        }
        (Some((integer, fraction)), None) => Ok(move_integer(integer, true)
            .unwrap_or_else(|| format!("{integer}{}", middle(fraction.as_bytes(), None)))),
        (Some((a, fa)), Some((b, fb))) if a == b => {
            Ok(format!("{a}{}", middle(fa.as_bytes(), Some(fb.as_bytes()))))
        }
        (Some((a, fa)), Some(_)) => {
            if let Some(next) = move_integer(a, true).filter(|next| Some(next.as_str()) < right) {
                Ok(next)
            } else {
                Ok(format!("{a}{}", middle(fa.as_bytes(), None)))
            }
        }
    }
}
