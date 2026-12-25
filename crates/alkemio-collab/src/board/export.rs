// SPDX-License-Identifier: EUPL-1.2

use std::{collections::BTreeMap, fmt::Write, io::Write as IoWrite};

use alkemio_domain::{BoardRect, DomainError, DomainResult};

use super::{
    akdl::{self, Color, Op, TilingFill},
    geometry::color,
    scene::{Scene, intersection, union},
};

fn extent(scene: &Scene, frame: Option<&str>) -> DomainResult<BoardRect> {
    let r = if let Some(id) = frame {
        scene
            .frames()
            .iter()
            .find(|f| f.id == id)
            .map(|f| f.rect())
            .ok_or_else(|| DomainError::NotFound("whiteboard frame not found".into()))?
    } else {
        scene
            .frames()
            .iter()
            .fold(scene.bounds().unwrap_or_default(), |bounds, frame| {
                // Include the screen-independent print label above each frame.
                let label = BoardRect {
                    x: frame.x,
                    y: frame.y - 17.0,
                    width: frame.name.chars().count() as f64 * 8.0,
                    height: 12.0,
                };
                union(bounds, label)
            })
    };
    if !r.is_valid() {
        return Err(crate::protocol(
            "whiteboard export extent cannot be represented",
        ));
    }
    Ok(BoardRect {
        width: r.width.max(1.0),
        height: r.height.max(1.0),
        ..r
    })
}

fn xml(value: &str) -> String {
    let mut out = String::new();
    for c in value.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\u{9}'
            | '\u{a}'
            | '\u{d}'
            | '\u{20}'..='\u{d7ff}'
            | '\u{e000}'..='\u{fffd}'
            | '\u{10000}'..='\u{10ffff}' => out.push(c),
            _ => {}
        }
    }
    out
}

fn rgb([r, g, b, _]: Color) -> String {
    format!("#{r:02x}{g:02x}{b:02x}")
}
fn srect(r: BoardRect) -> String {
    format!(
        "x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\"",
        r.x, r.y, r.width, r.height
    )
}
fn font_family(id: u16) -> &'static str {
    match id {
        2 | 7 | 9 => "Liberation Sans, Helvetica, sans-serif",
        3 => "monospace",
        _ => "sans-serif",
    }
}

pub(super) fn svg(scene: &Scene, frame_id: Option<&str>) -> DomainResult<String> {
    let page = extent(scene, frame_id)?;
    let mut out = format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"{} {} {} {}\">\n<rect {} fill=\"{}\"/>\n",
        page.x,
        page.y,
        page.width,
        page.height,
        srect(page),
        xml(scene.background())
    );
    for (i, item) in scene.items().enumerate() {
        if intersection(item.bounds, page).is_none() {
            continue;
        }
        if let Some(clip) = item.clip {
            writeln!(
                out,
                "<clipPath id=\"clip{i}\"><rect {}/></clipPath><g clip-path=\"url(#clip{i})\">",
                srect(clip)
            )
            .unwrap();
        }
        writeln!(out,"<g data-element=\"{}\" opacity=\"{}\" transform=\"translate({} {}) rotate({} {} {})\">",xml(&item.id),item.opacity,item.x,item.y,item.angle.to_degrees(),item.width/2.0,item.height/2.0).unwrap();
        let mut path = String::new();
        let mut rule = 0;
        for (op_index, op) in akdl::decode(&item.ops)?.into_iter().enumerate() {
            match op {
                Op::PathBegin(r) => {
                    path.clear();
                    rule = r;
                }
                Op::Move([x, y]) => write!(path, "M{x} {y} ").unwrap(),
                Op::Line([x, y]) => write!(path, "L{x} {y} ").unwrap(),
                Op::Quad([a, b, x, y]) => write!(path, "Q{a} {b} {x} {y} ").unwrap(),
                Op::Cubic([a, b, c, d, x, y]) => write!(path, "C{a} {b} {c} {d} {x} {y} ").unwrap(),
                Op::Close => path.push_str("Z "),
                Op::Fill(c) => writeln!(
                    out,
                    "<path d=\"{path}\" fill=\"{}\" fill-opacity=\"{}\" fill-rule=\"{}\"/>",
                    rgb(c),
                    f64::from(c[3]) / 255.0,
                    if rule == 0 { "nonzero" } else { "evenodd" }
                )
                .unwrap(),
                Op::TileFill(tile) => {
                    let id = format!("tile{i}-{op_index}");
                    svg_tile(&mut out, &id, tile);
                    writeln!(
                        out,
                        "<path d=\"{path}\" fill=\"url(#{id})\" fill-rule=\"{}\"/>",
                        if rule == 0 { "nonzero" } else { "evenodd" }
                    )
                    .unwrap();
                }
                Op::Stroke {
                    color: c,
                    width,
                    cap,
                    join,
                    dashes,
                    phase,
                } => {
                    let (cap, join) = (
                        ["butt", "round", "square"][usize::from(cap)],
                        ["miter", "round", "bevel"][usize::from(join)],
                    );
                    write!(out,"<path d=\"{path}\" fill=\"none\" stroke=\"{}\" stroke-opacity=\"{}\" stroke-width=\"{width}\" stroke-linecap=\"{cap}\" stroke-linejoin=\"{join}\"",rgb(c),f64::from(c[3])/255.0).unwrap();
                    if !dashes.is_empty() {
                        write!(
                            out,
                            " stroke-dasharray=\"{}\" stroke-dashoffset=\"{phase}\"",
                            dashes
                                .iter()
                                .map(f64::to_string)
                                .collect::<Vec<_>>()
                                .join(" ")
                        )
                        .unwrap();
                    }
                    out.push_str("/>\n");
                }
                Op::TextLine {
                    font,
                    size,
                    color: c,
                    x,
                    baseline,
                    align,
                    text,
                    ..
                } => svg_text(&mut out, [x, baseline], font, size, c, align, &text),
                Op::Placeholder { rect, label, .. } => svg_placeholder(&mut out, rect, &label),
                Op::Image {
                    file_id,
                    dst,
                    crop,
                    flip,
                } => {
                    if let Some(id) = scene.asset(&file_id)
                        && crop.width > 0.0
                        && crop.height > 0.0
                    {
                        let (sx, sy) = (
                            if flip & 1 == 0 { 1 } else { -1 },
                            if flip & 2 == 0 { 1 } else { -1 },
                        );
                        writeln!(out,"<g transform=\"translate({} {}) scale({sx} {sy})\"><svg {} viewBox=\"{} {} {} {}\" preserveAspectRatio=\"none\" overflow=\"hidden\"><image href=\"/api/files/{}\" width=\"1\" height=\"1\" preserveAspectRatio=\"none\"/></svg></g>",if sx<0 {2.0*dst.x+dst.width} else {0.0},if sy<0 {2.0*dst.y+dst.height} else {0.0},srect(dst),crop.x,crop.y,crop.width,crop.height,xml(id)).unwrap();
                    } else {
                        svg_placeholder(&mut out, dst, "Image unavailable");
                    }
                }
            }
        }
        out.push_str("</g>\n");
        if item.clip.is_some() {
            out.push_str("</g>\n");
        }
    }
    if frame_id.is_none() {
        for frame in scene.frames() {
            svg_text(
                &mut out,
                [frame.x, frame.y - 5.0],
                2,
                12.0,
                [85, 85, 92, 255],
                0,
                &frame.name,
            );
        }
    }
    out.push_str("</svg>\n");
    Ok(out)
}

fn svg_tile(out: &mut String, id: &str, tile: TilingFill) {
    let TilingFill {
        color,
        size,
        angle,
        width,
        edge_y,
        middle_y,
        zigzag,
    } = tile;
    let mid = size / 2.0;
    let line = if zigzag {
        format!("L{mid} {middle_y} L{size} {edge_y}")
    } else {
        format!("Q{mid} {middle_y} {size} {edge_y}")
    };
    writeln!(out, "<pattern id=\"{id}\" patternUnits=\"userSpaceOnUse\" width=\"{size}\" height=\"{size}\" patternTransform=\"rotate({})\"><path d=\"M0 {edge_y} {line}\" fill=\"none\" stroke=\"{}\" stroke-opacity=\"{}\" stroke-width=\"{width}\" stroke-linejoin=\"round\"/></pattern>", angle.to_degrees(), rgb(color), f64::from(color[3])/255.0).unwrap();
}

fn svg_text(
    out: &mut String,
    [x, y]: [f64; 2],
    font: u16,
    size: f64,
    c: Color,
    align: u8,
    text: &str,
) {
    writeln!(out,"<text x=\"{x}\" y=\"{y}\" font-family=\"{}\" font-size=\"{size}\" fill=\"{}\" fill-opacity=\"{}\" text-anchor=\"{}\" xml:space=\"preserve\">{}</text>",font_family(font),rgb(c),f64::from(c[3])/255.0,["start","middle","end"][usize::from(align)],xml(text)).unwrap();
}

fn svg_placeholder(out: &mut String, r: BoardRect, label: &str) {
    writeln!(
        out,
        "<rect {} fill=\"#f1f3f5\" stroke=\"#868e96\"/>",
        srect(r)
    )
    .unwrap();
    svg_text(
        out,
        [r.x + 6.0, r.y + 16.0],
        2,
        11.0,
        [70, 70, 78, 255],
        0,
        label,
    );
}

/// A decoded scene image supplied by the caller. PDF wraps these original
/// image pixels in an XObject. Paths and text stay vector on the same page.
pub struct PdfImage {
    width: u32,
    height: u32,
    rgba: Vec<u8>,
}

impl PdfImage {
    pub fn from_rgba(width: u32, height: u32, rgba: Vec<u8>) -> DomainResult<Self> {
        let length = (width as usize)
            .checked_mul(height as usize)
            .and_then(|n| n.checked_mul(4));
        if width == 0 || height == 0 || length != Some(rgba.len()) {
            return Err(crate::protocol("invalid whiteboard PDF image dimensions"));
        }
        Ok(Self {
            width,
            height,
            rgba,
        })
    }
}

/// The overview is page one, followed by pages clipped to the individual
/// frames. Selecting a frame produces a single page with that frame's bounds.
pub(super) fn pdf(
    scene: &Scene,
    frame_id: Option<&str>,
    images: &BTreeMap<String, PdfImage>,
) -> DomainResult<Vec<u8>> {
    let mut builder = Pdf::default();
    let catalog = builder.add(String::new());
    let pages = builder.add(String::new());
    let helvetica = builder.add(
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".into(),
    );
    let courier = builder.add(
        "<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>".into(),
    );
    let mut sheets = vec![(extent(scene, frame_id)?, frame_id.is_none())];
    if frame_id.is_none() {
        sheets.extend(scene.frames().iter().map(|f| {
            let r = f.rect();
            (
                BoardRect {
                    width: r.width.max(1.0),
                    height: r.height.max(1.0),
                    ..r
                },
                false,
            )
        }));
    }
    let mut resources = String::new();
    let mut image_names = BTreeMap::new();
    for (index, (file_id, pixels)) in images.iter().enumerate() {
        let name = format!("Im{index}");
        let object = builder.image(pixels);
        write!(resources, "/{name} {object} 0 R ").unwrap();
        image_names.insert(file_id.as_str(), name);
    }
    let mut page_ids = Vec::new();
    for (rect, overview) in sheets {
        // Preserve the full scene in PDF 1.4's physical page range. Only the
        // output scale changes. These dimensions never affect the scene.
        let scale = (14_400.0 / rect.width.max(rect.height)).min(1.0);
        let mut canvas = PdfCanvas::new(rect, scale);
        let bg = color(scene.background()).unwrap_or([255; 4]);
        canvas.color(bg, 1.0, false);
        canvas.rect(rect);
        canvas.contents.push_str("f\n");
        for item in scene.items() {
            if intersection(rect, item.bounds).is_none() {
                continue;
            }
            canvas.contents.push_str("q\n");
            if let Some(clip) = item.clip {
                canvas.rect(clip);
                canvas.contents.push_str("W n\n");
            }
            let (s, c) = item.angle.sin_cos();
            let (x, y) = (item.width / 2.0, item.height / 2.0);
            let tx = item.x + x - c * x + s * y;
            let ty = item.y + y - s * x - c * y;
            let transform = [c, s, -s, c, tx, ty];
            writeln!(canvas.contents, "{} cm", matrix(transform)).unwrap();
            canvas.ops(
                akdl::decode(&item.ops)?,
                item.opacity,
                &image_names,
                transform,
            );
            canvas.contents.push_str("Q\n");
        }
        if overview {
            for frame in scene.frames() {
                canvas.text(
                    [frame.x, frame.y - 5.0],
                    2,
                    12.0,
                    [85, 85, 92, 255],
                    0,
                    &frame.name,
                    1.0,
                );
            }
        }
        canvas.contents.push_str("Q\n");
        let mut states = String::new();
        for (alpha, name) in &canvas.alpha {
            let object = builder.add(format!(
                "<< /Type /ExtGState /ca {} /CA {} >>",
                n(f64::from(*alpha) / 255.0),
                n(f64::from(*alpha) / 255.0)
            ));
            write!(states, "/{name} {object} 0 R ").unwrap();
        }
        let mut pattern_resources = String::new();
        for (index, (tile, transform)) in canvas.patterns.into_iter().enumerate() {
            let object = builder.tile(tile, transform);
            write!(pattern_resources, "/P{index} {object} 0 R ").unwrap();
        }
        let len = canvas.contents.len();
        let stream = builder.add(format!(
            "<< /Length {len} >>\nstream\n{}endstream",
            canvas.contents
        ));
        page_ids.push(builder.add(format!("<< /Type /Page /Parent {pages} 0 R /MediaBox [0 0 {} {}] /Resources << /Font << /F1 {helvetica} 0 R /F2 {courier} 0 R >> /ExtGState << {states} >> /XObject << {resources} >> /Pattern << {pattern_resources} >> >> /Contents {stream} 0 R >>",n((rect.width*scale).max(3.0)),n((rect.height*scale).max(3.0)))));
    }
    let kids = page_ids
        .iter()
        .map(|id| format!("{id} 0 R"))
        .collect::<Vec<_>>()
        .join(" ");
    builder.objects[pages - 1] = format!(
        "<< /Type /Pages /Count {} /Kids [{kids}] >>",
        page_ids.len()
    )
    .into_bytes();
    builder.objects[catalog - 1] = format!("<< /Type /Catalog /Pages {pages} 0 R >>").into_bytes();
    Ok(builder.finish(catalog))
}

fn n(f: f64) -> String {
    // Rust's Display writes a decimal without an exponent. Small nonzero
    // transforms must survive when a wide board is scaled down for a page.
    if f == 0.0 { "0".into() } else { f.to_string() }
}

fn matrix(m: [f64; 6]) -> String {
    m.map(n).join(" ")
}

fn concatenate([a, b, c, d, x, y]: [f64; 6], [e, f, g, h, u, v]: [f64; 6]) -> [f64; 6] {
    [
        a * e + c * f,
        b * e + d * f,
        a * g + c * h,
        b * g + d * h,
        a * u + c * v + x,
        b * u + d * v + y,
    ]
}

#[derive(Default)]
struct Pdf {
    objects: Vec<Vec<u8>>,
}
impl Pdf {
    fn add(&mut self, object: String) -> usize {
        self.objects.push(object.into_bytes());
        self.objects.len()
    }
    fn tile(&mut self, tile: TilingFill, transform: [f64; 6]) -> usize {
        let TilingFill {
            color: [r, g, b, _],
            size,
            angle,
            width,
            edge_y,
            middle_y,
            zigzag,
        } = tile;
        let size_pdf = n(size);
        let (sin, cos) = angle.sin_cos();
        let matrix = matrix(concatenate(transform, [cos, sin, -sin, cos, 0.0, 0.0]));
        let mid = size / 2.0;
        let line = if zigzag {
            format!("{} {} l {} {} l", n(mid), n(middle_y), size_pdf, n(edge_y))
        } else {
            let lift = edge_y + (middle_y - edge_y) * 2.0 / 3.0;
            format!(
                "{} {} {} {} {} {} c",
                n(size / 3.0),
                n(lift),
                n(size / 3.0 * 2.0),
                n(lift),
                size_pdf,
                n(edge_y)
            )
        };
        let contents = format!(
            "{} {} {} RG {} w 1 j 0 {} m {line} S\n",
            n(f64::from(r) / 255.0),
            n(f64::from(g) / 255.0),
            n(f64::from(b) / 255.0),
            n(width),
            n(edge_y)
        );
        let len = contents.len();
        self.add(format!("<< /Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 {size_pdf} {size_pdf}] /XStep {size_pdf} /YStep {size_pdf} /Matrix [{matrix}] /Resources << >> /Length {len} >>\nstream\n{contents}endstream"))
    }

    fn image(&mut self, pixels: &PdfImage) -> usize {
        let width = pixels.width;
        let height = pixels.height;
        let mut rgb = Vec::with_capacity(pixels.rgba.len() / 4 * 3);
        let mut alpha = Vec::with_capacity(pixels.rgba.len() / 4);
        for pixel in pixels.rgba.as_chunks::<4>().0 {
            rgb.extend_from_slice(&pixel[..3]);
            alpha.push(pixel[3]);
        }
        let mask = if alpha.iter().any(|a| *a != 255) {
            let object = self.image_stream(width, height, "DeviceGray", &alpha, "");
            format!(" /SMask {object} 0 R")
        } else {
            String::new()
        };
        self.image_stream(width, height, "DeviceRGB", &rgb, &mask)
    }

    fn image_stream(
        &mut self,
        width: u32,
        height: u32,
        space: &str,
        pixels: &[u8],
        mask: &str,
    ) -> usize {
        let mut object = format!("<< /Type /XObject /Subtype /Image /Width {width} /Height {height} /ColorSpace /{space} /BitsPerComponent 8{mask} /Length {} >>\nstream\n", pixels.len()).into_bytes();
        object.extend_from_slice(pixels);
        object.extend_from_slice(b"\nendstream");
        self.objects.push(object);
        self.objects.len()
    }

    fn finish(self, root: usize) -> Vec<u8> {
        let mut out = "%PDF-1.4\n%âãÏÓ\n".as_bytes().to_vec();
        let mut offsets = Vec::new();
        for (i, object) in self.objects.iter().enumerate() {
            offsets.push(out.len());
            writeln!(out, "{} 0 obj", i + 1).unwrap();
            out.extend_from_slice(object);
            out.extend_from_slice(b"\nendobj\n");
        }
        let start = out.len();
        let count = offsets.len() + 1;
        write!(out, "xref\n0 {count}\n0000000000 65535 f \n").unwrap();
        for offset in offsets {
            writeln!(out, "{offset:010} 00000 n ").unwrap();
        }
        writeln!(
            out,
            "trailer\n<< /Size {count} /Root {root} 0 R >>\nstartxref\n{start}\n%%EOF"
        )
        .unwrap();
        out
    }
}

struct PdfCanvas {
    contents: String,
    alpha: BTreeMap<u8, String>,
    page: [f64; 6],
    patterns: Vec<(TilingFill, [f64; 6])>,
}
impl PdfCanvas {
    fn new(r: BoardRect, scale: f64) -> Self {
        let page = [
            scale,
            0.0,
            0.0,
            -scale,
            -r.x * scale,
            (r.y + r.height) * scale,
        ];
        let mut c = Self {
            contents: format!("q\n{} cm\n", matrix(page)),
            alpha: BTreeMap::new(),
            page,
            patterns: Vec::new(),
        };
        c.rect(r);
        c.contents.push_str("W n\n");
        c
    }
    fn rect(&mut self, r: BoardRect) {
        writeln!(
            self.contents,
            "{} {} {} {} re",
            n(r.x),
            n(r.y),
            n(r.width),
            n(r.height)
        )
        .unwrap();
    }
    fn color(&mut self, [r, g, b, a]: Color, opacity: f64, stroke: bool) {
        let alpha = (f64::from(a) * opacity).round() as u8;
        let name = self
            .alpha
            .entry(alpha)
            .or_insert_with(|| format!("A{alpha}"));
        writeln!(
            self.contents,
            "/{name} gs\n{} {} {} {}",
            n(f64::from(r) / 255.0),
            n(f64::from(g) / 255.0),
            n(f64::from(b) / 255.0),
            if stroke { "RG" } else { "rg" }
        )
        .unwrap();
    }
    #[allow(clippy::too_many_arguments)]
    fn text(
        &mut self,
        [x, y]: [f64; 2],
        font: u16,
        size: f64,
        c: Color,
        align: u8,
        text: &str,
        opacity: f64,
    ) {
        if text.is_empty() {
            return;
        }
        self.color(c, opacity, false);
        let width = (if font == 3 { 0.6 } else { 0.52 }) * size * text.chars().count() as f64;
        let x = x - width * f64::from(align) / 2.0;
        let mut actual = "FEFF".to_owned();
        for ch in text.encode_utf16() {
            write!(actual, "{ch:04X}").unwrap();
        }
        let mut encoded = String::new();
        for ch in text.chars() {
            let ch = win_ansi(ch);
            write!(encoded, "{ch:02X}").unwrap();
        }
        writeln!(self.contents,"/Span << /ActualText <{actual}> >> BDC\nBT /F{} {} Tf 1 0 0 -1 {} {} Tm <{encoded}> Tj ET\nEMC",if font==3 {2} else {1},n(size),n(x),n(y)).unwrap();
    }
    fn placeholder(&mut self, r: BoardRect, label: &str, opacity: f64) {
        self.color([241, 243, 245, 255], opacity, false);
        self.rect(r);
        self.contents.push_str("f\n");
        self.color([134, 142, 150, 255], opacity, true);
        self.contents.push_str("1 w [] 0 d\n");
        self.rect(r);
        self.contents.push_str("S\n");
        self.text(
            [r.x + 6.0, r.y + 16.0],
            2,
            11.0,
            [70, 70, 78, 255],
            0,
            label,
            opacity,
        );
    }
    fn image(&mut self, name: &str, dst: BoardRect, crop: BoardRect, flip: u8, opacity: f64) {
        let w = dst.width / crop.width;
        let h = dst.height / crop.height;
        let (sx, x) = if flip & 1 == 0 {
            (w, dst.x - crop.x * w)
        } else {
            (-w, dst.x + dst.width + crop.x * w)
        };
        let (sy, y) = if flip & 2 == 0 {
            (-h, dst.y + (1.0 - crop.y) * h)
        } else {
            (h, dst.y + dst.height - (1.0 - crop.y) * h)
        };
        self.contents.push_str("q\n");
        self.rect(dst);
        self.contents.push_str("W n\n");
        self.color([0, 0, 0, 255], opacity, false);
        writeln!(
            self.contents,
            "{} 0 0 {} {} {} cm /{name} Do\nQ",
            n(sx),
            n(sy),
            n(x),
            n(y)
        )
        .unwrap();
    }

    fn ops(
        &mut self,
        ops: Vec<Op>,
        opacity: f64,
        images: &BTreeMap<&str, String>,
        transform: [f64; 6],
    ) {
        let mut path = String::new();
        let mut rule = 0;
        let mut pos = [0.0; 2];
        let mut first = pos;
        for op in ops {
            match op {
                Op::PathBegin(r) => {
                    path.clear();
                    rule = r;
                }
                Op::Move([x, y]) => {
                    pos = [x, y];
                    first = pos;
                    writeln!(path, "{} {} m", n(x), n(y)).unwrap();
                }
                Op::Line([x, y]) => {
                    pos = [x, y];
                    writeln!(path, "{} {} l", n(x), n(y)).unwrap();
                }
                Op::Quad([x, y, u, v]) => {
                    let a = pos[0] + (x - pos[0]) * 2.0 / 3.0;
                    let b = pos[1] + (y - pos[1]) * 2.0 / 3.0;
                    let c = u + (x - u) * 2.0 / 3.0;
                    let d = v + (y - v) * 2.0 / 3.0;
                    writeln!(
                        path,
                        "{} {} {} {} {} {} c",
                        n(a),
                        n(b),
                        n(c),
                        n(d),
                        n(u),
                        n(v)
                    )
                    .unwrap();
                    pos = [u, v];
                }
                Op::Cubic([a, b, c, d, u, v]) => {
                    writeln!(
                        path,
                        "{} {} {} {} {} {} c",
                        n(a),
                        n(b),
                        n(c),
                        n(d),
                        n(u),
                        n(v)
                    )
                    .unwrap();
                    pos = [u, v];
                }
                Op::Close => {
                    path.push_str("h\n");
                    pos = first;
                }
                Op::Fill(c) => {
                    self.color(c, opacity, false);
                    self.contents.push_str(&path);
                    self.contents
                        .push_str(if rule == 0 { "f\n" } else { "f*\n" });
                }
                Op::TileFill(tile) => {
                    // Below half a point the repeating lines cannot be resolved
                    // reliably at normal page scale. Use the tile's average
                    // ink coverage instead of making PDF readers replay it.
                    if tile.size * self.page[0] < 0.5 {
                        let half = tile.size / 2.;
                        let length = 2. * half.hypot(tile.middle_y - tile.edge_y);
                        let coverage = (tile.width / tile.size * length / tile.size).min(1.);
                        let mut color = tile.color;
                        color[3] = (f64::from(color[3]) * coverage).round() as u8;
                        self.color(color, opacity, false);
                        self.contents.push_str(&path);
                        self.contents
                            .push_str(if rule == 0 { "f\n" } else { "f*\n" });
                        continue;
                    }
                    let index = self.patterns.len();
                    // PDF patterns map to the page's default user space.
                    self.patterns
                        .push((tile, concatenate(self.page, transform)));
                    self.contents.push_str("q\n");
                    self.color(tile.color, opacity, false);
                    writeln!(self.contents, "/Pattern cs /P{index} scn").unwrap();
                    self.contents.push_str(&path);
                    self.contents
                        .push_str(if rule == 0 { "f\nQ\n" } else { "f*\nQ\n" });
                }
                Op::Stroke {
                    color: c,
                    width,
                    cap,
                    join,
                    dashes,
                    phase,
                } => {
                    self.color(c, opacity, true);
                    writeln!(
                        self.contents,
                        "{} w {cap} J {join} j [{}] {} d",
                        n(width),
                        dashes.into_iter().map(n).collect::<Vec<_>>().join(" "),
                        n(phase)
                    )
                    .unwrap();
                    self.contents.push_str(&path);
                    self.contents.push_str("S\n");
                }
                Op::TextLine {
                    font,
                    size,
                    color: c,
                    x,
                    baseline,
                    align,
                    text,
                    ..
                } => self.text([x, baseline], font, size, c, align, &text, opacity),
                Op::Placeholder { rect, label, .. } => self.placeholder(rect, &label, opacity),
                Op::Image {
                    file_id,
                    dst,
                    crop,
                    flip,
                } => {
                    if let Some(name) = images.get(file_id.as_str())
                        && crop.width > 0.0
                        && crop.height > 0.0
                    {
                        self.image(name, dst, crop, flip, opacity);
                    } else {
                        self.placeholder(dst, "Image unavailable", opacity);
                    }
                }
            }
        }
    }
}

fn win_ansi(ch: char) -> u8 {
    const EXTRA: &str = "€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8d}Ž\u{8f}\u{90}‘’“”•–—˜™š›œ\u{9d}žŸ";
    if let Some(index) = EXTRA.chars().position(|c| c == ch) {
        return index as u8 + 128;
    }
    u8::try_from(u32::from(ch)).unwrap_or(b'?')
}
