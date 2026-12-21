// SPDX-License-Identifier: EUPL-1.2

use super::{BoardElement, Fields};
use crate::protocol;
use alkemio_domain::*;
use serde_json::{Value, json};

macro_rules! names {
    ($value:expr, $ty:ident, $($case:ident => $name:literal),+ $(,)?) => {
        match $value { $($ty::$case => $name,)+ }
    };
}

pub(super) fn fields(p: &BoardStylePatch) -> DomainResult<Fields> {
    for number in [p.stroke_width, p.font_size].into_iter().flatten() {
        if !number.is_finite() || number <= 0. {
            return Err(protocol("invalid whiteboard stroke or font size"));
        }
    }
    if p.opacity.is_some_and(|x| !(0.0..=100.0).contains(&x))
        || p.roughness.is_some_and(|x| !(0.0..=2.0).contains(&x))
    {
        return Err(protocol("invalid whiteboard opacity or roughness"));
    }
    for color in [&p.stroke_color, &p.background_color].into_iter().flatten() {
        if super::geometry::color(color).is_none() {
            return Err(protocol("invalid whiteboard color"));
        }
    }
    let mut fields = Fields::new();
    macro_rules! field {
        ($key:literal,$value:expr) => {
            if let Some(value) = $value {
                fields.insert($key.into(), json!(value));
            }
        };
    }
    field!("strokeColor", p.stroke_color.as_ref());
    field!("backgroundColor", p.background_color.as_ref());
    field!("strokeWidth", p.stroke_width);
    field!(
        "strokeStyle",
        p.stroke_style
            .map(|x| names!(x,BoardStrokeStyle,Solid=>"solid",Dashed=>"dashed",Dotted=>"dotted"))
    );
    field!("fillStyle",p.fill_style.map(|x|names!(x,BoardFillStyle,Solid=>"solid",Hachure=>"hachure",CrossHatch=>"cross-hatch",Zigzag=>"zigzag")));
    field!("roughness", p.roughness);
    field!(
        "roundness",
        p.rounded
            .map(|x| if x { json!({"type":3}) } else { Value::Null })
    );
    field!("opacity", p.opacity);
    field!("fontFamily", p.font_family);
    field!("fontSize", p.font_size);
    field!(
        "textAlign",
        p.text_align
            .map(|x| names!(x,BoardTextAlign,Left=>"left",Center=>"center",Right=>"right"))
    );
    field!("startArrowhead", p.start_arrowhead.map(head));
    field!("endArrowhead", p.end_arrowhead.map(head));
    Ok(fields)
}

pub(super) fn arrow(kind: BoardArrowType) -> Fields {
    [
        ("elbowed".into(), json!(kind == BoardArrowType::Elbow)),
        (
            "roundness".into(),
            if kind == BoardArrowType::Curved {
                json!({"type":2})
            } else {
                Value::Null
            },
        ),
        ("fixedSegments".into(), Value::Null),
    ]
    .into()
}

pub(super) fn supports(kind: &str, key: &str) -> bool {
    match key {
        "fontFamily" | "fontSize" | "textAlign" => kind == "text",
        "startArrowhead" | "endArrowhead" => kind == "arrow",
        "roundness" => matches!(kind, "diamond" | "rectangle" | "line"),
        _ => true,
    }
}

fn heads() -> [(BoardArrowhead, &'static str); 15] {
    use BoardArrowhead::*;
    [
        (Arrow, "arrow"),
        (Bar, "bar"),
        (Dot, "dot"),
        (Circle, "circle"),
        (CircleOutline, "circle_outline"),
        (Triangle, "triangle"),
        (TriangleOutline, "triangle_outline"),
        (Diamond, "diamond"),
        (DiamondOutline, "diamond_outline"),
        (CardinalityOne, "crowfoot_one"),
        (CardinalityMany, "crowfoot_many"),
        (CardinalityOneOrMany, "crowfoot_one_or_many"),
        (CardinalityExactlyOne, "crowfoot_exactly_one"),
        (CardinalityZeroOrOne, "crowfoot_zero_or_one"),
        (CardinalityZeroOrMany, "crowfoot_zero_or_many"),
    ]
}
fn head(head: BoardArrowhead) -> Value {
    heads()
        .into_iter()
        .find(|(h, _)| *h == head)
        .map_or(Value::Null, |(_, n)| json!(n))
}

fn read(e: &BoardElement) -> BoardStylePatch {
    let arrow = e.string("type") == Some("arrow");
    let text = e.string("type") == Some("text");
    let arrowhead = |key| {
        arrow.then(|| {
            heads()
                .into_iter()
                .find(|(_, s)| Some(*s) == e.string(key))
                .map_or(BoardArrowhead::None, |(h, _)| h)
        })
    };
    BoardStylePatch {
        stroke_color: e.string("strokeColor").map(str::to_owned),
        background_color: e.string("backgroundColor").map(str::to_owned),
        stroke_width: e.value("strokeWidth").and_then(Value::as_f64),
        stroke_style: e.string("strokeStyle").map(|s| match s {
            "dotted" => BoardStrokeStyle::Dotted,
            "dashed" => BoardStrokeStyle::Dashed,
            _ => BoardStrokeStyle::Solid,
        }),
        fill_style: e.string("fillStyle").map(|s| match s {
            "hachure" => BoardFillStyle::Hachure,
            "cross-hatch" => BoardFillStyle::CrossHatch,
            "zigzag" => BoardFillStyle::Zigzag,
            _ => BoardFillStyle::Solid,
        }),
        roughness: e.value("roughness").and_then(Value::as_f64),
        rounded: (!arrow).then(|| e.value("roundness").is_some_and(|v| !v.is_null())),
        opacity: e.value("opacity").and_then(Value::as_f64),
        font_family: text.then(|| e.number("fontFamily", 2.) as u16),
        font_size: text.then(|| e.number("fontSize", 20.)),
        text_align: text.then(|| match e.string("textAlign") {
            Some("center") => BoardTextAlign::Center,
            Some("right") => BoardTextAlign::Right,
            _ => BoardTextAlign::Left,
        }),
        start_arrowhead: arrowhead("startArrowhead"),
        end_arrowhead: arrowhead("endArrowhead"),
        arrow_type: arrow.then(|| {
            if e.value("elbowed").and_then(Value::as_bool) == Some(true) {
                BoardArrowType::Elbow
            } else if e.value("roundness").is_some_and(|v| !v.is_null()) {
                BoardArrowType::Curved
            } else {
                BoardArrowType::Straight
            }
        }),
    }
}
pub(super) fn summary<'a>(
    mut elements: impl Iterator<Item = &'a BoardElement>,
    defaults: &BoardStylePatch,
) -> BoardStyleSummary {
    let Some(first) = elements.next() else {
        return BoardStyleSummary {
            values: defaults.clone(),
            mixed: vec![],
        };
    };
    let mut values = read(first);
    let mut mixed = Vec::new();
    for e in elements {
        let other = read(e);
        macro_rules! compare {($($key:ident:$variant:ident),*)=>{$(
            if values.$key!=other.$key && !mixed.contains(&BoardStyleField::$variant) {
                mixed.push(BoardStyleField::$variant);
                values.$key=None;
            }
        )*};}
        compare!(stroke_color:StrokeColor,background_color:BackgroundColor,stroke_width:StrokeWidth,stroke_style:StrokeStyle,fill_style:FillStyle,roughness:Roughness,rounded:Rounded,opacity:Opacity,font_family:FontFamily,font_size:FontSize,text_align:TextAlign,start_arrowhead:StartArrowhead,end_arrowhead:EndArrowhead,arrow_type:ArrowType);
    }
    BoardStyleSummary { values, mixed }
}
