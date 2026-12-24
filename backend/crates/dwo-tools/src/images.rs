//! Image normalization for model context: downscale previews to the provider
//! budget and re-encode as lossy WebP before the bytes enter a request.

use anyhow::{Context, Result, bail};
use image::ImageDecoder;

/// Providers downscale previews to roughly 1300x1300 pixels of total area;
/// anything larger is invisible to the model while still riding along in
/// every request body.
pub const MAX_IMAGE_PIXELS: u64 = 1300 * 1300;
const MAX_DECODED_BYTES: u64 = 64 * 1024 * 1024;
pub(crate) const MAX_IMAGE_FILE_BYTES: u64 = 32 * 1024 * 1024;

/// One quality for every ingress. Providers downscale previews to roughly the
/// same pixel budget; below 90 small UI text starts to smear while the bytes
/// saved are marginal.
pub const WEBP_QUALITY: f32 = 90.0;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NormalizedImage {
    pub mime_type: &'static str,
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub original_width: u32,
    pub original_height: u32,
    pub resized: bool,
}

/// Decode an image, downscale it into the preview budget when needed, and
/// re-encode it as lossy WebP at [`WEBP_QUALITY`].
pub fn normalize_image(bytes: &[u8]) -> Result<NormalizedImage> {
    anyhow::ensure!(
        bytes.len() as u64 <= MAX_IMAGE_FILE_BYTES,
        "image exceeds 32 MiB; resize it first"
    );
    let mut reader = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .context("detect image format")?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_DECODED_BYTES);
    limits.max_image_width = Some(32768);
    limits.max_image_height = Some(32768);
    reader.limits(limits);
    let decoder = reader.into_decoder().context("read image header")?;
    let (original_width, original_height) = decoder.dimensions();
    anyhow::ensure!(
        decoder.total_bytes() <= MAX_DECODED_BYTES,
        "decoded image exceeds 64 MiB; resize it first"
    );
    if original_width == 0 || original_height == 0 {
        bail!("image has no pixels");
    }
    let decoded = image::DynamicImage::from_decoder(decoder).context("decode image")?;

    let (resized, preview) =
        if u64::from(original_width) * u64::from(original_height) > MAX_IMAGE_PIXELS {
            let scale = (MAX_IMAGE_PIXELS as f64
                / (f64::from(original_width) * f64::from(original_height)))
            .sqrt();
            let width = ((f64::from(original_width) * scale).round() as u32).max(1);
            let height = ((f64::from(original_height) * scale).round() as u32).max(1);
            let preview = decoded.resize(width, height, image::imageops::FilterType::Lanczos3);
            drop(decoded);
            (true, preview)
        } else {
            (false, decoded)
        };

    let (data, width, height) = encode_webp(preview)?;
    Ok(NormalizedImage {
        mime_type: "image/webp",
        data,
        width,
        height,
        original_width,
        original_height,
        resized,
    })
}

fn encode_webp(source: image::DynamicImage) -> Result<(Vec<u8>, u32, u32)> {
    let (encoded, width, height) = if source.color().has_alpha() {
        let rgba = source.into_rgba8();
        let (width, height) = (rgba.width(), rgba.height());
        (
            webp::Encoder::from_rgba(rgba.as_raw(), width, height)
                .encode_simple(false, WEBP_QUALITY),
            width,
            height,
        )
    } else {
        let rgb = source.into_rgb8();
        let (width, height) = (rgb.width(), rgb.height());
        (
            webp::Encoder::from_rgb(rgb.as_raw(), width, height).encode_simple(false, WEBP_QUALITY),
            width,
            height,
        )
    };
    let data = encoded.map_err(|error| anyhow::anyhow!("encode webp: {error:?}"))?;
    Ok((data.to_vec(), width, height))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn encode_png(width: u32, height: u32) -> Vec<u8> {
        let source = image::RgbaImage::from_fn(width, height, |x, y| {
            image::Rgba([(x % 256) as u8, (y % 256) as u8, ((x + y) % 256) as u8, 255])
        });
        let mut png = Vec::new();
        source
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        png
    }

    #[test]
    fn large_images_are_downscaled_within_the_preview_budget() {
        let png = encode_png(2600, 1300);
        let normalized = normalize_image(&png).unwrap();

        assert_eq!(normalized.mime_type, "image/webp");
        assert!(normalized.resized);
        assert!(
            u64::from(normalized.width) * u64::from(normalized.height) <= MAX_IMAGE_PIXELS + 4096
        );
        assert_eq!(&normalized.data[0..4], b"RIFF");
        assert_eq!(&normalized.data[8..12], b"WEBP");

        let decoded = image::load_from_memory(&normalized.data).unwrap();
        assert_eq!(decoded.width(), normalized.width);
        assert_eq!(decoded.height(), normalized.height);
    }

    #[test]
    fn small_images_keep_their_dimensions_and_become_webp() {
        let png = encode_png(64, 48);
        let normalized = normalize_image(&png).unwrap();

        assert!(!normalized.resized);
        assert_eq!((normalized.width, normalized.height), (64, 48));
        assert_eq!(
            (normalized.original_width, normalized.original_height),
            (64, 48)
        );
        assert_eq!(&normalized.data[8..12], b"WEBP");
    }

    #[test]
    fn photographic_images_use_lossy_webp() {
        let source = image::RgbImage::from_fn(1200, 800, |x, y| {
            image::Rgb([
                ((x * 31 + y * 17) % 256) as u8,
                ((x * 13 + y * 7) % 256) as u8,
                ((x * 3 + y * 29) % 256) as u8,
            ])
        });
        let mut png = Vec::new();
        source
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        let normalized = normalize_image(&png).unwrap();
        assert!(
            normalized.data.windows(4).any(|bytes| bytes == b"VP8 "),
            "quality 90 must produce a lossy VP8 payload"
        );
        assert!(normalized.data.len() < png.len());
    }

    #[test]
    fn non_image_bytes_are_rejected() {
        assert!(normalize_image(b"not an image at all").is_err());
    }

    #[test]
    fn oversized_images_are_rejected_before_pixel_decode() {
        let mut image = webp::Encoder::from_rgba(&[0, 0, 0, 255], 1, 1)
            .encode_lossless()
            .to_vec();
        let vp8l = image.windows(4).position(|bytes| bytes == b"VP8L").unwrap();
        // A lossless header declaring 8192 x 8192 pixels, without
        // constructing that pixel buffer just to test the rejection.
        let dimensions = vp8l + 9;
        image[dimensions..dimensions + 4].copy_from_slice(&(8191u32 | (8191 << 14)).to_le_bytes());
        let error = normalize_image(&image).unwrap_err();
        assert!(format!("{error:#}").contains("64 MiB"), "{error:#}");
    }
}
