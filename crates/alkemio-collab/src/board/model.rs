// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::BoardRect;
use serde_json::Value;

use super::BoardElement;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Rectangle,
    Diamond,
    Ellipse,
    Arrow,
    Line,
    Freedraw,
    Text,
    Image,
    Frame,
    MagicFrame,
    Embeddable,
    Iframe,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Element {
    pub raw: BoardElement,
    pub kind: Kind,
    pub rect: BoardRect,
    pub angle: f64,
    pub opacity: f64,
}

impl Element {
    pub fn read(raw: BoardElement) -> Option<Self> {
        if raw.value("isDeleted").and_then(Value::as_bool) == Some(true) {
            return None;
        }
        let kind = match raw.string("type")? {
            "rectangle" => Kind::Rectangle,
            "diamond" => Kind::Diamond,
            "ellipse" => Kind::Ellipse,
            "arrow" => Kind::Arrow,
            "line" => Kind::Line,
            "freedraw" => Kind::Freedraw,
            "text" => Kind::Text,
            "image" => Kind::Image,
            "frame" => Kind::Frame,
            "magicframe" => Kind::MagicFrame,
            "embeddable" => Kind::Embeddable,
            "iframe" => Kind::Iframe,
            _ => return None,
        };
        let rect = BoardRect {
            x: raw.number("x", 0.0),
            y: raw.number("y", 0.0),
            width: raw.number("width", 0.0),
            height: raw.number("height", 0.0),
        };
        if !rect.is_valid() {
            return None;
        }
        let angle = raw.number("angle", 0.0);
        let opacity = (raw.number("opacity", 100.0) / 100.0).clamp(0.0, 1.0);
        Some(Self {
            raw,
            kind,
            rect,
            angle,
            opacity,
        })
    }

    pub fn is_frame(&self) -> bool {
        matches!(self.kind, Kind::Frame | Kind::MagicFrame)
    }
}

impl BoardElement {
    pub fn index(&self) -> &str {
        self.string("index").unwrap_or_default()
    }
    pub(super) fn value(&self, key: &str) -> Option<&Value> {
        self.fields.get(key)
    }
    pub(super) fn string(&self, key: &str) -> Option<&str> {
        self.value(key).and_then(Value::as_str)
    }
    pub(super) fn number(&self, key: &str, default: f64) -> f64 {
        self.value(key)
            .and_then(Value::as_f64)
            .filter(|n| n.is_finite())
            .unwrap_or(default)
    }
    pub(super) fn points(&self) -> Vec<[f64; 2]> {
        self.value("points")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|point| {
                let pair = point.as_array()?;
                Some([pair.first()?.as_f64()?, pair.get(1)?.as_f64()?])
            })
            .collect()
    }
}
