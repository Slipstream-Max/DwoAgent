use std::{borrow::Cow, path::Path};

use anyhow::{Result, bail};
use chardetng::{EncodingDetector, Iso2022JpDetection, Utf8Detection};
use encoding_rs::Encoding;

pub(crate) fn decode_text<'a>(bytes: &'a [u8], path: &Path) -> Result<Cow<'a, str>> {
    if let Some((encoding, bom_len)) = Encoding::for_bom(bytes) {
        return decode_with_encoding(&bytes[bom_len..], encoding, path);
    }
    if bytes.contains(&0) {
        bail!("{} is not recognized text", path.display());
    }
    if let Ok(text) = std::str::from_utf8(bytes) {
        return Ok(Cow::Borrowed(text));
    }

    let mut detector = EncodingDetector::new(Iso2022JpDetection::Deny);
    detector.feed(bytes, true);
    let encoding = detector.guess(None, Utf8Detection::Deny);
    decode_with_encoding(bytes, encoding, path)
}

fn decode_with_encoding<'a>(
    bytes: &'a [u8],
    encoding: &'static Encoding,
    path: &Path,
) -> Result<Cow<'a, str>> {
    let Some(text) = encoding.decode_without_bom_handling_and_without_replacement(bytes) else {
        bail!("{} is not valid {} text", path.display(), encoding.name());
    };
    Ok(text)
}
