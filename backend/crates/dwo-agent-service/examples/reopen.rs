use std::path::PathBuf;
use std::time::Instant;

use dwo_agent_service::SqliteSessionRepository;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let path = std::env::args().nth(1).expect("database path");
    let started = Instant::now();
    let repository = SqliteSessionRepository::new_at(PathBuf::from(&path)).await?;
    println!("opened in {:?}", started.elapsed());
    let headers = repository.list_headers().await?;
    println!("sessions: {}", headers.len());
    if let Some(header) = headers.first() {
        let messages = repository
            .load(&header.info.id)
            .await?
            .map(|record| record.context.messages.len());
        println!("first session messages: {messages:?}");
    }
    Ok(())
}
