use std::fmt::Write as _;
use std::time::{SystemTime, UNIX_EPOCH};

use aes_gcm::aes::Aes128;
use aes_gcm::aes::cipher::generic_array::GenericArray;
use aes_gcm::aes::cipher::{BlockDecrypt, BlockEncrypt, KeyInit};
use anyhow::{Context, Result, bail};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use percent_encoding::{AsciiSet, NON_ALPHANUMERIC, utf8_percent_encode};
use uuid::Uuid;

const QUERY_ENCODE_SET: &AsciiSet = &NON_ALPHANUMERIC
    .remove(b'-')
    .remove(b'_')
    .remove(b'.')
    .remove(b'~');

pub(super) fn percent_encode(input: &str) -> String {
    utf8_percent_encode(input, QUERY_ENCODE_SET).to_string()
}

pub(super) fn redact_url(url: &str) -> &str {
    url.split('?').next().unwrap_or(url)
}

pub(super) fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| u64::try_from(duration.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

pub(super) fn random_bytes<const N: usize>() -> Result<[u8; N]> {
    let mut buf = [0u8; N];
    getrandom::fill(&mut buf).map_err(|error| anyhow::anyhow!("getrandom failed: {error}"))?;
    Ok(buf)
}

pub(super) fn random_u64() -> u64 {
    let bytes = *Uuid::new_v4().as_bytes();
    u64::from_le_bytes(bytes[..8].try_into().unwrap_or([0; 8]))
}

pub(super) fn random_wechat_uin() -> String {
    let bytes = *Uuid::new_v4().as_bytes();
    let n = u32::from_le_bytes(bytes[..4].try_into().unwrap_or([0; 4]));
    BASE64_STANDARD.encode(n.to_string().as_bytes())
}

pub(super) fn bytes_to_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(out, "{byte:02x}");
    }
    out
}

pub(super) fn hex_to_bytes(hex: &str) -> Result<Vec<u8>> {
    if !hex.len().is_multiple_of(2) {
        bail!("hex string must have even length");
    }
    (0..hex.len())
        .step_by(2)
        .map(|index| {
            u8::from_str_radix(&hex[index..index + 2], 16)
                .with_context(|| format!("invalid hex byte at {index}"))
        })
        .collect()
}

pub(super) fn aes_ecb_padded_size(plaintext_size: usize) -> usize {
    (plaintext_size + 1).div_ceil(16) * 16
}

pub(super) fn aes_ecb_encrypt(plaintext: &[u8], key: &[u8; 16]) -> Vec<u8> {
    let pad_len = 16 - (plaintext.len() % 16);
    let mut buf = Vec::with_capacity(plaintext.len() + pad_len);
    buf.extend_from_slice(plaintext);
    buf.resize(plaintext.len() + pad_len, pad_len as u8);

    let cipher = Aes128::new(GenericArray::from_slice(key));
    for chunk in buf.chunks_exact_mut(16) {
        cipher.encrypt_block(GenericArray::from_mut_slice(chunk));
    }
    buf
}

pub(super) fn aes_ecb_decrypt(ciphertext: &[u8], key: &[u8; 16]) -> Result<Vec<u8>> {
    if ciphertext.is_empty() || !ciphertext.len().is_multiple_of(16) {
        bail!(
            "invalid AES-128-ECB ciphertext length: {}",
            ciphertext.len()
        );
    }
    let mut buf = ciphertext.to_vec();
    let cipher = Aes128::new(GenericArray::from_slice(key));
    for chunk in buf.chunks_exact_mut(16) {
        cipher.decrypt_block(GenericArray::from_mut_slice(chunk));
    }
    let pad = *buf.last().unwrap_or(&0) as usize;
    if !(1..=16).contains(&pad) || pad > buf.len() {
        bail!("invalid PKCS7 padding length: {pad}");
    }
    if !buf[buf.len() - pad..]
        .iter()
        .all(|&byte| usize::from(byte) == pad)
    {
        bail!("invalid PKCS7 padding bytes");
    }
    buf.truncate(buf.len() - pad);
    Ok(buf)
}

pub(super) fn parse_aes_key(aes_key_base64: &str) -> Result<[u8; 16]> {
    let decoded = BASE64_STANDARD
        .decode(aes_key_base64)
        .context("base64 decode Weixin aes_key")?;
    if decoded.len() == 16 {
        let mut key = [0u8; 16];
        key.copy_from_slice(&decoded);
        return Ok(key);
    }
    if decoded.len() == 32
        && let Ok(hex_str) = std::str::from_utf8(&decoded)
        && hex_str.chars().all(|ch| ch.is_ascii_hexdigit())
    {
        let bytes = hex_to_bytes(hex_str)?;
        if bytes.len() == 16 {
            let mut key = [0u8; 16];
            key.copy_from_slice(&bytes);
            return Ok(key);
        }
    }
    bail!(
        "Weixin aes_key must decode to 16 raw bytes or 32-char hex string, got {} bytes",
        decoded.len()
    )
}
