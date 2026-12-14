//! Test-only Hermes upstream and real bridge for the iOS simulator smoke test.

use orsik_bridge_contract::{Reply, Setup, frame};
use serde_json::{Value, json};

const SESSION: &str = "ios-smoke";
const OTHER_SESSION: &str = "ios-other";
const RUN: &str = "run_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const LOST_RUN: &str = "run_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

fn event(name: &str, seq: i32, fields: Value) -> String {
    let mut payload = json!({"session_id": SESSION, "run_id": RUN, "seq": seq, "ts": 1});
    payload
        .as_object_mut()
        .unwrap()
        .extend(fields.as_object().unwrap().clone());
    frame(name, payload)
}

#[tokio::main]
async fn main() {
    let ready = std::env::args_os().nth(1).expect("fixture metadata path");
    let setup = Setup::new().await;
    let hermes = &setup.hermes;
    hermes.reply(
        "GET",
        "/health",
        Reply::json(
            200,
            json!({"status":"ok","platform":"hermes-agent","version":"ios-fixture"}),
        ),
    );
    let session = json!({"id":SESSION,"title":"Simulator smoke"});
    hermes.reply(
        "GET",
        "/api/sessions",
        Reply::json(
            200,
            json!({"object":"list","data":[session, {"id":OTHER_SESSION}]}),
        ),
    );
    hermes.reply(
        "GET",
        &format!("/api/sessions/{OTHER_SESSION}/messages"),
        Reply::json(
            200,
            json!({"object":"list","session_id":OTHER_SESSION,"data":[]}),
        ),
    );
    hermes.reply(
        "POST",
        "/api/sessions",
        Reply::json(201, json!({"object":"hermes.session","session":session})),
    );
    hermes.reply(
        "GET",
        &format!("/api/sessions/{SESSION}/messages"),
        Reply::json(
            200,
            json!({"object":"list","session_id":SESSION,"data":[
                {"id":2,"role":"assistant","content":"Hallo, 🌍"},
                {"id":1,"role":"user","content":"Simulator hello"}
            ]}),
        ),
    );
    hermes.reply(
        "GET",
        &format!("/v1/runs/{RUN}"),
        Reply::json(
            200,
            json!({"object":"hermes.run","run_id":RUN,"status":"running"}),
        ),
    );
    hermes.reply(
        "POST",
        &format!("/api/sessions/{SESSION}/chat/stream"),
        Reply::sse(&[
            &event("run.started", 1, json!({})),
            &event(
                "message.started",
                2,
                json!({"message":{"id":"m1","role":"assistant"}}),
            ),
            &event(
                "assistant.delta",
                3,
                json!({"message_id":"m1","delta":"Hallo, 🌍"}),
            ),
            &event(
                "assistant.completed",
                4,
                json!({"message_id":"m1","content":"Hallo, 🌍"}),
            ),
            &event("run.completed", 5, json!({})),
            &event("done", 6, json!({})),
        ]),
    );
    hermes.reply(
        "GET",
        &format!("/v1/runs/{LOST_RUN}"),
        Reply::json(
            200,
            json!({"object":"hermes.run","run_id":LOST_RUN,"status":"unknown",
                   "admission_id":"test-admission","execution_generation":2}),
        ),
    );
    hermes.reply(
        "POST",
        &format!("/v1/runs/{LOST_RUN}/resolve-unknown"),
        Reply::json(200, json!({"run_id":LOST_RUN,"status":"interrupted"})),
    );
    std::fs::write(ready, json!({"bridgePort":setup.bridge.port}).to_string()).unwrap();
    // Closing stdin lets Setup tear down the bridge and its temporary state.
    let mut lines =
        tokio::io::AsyncBufReadExt::lines(tokio::io::BufReader::new(tokio::io::stdin()));
    while let Some(command) = lines.next_line().await.unwrap() {
        assert_eq!(command, "pairing-code");
        let code = setup.bridge.pairing_code().await;
        println!("{code}");
        std::io::Write::flush(&mut std::io::stdout()).unwrap();
    }
}
