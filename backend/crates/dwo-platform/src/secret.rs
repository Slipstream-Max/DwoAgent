//! Machine-bound encrypted secret files.
//!
//! The envelope is `DWO-AESGCM-V1\n`, a 12-byte nonce, the AES-256-GCM
//! ciphertext and its 16-byte tag. The key is
//! `SHA-256("dwo-secret-aesgcm-v1" || 0x00 || machine seed)`, where the seed is
//! the Windows `MachineGuid`, macOS `IOPlatformUUID`, or Linux `/etc/machine-id`,
//! so a profile copied to another machine cannot be decrypted there.
//!
//! Older builds wrote DPAPI-encrypted files with a `.dpapi` extension. Those
//! are deliberately not read anymore: `scripts/migrate-secrets.ps1` converts a
//! profile once, on the machine that owns it.

use aes_gcm::Aes256Gcm;
use aes_gcm::aead::{Aead, KeyInit, generic_array::GenericArray};
use anyhow::{Context, Result, bail};
use sha2::{Digest, Sha256};

const MAGIC: &[u8] = b"DWO-AESGCM-V1\n";
/// Marker of the retired Windows DPAPI format, only used to explain the error.
const LEGACY_MAGIC: &[u8] = b"DWO-DPAPI-V1\n";
const KEY_CONTEXT: &[u8] = b"dwo-secret-aesgcm-v1";
const NONCE_LEN: usize = 12;
const MIGRATION_HINT: &str =
    "run backend/scripts/migrate-secrets.ps1 once on the machine that owns this profile";

/// What the user can do when a secret cannot be decrypted here.
const REKEY_HINT: &str = "the secret is bound to the machine that created it, so it cannot be \
                          decrypted here (the profile was copied from another machine, or the \
                          machine identity changed); re-enter the API key or rebind the channel";

/// Protect bytes for this machine and add the on-disk format marker.
pub fn protect(plaintext: &[u8]) -> Result<Vec<u8>> {
    let key = derive_key()?;
    let cipher = Aes256Gcm::new(GenericArray::from_slice(&key));
    let mut nonce = [0u8; NONCE_LEN];
    getrandom::fill(&mut nonce).context("generate secret nonce")?;
    let ciphertext = cipher
        .encrypt(GenericArray::from_slice(&nonce), plaintext)
        .map_err(|_| anyhow::anyhow!("encrypt secret with the machine key"))?;
    let mut envelope = Vec::with_capacity(MAGIC.len() + NONCE_LEN + ciphertext.len());
    envelope.extend_from_slice(MAGIC);
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&ciphertext);
    Ok(envelope)
}

/// Remove the format marker and decrypt an envelope produced by [`protect`].
pub fn unprotect(envelope: &[u8]) -> Result<Vec<u8>> {
    if !envelope.starts_with(MAGIC) {
        if envelope.starts_with(LEGACY_MAGIC) {
            bail!("this secret was written by an older build with Windows DPAPI; {MIGRATION_HINT}");
        }
        bail!("unsupported secret file format; {MIGRATION_HINT}");
    }
    let body = &envelope[MAGIC.len()..];
    anyhow::ensure!(
        body.len() >= NONCE_LEN,
        "machine-protected secret is truncated"
    );
    let (nonce, ciphertext) = body.split_at(NONCE_LEN);
    let key = derive_key()?;
    let cipher = Aes256Gcm::new(GenericArray::from_slice(&key));
    cipher
        .decrypt(GenericArray::from_slice(nonce), ciphertext)
        .map_err(|_| anyhow::anyhow!("cannot decrypt secret: {REKEY_HINT}"))
}

/// Read the stable per-host identifier the encryption key is derived from.
#[cfg(windows)]
fn machine_seed() -> Result<Vec<u8>> {
    use winreg::RegKey;
    use winreg::enums::{HKEY_LOCAL_MACHINE, KEY_READ, KEY_WOW64_64KEY};

    let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
    let cryptography = hklm
        .open_subkey_with_flags(
            r"SOFTWARE\Microsoft\Cryptography",
            KEY_READ | KEY_WOW64_64KEY,
        )
        .context("open HKLM\\SOFTWARE\\Microsoft\\Cryptography")?;
    let guid: String = cryptography
        .get_value("MachineGuid")
        .context("read MachineGuid (secrets cannot be created or read without it)")?;
    let guid = guid.trim();
    anyhow::ensure!(!guid.is_empty(), "MachineGuid is empty");
    Ok(guid.as_bytes().to_vec())
}

#[cfg(target_os = "macos")]
fn machine_seed() -> Result<Vec<u8>> {
    let output = std::process::Command::new("/usr/sbin/ioreg")
        .args(["-rd1", "-c", "IOPlatformExpertDevice"])
        .output()
        .context("read macOS IOPlatformUUID (secrets cannot be created or read without it)")?;
    anyhow::ensure!(
        output.status.success(),
        "ioreg could not read IOPlatformUUID (secrets cannot be created or read without it)"
    );
    let text = String::from_utf8_lossy(&output.stdout);
    let uuid = text.lines().find_map(|line| {
        let (key, value) = line.split_once('=')?;
        if !key.contains("IOPlatformUUID") {
            return None;
        }
        let value = value.trim().trim_matches('"');
        (!value.is_empty()).then_some(value)
    });
    let uuid = uuid.ok_or_else(|| {
        anyhow::anyhow!(
            "IOPlatformUUID is unavailable (secrets cannot be created or read without it)"
        )
    })?;
    Ok(uuid.as_bytes().to_vec())
}

#[cfg(all(not(windows), not(target_os = "macos")))]
fn machine_seed() -> Result<Vec<u8>> {
    // `/etc/machine-id` is the systemd/standard location; the D-Bus path is
    // the historical fallback.
    for path in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
        if let Ok(contents) = std::fs::read_to_string(path) {
            let trimmed = contents.trim();
            if !trimmed.is_empty() {
                return Ok(trimmed.as_bytes().to_vec());
            }
        }
    }
    bail!(
        "cannot determine a stable machine identity (no readable /etc/machine-id); \
         secrets cannot be created or read on this host"
    )
}

fn derive_key() -> Result<[u8; 32]> {
    let seed = machine_seed()?;
    let mut hasher = Sha256::new();
    hasher.update(KEY_CONTEXT);
    hasher.update([0u8]);
    hasher.update(&seed);
    Ok(hasher.finalize().into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_has_no_plaintext_in_the_envelope() {
        let plaintext = b"token: do-not-leak\n";
        let envelope = protect(plaintext).unwrap();
        assert!(envelope.starts_with(MAGIC));
        assert!(
            !envelope
                .windows(plaintext.len())
                .any(|window| window == plaintext),
            "plaintext must not appear in the protected envelope"
        );
        assert_eq!(unprotect(&envelope).unwrap(), plaintext);
    }

    #[test]
    fn empty_secret_round_trips() {
        let envelope = protect(b"").unwrap();
        assert_eq!(unprotect(&envelope).unwrap(), b"");
    }

    #[test]
    fn tampering_is_detected() {
        let mut envelope = protect(b"secret").unwrap();
        let last = envelope.len() - 1;
        envelope[last] ^= 0x01;
        let error = unprotect(&envelope).unwrap_err().to_string();
        assert!(error.contains("re-enter the API key"), "{error}");
    }

    #[test]
    fn legacy_and_unknown_formats_point_at_the_migration_script() {
        let legacy = unprotect(b"DWO-DPAPI-V1\nopaque").unwrap_err().to_string();
        assert!(legacy.contains("migrate-secrets.ps1"), "{legacy}");
        let unknown = unprotect(b"botToken: plaintext").unwrap_err().to_string();
        assert!(unknown.contains("migrate-secrets.ps1"), "{unknown}");
    }

    #[test]
    fn truncated_envelopes_are_rejected() {
        let mut envelope = MAGIC.to_vec();
        envelope.extend_from_slice(&[0u8; 4]);
        assert!(unprotect(&envelope).is_err());
    }
}
