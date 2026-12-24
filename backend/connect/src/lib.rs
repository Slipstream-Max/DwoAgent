//! Only encrypted streams traverse a bridge. Dwo terminates TLS and checks the
//! paired-device credential at the other end, even on a shared virtual network.
mod easy;
mod iroh_net;

use anyhow::{Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{net::Ipv4Addr, time::Duration};
use tokio::{
    net::{TcpListener, TcpStream},
    time::timeout,
};

#[cfg(feature = "host")]
pub mod host;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Dial {
    pub channel: String,
    pub id: String,
    // A domain-separated EasyTier key. Never pass a Dwo bearer token.
    pub key: Option<String>,
}

impl Dial {
    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.id.len() == 64 && self.id.bytes().all(|b| b.is_ascii_hexdigit()),
            "invalid peer id"
        );
        match self.channel.as_str() {
            "iroh" => {
                self.id.parse::<iroh::EndpointId>()?;
            }
            "easytier" => {
                easy::decode(self.key.as_deref().unwrap_or_default())?;
            }
            _ => bail!("unsupported provider"),
        }
        Ok(())
    }

    /// Exactly one local WSS client. The encrypted stream includes the original
    /// daemon certificate, never a locally trusted substitute.
    pub async fn run(self, listener: std::net::TcpListener) -> Result<()> {
        listener.set_nonblocking(true)?;
        let listener = TcpListener::from_std(listener)?;
        let (client, _) = timeout(Duration::from_secs(8), listener.accept()).await??;
        drop(listener);
        client.set_nodelay(true)?;
        match self.channel.as_str() {
            "iroh" => iroh_net::dial(&self.id, client).await,
            "easytier" => {
                easy::dial(&self.id, self.key.as_deref().unwrap_or_default(), client).await
            }
            _ => bail!("unsupported provider"),
        }
    }
}

pub fn listen() -> Result<std::net::TcpListener> {
    Ok(std::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?)
}

async fn bridge<S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin>(
    mut local: TcpStream,
    mut remote: S,
) -> Result<()> {
    // Flush the last approval frame before dropping a QUIC connection. Bound
    // half-closed sockets so a losing route cannot keep its runtime alive.
    use tokio::io::{AsyncWriteExt, copy};
    let (mut lr, mut lw) = local.split();
    let (mut rr, mut rw) = tokio::io::split(&mut remote);
    let outgoing = async {
        copy(&mut lr, &mut rw).await?;
        // A vanished peer cannot acknowledge a virtual TCP FIN.
        timeout(Duration::from_secs(1), rw.shutdown()).await?
    };
    let incoming = async {
        copy(&mut rr, &mut lw).await?;
        lw.shutdown().await
    };
    tokio::pin!(outgoing, incoming);
    let grace = Duration::from_secs(3);
    tokio::select! {
        res = &mut outgoing => {
            res?;
            let _ = timeout(grace, incoming).await;
        }
        res = &mut incoming => {
            res?;
            let _ = timeout(grace, outgoing).await;
        }
    }
    Ok(())
}

/// # Safety
/// The caller must supply a valid byte buffer of `len` bytes for this call.
/// The owned worker exits on timeout, peer close or the Dart socket closing.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dwo_connect_dial(data: *const u8, len: usize) -> u16 {
    if data.is_null() || !(1..=1024).contains(&len) {
        return 0;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, len) };
    let Ok(request) = serde_json::from_slice::<Dial>(bytes) else {
        return 0;
    };
    if request.validate().is_err() {
        return 0;
    }
    let Ok(listener) = listen() else { return 0 };
    let Ok(addr) = listener.local_addr() else {
        return 0;
    };
    if std::thread::Builder::new()
        .name("dwo-connect".into())
        .spawn(move || {
            if let Ok(rt) = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                let _ = rt.block_on(request.run(listener));
                rt.shutdown_background();
            }
        })
        .is_err()
    {
        return 0;
    }
    addr.port()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_foreign_or_incomplete_dial() {
        for channel in ["easytier", "shell", "ws"] {
            assert!(
                Dial {
                    channel: channel.into(),
                    id: "ab".repeat(32),
                    key: None
                }
                .validate()
                .is_err()
            );
        }
        assert_eq!(unsafe { dwo_connect_dial(std::ptr::null(), 0) }, 0);
    }
}

// Android's resolver needs a process-lifetime Application reference. Keep
// neither an Activity nor the thread-local JNIEnv after this call.
///
/// # Safety
/// Called by the Android runtime with the current JNIEnv and Application.
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_dwoagent_mobile_MainActivity_initDwoConnect(
    env: *mut jni_sys::JNIEnv,
    _activity: jni_sys::jobject,
    context: jni_sys::jobject,
) -> jni_sys::jboolean {
    static INITIALIZED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    u8::from(*INITIALIZED.get_or_init(|| unsafe {
        let functions = &**env;
        let (Some(get_vm), Some(global_ref)) = (functions.GetJavaVM, functions.NewGlobalRef) else {
            return false;
        };
        let mut vm = std::ptr::null_mut();
        if get_vm(env, &mut vm) != jni_sys::JNI_OK || vm.is_null() {
            return false;
        }
        let global = global_ref(env, context);
        if global.is_null() {
            return false;
        }
        iroh::dns::install_android_jni_context(vm.cast(), global.cast());
        true
    }))
}
