use super::*;
use crate::OpenUiPatch;
use serde_json::json;

const FIRST: &str = "前言\r\n~~~openui\r\nroot = Stack([CardHeader(\"状态\")])\r\n~~~\r\n后记\n````text\n```openui\nignore\n```\n````\n```openui-lang\nroot = Stack([Heading(\"另一个\")])\n```\n";
const SECOND: &str = "root = Stack([Heading(\"阶段二\")])";

#[tokio::test]
async fn openui_follows_message_boundaries_forks_rewinds_and_deletion() {
    let root = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let parent = record(root.path());
    let id = &parent.info.id;
    repo.save(&parent).await.unwrap();
    let turn = TurnId::new();
    repo.append_events(
        id,
        &[
            prompt(&turn, SECOND),
            completed(&turn, FIRST),
            completed(&turn, SECOND),
        ],
    )
    .await
    .unwrap();
    let entries = repo.openui_views(id, None, None).await.unwrap().views;
    assert_eq!(entries.len(), 3);
    assert_eq!(entries[0].source, SECOND);
    assert_eq!(entries[1].block_index, 1);
    assert_eq!(entries[2].block_index, 0);
    assert_eq!(
        entries[2].source,
        "root = Stack([CardHeader(\"状态\")])\r\n"
    );
    let message = &entries[1].message_id;
    let edit = |revision, value: &str| {
        serde_json::from_value::<OpenUiPatch>(json!({
            "messageId":message,"blockIndex":1,"expectedRevision":revision,"set":{"mode":value}
        }))
        .unwrap()
    };
    let saved = repo.update_openui(id, edit(0, "a")).await.unwrap();
    assert!(saved.changed && saved.applied);
    assert_eq!(saved.revision, 1);
    let conflict = repo.update_openui(id, edit(0, "b")).await.unwrap();
    assert!(!conflict.applied);
    assert_eq!(conflict.state.overrides["mode"], "a");
    let same = repo.update_openui(id, edit(1, "a")).await.unwrap();
    assert!(same.applied && !same.changed);
    let child = record(root.path());
    repo.fork_at(id, &child, 2).await.unwrap();
    let fork = repo.openui_views(&child.info.id, None, None).await.unwrap();
    assert_eq!(fork.views.len(), 2);
    assert_eq!(fork.views[0].state.overrides["mode"], "a");
    assert!(fork.views[1].state.overrides.is_empty());
    repo.update_openui(&child.info.id, edit(1, "child"))
        .await
        .unwrap();
    assert_eq!(
        repo.openui_views(id, None, Some(message.clone()))
            .await
            .unwrap()
            .views[0]
            .state
            .overrides["mode"],
        "a"
    );
    repo.rewind_to_prompt(id, 1, &parent, &turn).await.unwrap();
    assert!(
        repo.openui_views(id, None, None)
            .await
            .unwrap()
            .views
            .is_empty()
    );
    assert!(repo.update_openui(id, edit(1, "late")).await.is_err());
    assert_eq!(
        repo.openui_views(&child.info.id, None, None)
            .await
            .unwrap()
            .views
            .len(),
        2
    );
    repo.delete(&child.info.id).await.unwrap();
    assert!(
        repo.openui_views(&child.info.id, None, None)
            .await
            .unwrap()
            .views
            .is_empty()
    );
}

#[tokio::test]
async fn openui_backfills_old_sessions_and_paginates_without_replaying_source_as_events() {
    let root = tempfile::tempdir().unwrap();
    let parent = record(root.path());
    let id = &parent.info.id;
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    repo.save(&parent).await.unwrap();
    let turn = TurnId::new();
    let mut log = vec![prompt(&turn, "query")];
    log.extend((0..13).map(|_| completed(&turn, FIRST)));
    repo.append_events(id, &log).await.unwrap();
    drop(repo);
    let db = rusqlite::Connection::open(root.path().join("sessions.sqlite3")).unwrap();
    db.execute_batch("DROP TABLE openui_views; DROP TABLE openui_pending;")
        .unwrap();
    drop(db);
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let before = repo.event_sequence(id).await.unwrap();
    let first = repo.openui_views(id, None, None).await.unwrap();
    assert_eq!(first.views.len(), 16);
    let last = repo.openui_views(id, first.next, None).await.unwrap();
    assert_eq!(last.views.len(), 10);
    assert_eq!(last.next, None);
    assert_ne!(
        first.views.last().unwrap().message_id,
        last.views[0].message_id
    );
    let patch = |k: &str| {
        serde_json::from_value::<OpenUiPatch>(json!({
            "messageId":last.views[0].message_id,"blockIndex":1,"expectedRevision":0,"set":{(k):7}
        }))
        .unwrap()
    };
    let (a, b) = tokio::join!(
        repo.update_openui(id, patch("x")),
        repo.update_openui(id, patch("y"))
    );
    assert_ne!(a.unwrap().applied, b.unwrap().applied);
    assert_eq!(repo.event_sequence(id).await.unwrap(), before);
    assert!(repo.update_openui(id, patch("dwoRunning")).await.is_err());
}

#[tokio::test]
async fn openui_indexes_whole_message_library_roots_and_carries_their_state() {
    let dir = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let parent = record(dir.path());
    let id = &parent.info.id;
    repo.save(&parent).await.unwrap();
    let turn = TurnId::new();
    let board = "root = Dashboard([Kpis([Kpi(\"数量\",3)])])";
    let lesson = "root = Col([Title(\"题目\"),Slider($r,1,9)])\n$r = 5";
    repo.append_events(
        id,
        &[
            completed(&turn, board),
            completed(&turn, &format!(" \n{lesson}  ")),
            completed(&turn, "root = Column(\"x\",[1,2])"),
        ],
    )
    .await
    .unwrap();
    let entries = repo.openui_views(id, None, None).await.unwrap().views;
    assert_eq!(entries.len(), 2);
    assert_eq!(entries[0].source, lesson);
    assert_eq!(entries[1].source, board);
    let patch: OpenUiPatch = serde_json::from_value(json!({
        "messageId":entries[0].message_id,"blockIndex":0,"expectedRevision":0,"set":{"r":7}
    }))
    .unwrap();
    let saved = repo.update_openui(id, patch).await.unwrap();
    assert!(saved.changed);
    assert_eq!(saved.state.overrides["r"], 7);
}

#[tokio::test]
async fn genui_saves_once_separates_state_and_survives_reopen_and_rewind() {
    let root = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let parent = record(root.path());
    let id = &parent.info.id;
    repo.save(&parent).await.unwrap();
    let turn = TurnId::new();
    let src = "~~~openui\nroot = Col([Title(\"筛选\"),Input($q,\"关键字\")])\n$q=\"\"\n~~~";
    repo.append_events(id, &[prompt(&turn, "test"), completed(&turn, src)])
        .await
        .unwrap();
    let chat = repo
        .openui_views(id, None, None)
        .await
        .unwrap()
        .views
        .pop()
        .unwrap();
    let patch=serde_json::from_value(json!({"messageId":chat.message_id,"blockIndex":0,"expectedRevision":0,"set":{"q":"原始值"}})).unwrap();
    repo.update_openui(id, patch).await.unwrap();
    assert!(
        repo.genui_list(id, None, None)
            .await
            .unwrap()
            .pages
            .is_empty()
    );
    let save = || {
        serde_json::from_value(
            json!({"action":"save","messageId":chat.message_id,"blockIndex":0,"title":"看板"}),
        )
        .unwrap()
    };
    let (a, b) = tokio::join!(repo.genui_manage(id, save()), repo.genui_manage(id, save()));
    let (a, b) = (a.unwrap(), b.unwrap());
    assert_ne!(a.changed, b.changed);
    assert_eq!(a.page.page_id, b.page.page_id);
    let page = a.page;
    assert_eq!(page.state.overrides["q"], "原始值");
    assert_eq!(page.state.baseline, page.state.overrides);
    let edit = || {
        serde_json::from_value(json!({"action":"edit","pageId":page.page_id,"expectedRevision":1,"patch":{"expectedRevision":0,"set":{"q":"独立修改"}}})).unwrap()
    };
    assert!(repo.genui_manage(id, edit()).await.unwrap().changed);
    let stale = repo.genui_manage(id, edit()).await.unwrap();
    assert!(!stale.applied);
    assert_eq!(stale.page.state_revision, 1);
    assert_eq!(stale.page.revision, 1);
    assert_eq!(
        repo.openui_views(id, None, None).await.unwrap().views[0]
            .state
            .overrides["q"],
        "原始值"
    );
    let rename = serde_json::from_value(
        json!({"action":"rename","pageId":page.page_id,"expectedRevision":1,"title":"  新标题 "}),
    )
    .unwrap();
    assert_eq!(
        repo.genui_manage(id, rename).await.unwrap().page.title,
        "新标题"
    );
    assert_eq!(
        repo.genui_manage(id, save()).await.unwrap().page.title,
        "新标题"
    );
    repo.rewind_to_prompt(id, 1, &parent, &turn).await.unwrap();
    drop(repo);
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let rows = repo.genui_list(id, None, None).await.unwrap().pages;
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].page_id, page.page_id);
    assert_eq!(rows[0].state.overrides["q"], "独立修改");
    repo.delete(id).await.unwrap();
    assert!(
        repo.genui_list(id, None, None)
            .await
            .unwrap()
            .pages
            .is_empty()
    );
}

#[tokio::test]
async fn genui_agent_crud_invalid_edits_and_scope() {
    let dir = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let parent = record(dir.path());
    let id = &parent.info.id;
    let another = record(dir.path());
    repo.save(&parent).await.unwrap();
    repo.save(&another).await.unwrap();
    let req = |v| dwo_tools::genui::GenUiRequest::parse(v).unwrap();
    let source = "root = Col([Title(\"练习\"),Slider($r,0,10),Input($q),Checkbox($a,\"选中\")])\n$r=4\n$q=\"text\"\n$a=false";
    let created = repo
        .genui_tool(
            id,
            req(json!({"action":"create","title":"测量","source":source})),
        )
        .await
        .unwrap();
    let key = &created["pageId"];
    assert_eq!(created["revision"], 1);
    let read = || req(json!({"action":"read","page_id":key}));
    assert!(repo.genui_tool(&another.info.id, read()).await.is_err());
    assert_eq!(repo.genui_tool(id, read()).await.unwrap()["source"], source);
    let edit=serde_json::from_value(json!({"action":"edit","pageId":key,"expectedRevision":1,"patch":{"expectedRevision":0,"set":{"r":5,"q":"secret draft","a":true}}})).unwrap();
    repo.genui_manage(id, edit).await.unwrap();
    assert!(
        !repo
            .genui_tool(id, read())
            .await
            .unwrap()
            .to_string()
            .contains("secret draft")
    );
    let update =
        |s: &str| req(json!({"action":"update","source":s,"page_id":key,"expected_revision":1}));
    for invalid in [
        "unrelated",
        "root=Col([Text(\"broken\"])",
        "root=Col([Unknown(\"x\")])",
        "root=Col([])",
        "root=Col([missing])",
        "root=Col([foo])\nfoo=Card([foo])",
        "root=Col([Slider(1)])",
    ] {
        assert!(
            repo.genui_tool(id, update(invalid)).await.is_err(),
            "{invalid}"
        );
    }
    assert_eq!(repo.genui_tool(id, read()).await.unwrap()["source"], source);
    assert_eq!(
        repo.genui_tool(id, update(source)).await.unwrap()["changed"],
        false
    );
    let changed = "root=Col([Slider($r,0,10),Input($a),Text(\"完成\")])\n$r=6\n$a=\"换成文本\"";
    assert_eq!(
        repo.genui_tool(id, update(changed)).await.unwrap()["revision"],
        2
    );
    assert!(repo.genui_tool(id, update(source)).await.is_err());
    let list = repo
        .genui_tool(id, req(json!({"action":"list"})))
        .await
        .unwrap();
    assert_eq!(list["pages"].as_array().unwrap().len(), 1);
    assert_eq!(list["pages"][0]["pageId"], *key);
    let page = repo
        .genui_list(id, None, None)
        .await
        .unwrap()
        .pages
        .pop()
        .unwrap();
    assert_eq!(json!(page.state.overrides), json!({"r":5}));
    let delete = |rev| req(json!({"action":"delete","page_id":key,"expected_revision":rev}));
    assert!(repo.genui_tool(id, delete(1)).await.is_err());
    assert_eq!(
        repo.genui_tool(id, delete(2)).await.unwrap()["deleted"],
        true
    );
    assert!(
        repo.genui_list(id, None, None)
            .await
            .unwrap()
            .pages
            .is_empty()
    );
}
