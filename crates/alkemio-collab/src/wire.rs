// SPDX-License-Identifier: EUPL-1.2

#![cfg(feature = "net")]

use alkemio_domain::DomainResult;
use serde::Deserialize;
use yrs::encoding::read::Read;
use yrs::encoding::write::Write;
use yrs::sync::{AwarenessUpdate, SyncMessage};
use yrs::updates::decoder::{Decode, Decoder, DecoderV1};
use yrs::updates::encoder::Encode;

use crate::protocol;

pub const EMPTY_SYNC_STEP_2: &[u8] = &[0, 1, 2, 0, 0];

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Control {
    pub kind: String,
    #[serde(default)]
    pub mode: String,
    #[serde(default)]
    pub reason: String,
    #[serde(default)]
    pub code: String,
    #[serde(default)]
    pub disposition: String,
    #[serde(default)]
    pub request_id: String,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub users: u32,
}

pub enum Frame {
    Sync(SyncMessage),
    Awareness(AwarenessUpdate),
    Control(Control),
    Ephemeral(Vec<u8>),
    Heartbeat(String),
    Ignored,
}

pub fn decode(bytes: &[u8]) -> DomainResult<Frame> {
    let mut decoder = DecoderV1::from(bytes);
    Ok(match decoder.read_var::<u32>().map_err(protocol)? {
        0 => Frame::Sync(SyncMessage::decode(&mut decoder).map_err(protocol)?),
        1 => {
            let bytes = decoder.read_buf().map_err(protocol)?;
            Frame::Awareness(AwarenessUpdate::decode_v1(bytes).map_err(protocol)?)
        }
        2 => Frame::Ephemeral(decoder.read_buf().map_err(protocol)?.to_vec()),
        3 => Frame::Control(
            serde_json::from_slice(decoder.read_to_end().map_err(protocol)?).map_err(protocol)?,
        ),
        5 => Frame::Heartbeat(decoder.read_string().map_err(protocol)?.to_owned()),
        _ => Frame::Ignored,
    })
}

pub fn sync(message: SyncMessage) -> Vec<u8> {
    yrs::sync::Message::Sync(message).encode_v1()
}

pub fn awareness(update: AwarenessUpdate) -> Vec<u8> {
    yrs::sync::Message::Awareness(update).encode_v1()
}

pub fn durability(id: &str) -> Vec<u8> {
    let mut bytes = vec![4];
    bytes.extend(serde_json::to_vec(&serde_json::json!({"requestId":id})).expect("string JSON"));
    bytes
}

pub fn heartbeat(id: &str) -> Vec<u8> {
    let mut bytes = vec![5];
    bytes.write_string(id);
    bytes
}

#[cfg(all(test, feature = "net"))]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[test]
    fn y_protocols_golden_frames_decode_and_reencode() {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Golden {
            step1: Vec<u8>,
            step2: Vec<u8>,
            empty_step2: Vec<u8>,
            update: Vec<u8>,
            awareness: Vec<u8>,
            heartbeat: Vec<u8>,
        }
        let fixtures: Golden =
            serde_json::from_str(include_str!("../tests/fixtures/wire.json")).unwrap();
        for bytes in [&fixtures.step1, &fixtures.step2, &fixtures.update] {
            let Frame::Sync(value) = decode(bytes).unwrap() else {
                panic!("expected sync")
            };
            assert_eq!(&sync(value), bytes);
        }
        assert_eq!(fixtures.empty_step2, EMPTY_SYNC_STEP_2);
        let Frame::Awareness(value) = decode(&fixtures.awareness).unwrap() else {
            panic!("expected awareness")
        };
        assert_eq!(awareness(value), fixtures.awareness);
        let Frame::Heartbeat(value) = decode(&fixtures.heartbeat).unwrap() else {
            panic!("expected heartbeat")
        };
        assert_eq!(value, "123-1");
        assert_eq!(heartbeat(&value), fixtures.heartbeat);
        assert_eq!(
            durability("fixture.01"),
            b"\x04{\"requestId\":\"fixture.01\"}"
        );
        assert!(decode(&[]).is_err());
    }
}

pub(crate) fn ephemeral(event: &serde_json::Value) -> Vec<u8> {
    let mut frame = vec![2];
    frame.write_string(&event.to_string());
    frame
}
