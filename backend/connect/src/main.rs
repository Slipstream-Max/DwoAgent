use anyhow::Result;
use tokio::io::{AsyncBufReadExt, BufReader};

fn main() -> Result<()> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    let result = runtime.block_on(async {
        match std::env::args().nth(1).as_deref() {
            Some("serve") => dwo_connect::host::run().await,
            Some("dial") => {
                let mut input = BufReader::new(tokio::io::stdin()).lines();
                let line = input.next_line().await?.unwrap_or_default();
                let request: dwo_connect::Dial = serde_json::from_str(&line)?;
                request.validate()?;
                let listener = dwo_connect::listen()?;
                println!("{}", listener.local_addr()?.port());
                request.run(listener).await
            }
            _ => anyhow::bail!("internal helper requires serve or dial"),
        }
    });
    runtime.shutdown_timeout(std::time::Duration::from_secs(1));
    result
}
