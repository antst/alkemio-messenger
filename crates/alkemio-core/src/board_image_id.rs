// SPDX-License-Identifier: EUPL-1.2

/// Excalidraw's content identifier is the SHA-1 hex of the original file
/// bytes. The identifier deduplicates images; upload authorization comes
/// from the server-signed grant.
pub(super) fn file_id(bytes: &[u8]) -> String {
    let mut state = [
        0x67452301u32,
        0xefcdab89,
        0x98badcfe,
        0x10325476,
        0xc3d2e1f0,
    ];
    let mut blocks = bytes.chunks_exact(64);
    for block in &mut blocks {
        compress(&mut state, block.try_into().expect("full SHA-1 block"));
    }
    let rest = blocks.remainder();
    let mut tail = [0u8; 128];
    tail[..rest.len()].copy_from_slice(rest);
    tail[rest.len()] = 0x80;
    let end = if rest.len() < 56 { 64 } else { 128 };
    tail[end - 8..end].copy_from_slice(&(bytes.len() as u64).wrapping_mul(8).to_be_bytes());
    for block in tail[..end].chunks_exact(64) {
        compress(&mut state, block.try_into().expect("full SHA-1 block"));
    }
    state.map(|word| format!("{word:08x}")).join("")
}

fn compress(state: &mut [u32; 5], block: &[u8; 64]) {
    let mut schedule = [0u32; 80];
    for (word, bytes) in schedule.iter_mut().zip(block.chunks_exact(4)) {
        *word = u32::from_be_bytes(bytes.try_into().expect("SHA-1 word"));
    }
    for i in 16..80 {
        schedule[i] = (schedule[i - 3] ^ schedule[i - 8] ^ schedule[i - 14] ^ schedule[i - 16])
            .rotate_left(1);
    }
    let [mut a, mut b, mut c, mut d, mut e] = *state;
    for (i, word) in schedule.into_iter().enumerate() {
        let (mix, constant) = match i {
            0..=19 => ((b & c) | (!b & d), 0x5a827999),
            20..=39 => (b ^ c ^ d, 0x6ed9eba1),
            40..=59 => ((b & c) | (b & d) | (c & d), 0x8f1bbcdc),
            _ => (b ^ c ^ d, 0xca62c1d6),
        };
        let next = a
            .rotate_left(5)
            .wrapping_add(mix)
            .wrapping_add(e)
            .wrapping_add(constant)
            .wrapping_add(word);
        [a, b, c, d, e] = [next, a, b.rotate_left(30), c, d];
    }
    for (word, result) in state.iter_mut().zip([a, b, c, d, e]) {
        *word = word.wrapping_add(result);
    }
}

pub(super) fn data_url(mime: &str, bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut url = format!("data:{mime};base64,");
    url.reserve(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let a = chunk[0];
        let b = chunk.get(1).copied().unwrap_or(0);
        let c = chunk.get(2).copied().unwrap_or(0);
        for (index, valid) in [
            (a >> 2, true),
            ((a & 3) << 4 | b >> 4, true),
            ((b & 15) << 2 | c >> 6, chunk.len() > 1),
            (c & 63, chunk.len() > 2),
        ] {
            url.push(if valid {
                ALPHABET[index as usize] as char
            } else {
                '='
            });
        }
    }
    url
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn excalidraw_image_identifier_matches_standard_vectors() {
        assert_eq!(file_id(b""), "da39a3ee5e6b4b0d3255bfef95601890afd80709");
        assert_eq!(file_id(b"abc"), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(
            file_id(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "84983e441c3bd26ebaae4aa1f95129e5e54670f1"
        );
        assert_eq!(
            data_url("image/png", b"abcd"),
            "data:image/png;base64,YWJjZA=="
        );
    }
}
