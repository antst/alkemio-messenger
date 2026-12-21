// SPDX-License-Identifier: EUPL-1.2

//! AKDL starts with `AKDL` and the LE u16 version. Each op has a u8
//! tag. Coordinates, widths, dash lengths and phase are LE f64. Colors are
//! four bytes in RGBA order. Array counts and UTF-8 byte lengths are LE u32.
//! Font IDs are LE u16. Rules, cap, join, alignment, kind and flags are u8.
//! Rectangles are x, y, width, height. There is no padding or terminator.
//! Version 2 adds a vector tile fill. Streams without tiles retain version 1.

use crate::protocol;
use alkemio_domain::{BoardRect, DomainResult};

pub type Color = [u8; 4];
const MAGIC: &[u8] = b"AKDL";
const VERSION_1: u16 = 1;
const VERSION_2: u16 = 2;

/// One repeating square cell, painted inside the current path's fill rule.
/// The tile starts at local origin, rotates around that origin, and repeats
/// by `size` along both axes. Both stroke endpoints have the same height.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct TilingFill {
    pub color: Color,
    pub size: f64,
    pub angle: f64,
    pub width: f64,
    pub edge_y: f64,
    pub middle_y: f64,
    pub zigzag: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Op {
    PathBegin(u8),
    Move([f64; 2]),
    Line([f64; 2]),
    Quad([f64; 4]),
    Cubic([f64; 6]),
    Close,
    Fill(Color),
    TileFill(TilingFill),
    Stroke {
        color: Color,
        width: f64,
        cap: u8,
        join: u8,
        dashes: Vec<f64>,
        phase: f64,
    },
    TextLine {
        font: u16,
        size: f64,
        color: Color,
        x: f64,
        baseline: f64,
        width: f64,
        align: u8,
        text: String,
    },
    Image {
        file_id: String,
        dst: BoardRect,
        crop: BoardRect,
        flip: u8,
    },
    Placeholder {
        kind: u8,
        rect: BoardRect,
        label: String,
    },
}

pub fn encode(ops: &[Op]) -> Vec<u8> {
    let version = if ops.iter().any(|op| matches!(op, Op::TileFill(_))) {
        VERSION_2
    } else {
        VERSION_1
    };
    let mut out = Encoder(MAGIC.to_vec());
    out.0.extend(version.to_le_bytes());
    for op in ops {
        match op {
            Op::PathBegin(rule) => out.0.extend([1, *rule]),
            Op::Move(p) => {
                out.0.push(2);
                out.numbers(p);
            }
            Op::Line(p) => {
                out.0.push(3);
                out.numbers(p);
            }
            Op::Quad(p) => {
                out.0.push(4);
                out.numbers(p);
            }
            Op::Cubic(p) => {
                out.0.push(5);
                out.numbers(p);
            }
            Op::Close => out.0.push(6),
            Op::Fill(c) => {
                out.0.push(7);
                out.0.extend(c);
            }
            Op::TileFill(tile) => {
                out.0.push(12);
                out.0.extend(tile.color);
                out.numbers(&[
                    tile.size,
                    tile.angle,
                    tile.width,
                    tile.edge_y,
                    tile.middle_y,
                ]);
                out.0.push(u8::from(tile.zigzag));
            }
            Op::Stroke {
                color,
                width,
                cap,
                join,
                dashes,
                phase,
            } => {
                out.0.push(8);
                out.0.extend(color);
                out.numbers(&[*width]);
                out.0.extend([*cap, *join]);
                out.len(dashes.len());
                out.numbers(dashes);
                out.numbers(&[*phase]);
            }
            Op::TextLine {
                font,
                size,
                color,
                x,
                baseline,
                width,
                align,
                text,
            } => {
                out.0.push(9);
                out.0.extend(font.to_le_bytes());
                out.numbers(&[*size]);
                out.0.extend(color);
                out.numbers(&[*x, *baseline, *width]);
                out.0.push(*align);
                out.text(text);
            }
            Op::Image {
                file_id,
                dst,
                crop,
                flip,
            } => {
                out.0.push(10);
                out.text(file_id);
                out.rect(*dst);
                out.rect(*crop);
                out.0.push(*flip);
            }
            Op::Placeholder { kind, rect, label } => {
                out.0.extend([11, *kind]);
                out.rect(*rect);
                out.text(label);
            }
        }
    }
    out.0
}

struct Encoder(Vec<u8>);
impl Encoder {
    fn numbers(&mut self, values: &[f64]) {
        for n in values {
            self.0.extend(n.to_le_bytes());
        }
    }
    fn len(&mut self, n: usize) {
        self.0.extend(
            u32::try_from(n)
                .expect("AKDL uses u32 lengths")
                .to_le_bytes(),
        );
    }
    fn text(&mut self, s: &str) {
        self.len(s.len());
        self.0.extend(s.as_bytes());
    }
    fn rect(&mut self, r: BoardRect) {
        self.numbers(&[r.x, r.y, r.width, r.height]);
    }
}

pub fn decode(data: &[u8]) -> DomainResult<Vec<Op>> {
    let mut input = Decoder(
        data.strip_prefix(MAGIC)
            .ok_or_else(|| protocol("unknown AKDL header"))?,
    );
    let version = u16::from_le_bytes(input.fixed()?);
    if !matches!(version, VERSION_1 | VERSION_2) {
        return Err(protocol("unknown AKDL version"));
    }
    let mut ops = Vec::new();
    let mut path = false;
    let mut has_point = false;
    while !input.0.is_empty() {
        let op = match input.byte()? {
            1 => {
                path = true;
                has_point = false;
                Op::PathBegin(input.variant(1)?)
            }
            2 if path => {
                has_point = true;
                Op::Move(input.numbers()?)
            }
            3 if has_point => Op::Line(input.numbers()?),
            4 if has_point => Op::Quad(input.numbers()?),
            5 if has_point => Op::Cubic(input.numbers()?),
            6 if has_point => Op::Close,
            7 if has_point => Op::Fill(input.fixed()?),
            8 if has_point => {
                let color = input.fixed()?;
                let width = input.nonnegative()?;
                let cap = input.variant(2)?;
                let join = input.variant(2)?;
                let count = input.len()?;
                if count > input.0.len() / 8 {
                    return Err(protocol("truncated AKDL dash array"));
                }
                let dashes = (0..count)
                    .map(|_| input.nonnegative())
                    .collect::<DomainResult<_>>()?;
                Op::Stroke {
                    color,
                    width,
                    cap,
                    join,
                    dashes,
                    phase: input.number()?,
                }
            }
            9 => Op::TextLine {
                font: u16::from_le_bytes(input.fixed()?),
                size: input.nonnegative()?,
                color: input.fixed()?,
                x: input.number()?,
                baseline: input.number()?,
                width: input.nonnegative()?,
                align: input.variant(2)?,
                text: input.text()?,
            },
            10 => Op::Image {
                file_id: input.text()?,
                dst: input.rect()?,
                crop: input.rect()?,
                flip: input.variant(3)?,
            },
            11 => Op::Placeholder {
                kind: input.variant(2)?,
                rect: input.rect()?,
                label: input.text()?,
            },
            12 if version == VERSION_2 && has_point => {
                let color = input.fixed()?;
                let size = input.number()?;
                let angle = input.number()?;
                let width = input.number()?;
                let edge_y = input.number()?;
                let middle_y = input.number()?;
                let zigzag = input.variant(1)? != 0;
                if size <= 0.0
                    || width <= 0.0
                    || width > size
                    || !(0.0..=size).contains(&edge_y)
                    || !(0.0..=size).contains(&middle_y)
                {
                    return Err(protocol("invalid AKDL tile geometry"));
                }
                Op::TileFill(TilingFill {
                    color,
                    size,
                    angle,
                    width,
                    edge_y,
                    middle_y,
                    zigzag,
                })
            }
            _ => return Err(protocol("unexpected AKDL operation")),
        };
        if matches!(
            op,
            Op::TextLine { .. } | Op::Image { .. } | Op::Placeholder { .. }
        ) {
            path = false;
            has_point = false;
        }
        ops.push(op);
    }
    Ok(ops)
}

struct Decoder<'a>(&'a [u8]);
impl<'a> Decoder<'a> {
    fn bytes(&mut self, n: usize) -> DomainResult<&'a [u8]> {
        let (head, tail) = self
            .0
            .split_at_checked(n)
            .ok_or_else(|| protocol("truncated AKDL operation"))?;
        self.0 = tail;
        Ok(head)
    }
    fn fixed<const N: usize>(&mut self) -> DomainResult<[u8; N]> {
        Ok(self.bytes(N)?.try_into().unwrap())
    }
    fn byte(&mut self) -> DomainResult<u8> {
        Ok(self.fixed::<1>()?[0])
    }
    fn variant(&mut self, last: u8) -> DomainResult<u8> {
        let v = self.byte()?;
        if v <= last {
            Ok(v)
        } else {
            Err(protocol("invalid AKDL field"))
        }
    }
    fn len(&mut self) -> DomainResult<usize> {
        Ok(u32::from_le_bytes(self.fixed()?) as usize)
    }
    fn number(&mut self) -> DomainResult<f64> {
        let n = f64::from_le_bytes(self.fixed()?);
        if n.is_finite() {
            Ok(n)
        } else {
            Err(protocol("non-finite AKDL coordinate"))
        }
    }
    fn nonnegative(&mut self) -> DomainResult<f64> {
        let n = self.number()?;
        if n >= 0.0 {
            Ok(n)
        } else {
            Err(protocol("negative AKDL dimension"))
        }
    }
    fn numbers<const N: usize>(&mut self) -> DomainResult<[f64; N]> {
        let mut values = [0.0; N];
        for n in &mut values {
            *n = self.number()?;
        }
        Ok(values)
    }
    fn text(&mut self) -> DomainResult<String> {
        let len = self.len()?;
        String::from_utf8(self.bytes(len)?.to_vec()).map_err(protocol)
    }
    fn rect(&mut self) -> DomainResult<BoardRect> {
        let [x, y, width, height] = self.numbers()?;
        let r = BoardRect {
            x,
            y,
            width,
            height,
        };
        if r.is_valid() {
            Ok(r)
        } else {
            Err(protocol("invalid AKDL rectangle"))
        }
    }
}
