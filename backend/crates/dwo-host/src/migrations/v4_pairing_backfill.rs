//! v4: Backfill `last_used_at` on legacy paired devices stored in
//! `secrets/devices.secret` so upgrades keep existing paired devices active.

use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::Result;
use serde::{Deserialize, Serialize};

#[derive(Deserialize, Serialize)]
struct LegacyDeviceStore {
    host_id: String,
    devices: Vec<LegacyDevice>,
}

#[derive(Deserialize, Serialize)]
struct LegacyDevice {
    id: String,
    name: String,
    token: String,
    #[serde(default)]
    last_used_at: u64,
}

pub async fn run(profile_root: &Path) -> Result<()> {
    backfill_path(&profile_root.join("secrets/devices.secret")).await
}

pub async fn backfill_path(path: &Path) -> Result<()> {
    let bytes = match tokio::fs::read(path).await {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error.into()),
    };
    dwo_platform::atomic_file::restrict_private(path)?;
    let mut store: LegacyDeviceStore =
        serde_json::from_slice(&dwo_platform::secret::unprotect(&bytes)?)?;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let mut dirty = false;
    for device in &mut store.devices {
        if device.last_used_at == 0 {
            device.last_used_at = now;
            dirty = true;
        }
    }
    if dirty {
        let protected = dwo_platform::secret::protect(&serde_json::to_vec(&store)?)?;
        dwo_platform::atomic_file::write_private(path, protected).await?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn backfills_zero_last_used_at_without_clobbering_existing_timestamps() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("devices.secret");
        let existing_ts = 1_700_000_000;
        let initial = LegacyDeviceStore {
            host_id: "host-1".into(),
            devices: vec![
                LegacyDevice {
                    id: "fresh".into(),
                    name: "Active Phone".into(),
                    token: "t1".into(),
                    last_used_at: existing_ts,
                },
                LegacyDevice {
                    id: "legacy".into(),
                    name: "Legacy Phone".into(),
                    token: "t2".into(),
                    last_used_at: 0,
                },
            ],
        };
        let protected =
            dwo_platform::secret::protect(&serde_json::to_vec(&initial).unwrap()).unwrap();
        dwo_platform::atomic_file::write_private(&path, protected)
            .await
            .unwrap();

        backfill_path(&path).await.unwrap();

        let bytes = tokio::fs::read(&path).await.unwrap();
        let updated: LegacyDeviceStore =
            serde_json::from_slice(&dwo_platform::secret::unprotect(&bytes).unwrap()).unwrap();
        assert_eq!(updated.devices[0].last_used_at, existing_ts);
        assert!(updated.devices[1].last_used_at > 0);
    }
}
