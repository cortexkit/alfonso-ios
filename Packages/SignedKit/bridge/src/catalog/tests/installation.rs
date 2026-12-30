use p256::ecdsa::{Signature, SigningKey, signature::Signer as _};

use super::*;

const MAIL: &str = "@cortexkit/plugin-mail";
const ADA: &str = "agent_000000000000000a";
const MACHINE: &str = "10000000000000000000000000000000";

fn producer(file: &str, case: &str) -> Value {
    let mut reply: Value = serde_json::from_str(&recorded(&sample(file), case)).unwrap();
    // Older producer recordings redact the digest. Give the stand-in a syntactically valid one.
    if let Some(result) = reply.get_mut("result")
        && result["review_digest"]
            .as_str()
            .is_some_and(|digest| digest.starts_with("<review-digest-"))
    {
        result["review_digest"] = json!("b".repeat(64));
    }
    reply
}

fn setup(kind: &str, name: &str, language: &str) -> (Story, Value) {
    let mut story = Story::in_language(&["studio"], vec![], language);
    let fetches = story.send(json!({"opens": {}}));
    let mut entry = listing(name, "Private package title", Some("other"));
    entry["kind"] = json!(kind);
    public(&mut story, id(&fetches, "fetches", 0), &[entry]);
    let session = story.connect("studio");
    story.heard(id(&session, "asks", 0), answer(&json!({"packages": []})));
    let key = key(kind, name);
    story.send(json!({"package_opens": {"key": key}}));
    (story, key)
}

fn open(story: &mut Story, key: &Value, tap: &Value) -> Value {
    story.send(json!({"open": {"key": key, "version": tap["version"], "command": tap["command"]}}))
}

fn prepare(story: &mut Story, key: &Value) -> Value {
    let tap = story.package(key)["page"]["button"]["review"]["tap"].take();
    let opened = open(story, key, &tap);
    assert_eq!(opened["asks"][0]["operation"], "catalog.review_prepare");
    assert!(
        opened["changed"]
            .as_array()
            .unwrap()
            .contains(&json!("sheet"))
    );
    let checking = sheet(story);
    assert_eq!(
        (&checking["key"], &checking["change"]),
        (key, &json!("add"))
    );
    assert!(checking["review_id"].is_null());
    opened
}

fn sheet(story: &mut Story) -> Value {
    story.view("sheet", json!({"now": now(story.at)}))["sheet"].take()
}

fn review(story: &mut Story) -> Value {
    story.view("review", json!({"now": now(story.at)}))["review"].take()
}

fn needs(story: &mut Story) -> Value {
    story.view("needs", json!({"now": now(story.at)}))["needs"].take()
}

fn requests(story: &mut Story, key: &Value) -> Value {
    story.view("under_way", json!({"key": key}))["requests"].take()
}

fn yes(page: &Value, key: &str) -> Value {
    json!({"yes": {"version": page["version"], "choices": page["choices"], "review": page["review_id"],
        "digest": page["review_digest"], "key": key}})
}

fn ready(story: &mut Story) -> Value {
    story.at = sheet(story)["yes_ready_at"].as_i64().unwrap().max(story.at);
    sheet(story)
}

fn no_mutation(turn: &Value) {
    assert_eq!(turn["records"], json!([]));
    assert_eq!(turn["calls"], json!([]));
    assert!(turn["sign"].is_null());
}

fn skill(language: &str) -> (Story, Value) {
    let (mut story, key) = setup("skill", SKILL, language);
    let checking = prepare(&mut story, &key);
    assert!(review(&mut story).is_null());
    let answered = story.heard(id(&checking, "asks", 0), skill_reply("phone-prepare-skill"));
    assert!(
        answered["changed"]
            .as_array()
            .unwrap()
            .contains(&json!("review"))
    );
    assert!(
        !review(&mut story)["packages"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    (story, key)
}

pub(super) fn whole_installation() -> Value {
    let (mut story, key) = skill("en");
    let page = ready(&mut story);
    assert_eq!(page["can_say_yes"], true);
    let tap = yes(&page, "skill-apply");
    let keep = story.send(tap.clone());
    assert_eq!(keep["records"][0]["key"], "skill-apply");
    assert_eq!(keep["calls"], json!([]));
    assert_eq!(keep["packages"], json!([key]));
    let before = sheet(&mut story);
    assert_eq!(before["computers"], json!([]));
    assert!(
        !before["state"]
            .to_string()
            .to_lowercase()
            .contains("installed")
    );
    let pending = requests(&mut story, &key);
    assert_eq!(pending[0]["is_installing"], true);
    assert_eq!(pending[0]["is_saved"], false);
    let call = story.send(json!({"kept": {"key": "skill-apply"}}));
    assert_eq!(call["calls"].as_array().unwrap().len(), 1);
    assert!(call["calls"][0]["begin_within_ms"].as_i64().unwrap() > 0);
    no_mutation(&story.send(tap));
    no_mutation(&story.send(json!({"tick": {}})));
    story.refuses(json!({"kept": {"key": "skill-apply"}}), "key");
    let saved = story
        .send(json!({"ended": {"id": id(&call, "calls", 0), "end": skill_reply("phone-apply")}}));
    assert_eq!(saved["asks"][0]["operation"], "catalog.installed");
    let page = sheet(&mut story);
    assert_eq!(page["computers"].as_array().unwrap().len(), 1);
    assert_eq!(requests(&mut story, &key)[0]["is_saved"], true);
    story.heard(
        id(&saved, "asks", 0),
        answer(&json!({"packages": [
            {"kind": "skill", "name": SKILL, "version": "1.0.0", "pinned": true, "selected": true, "here": "active"}
        ]})),
    );
    let reported = sheet(&mut story);
    assert!(
        reported["computers"].to_string().contains("Ready to use"),
        "{}",
        reported["computers"]
    );
    assert_eq!(
        story
            .turns
            .iter()
            .map(|one| one["calls"].as_array().unwrap().len())
            .sum::<usize>(),
        1
    );
    assert_eq!(
        story.send(json!({"close_sheet": {}}))["packages"],
        json!([key])
    );
    assert_eq!(requests(&mut story, &key), json!([]));
    story.fixture()
}

pub(super) fn lost_and_restored() -> Value {
    let (mut story, key) = skill("en");
    let page = ready(&mut story);
    let keep = story.send(yes(&page, "lost-skill"));
    let call = story.send(json!({"kept": {"key": "lost-skill"}}));
    let pending = requests(&mut story, &key);
    no_mutation(&story.send(json!({"close_sheet": {}})));
    let lost =
        story.send(json!({"ended": {"id": id(&call, "calls", 0), "end": {"not_known": {}}}}));
    assert_eq!(lost["packages"], json!([key]));
    let uncertain = requests(&mut story, &key);
    assert_eq!(pending[0]["tap"], uncertain[0]["tap"]);
    assert_ne!(pending[0]["state"], uncertain[0]["state"]);
    let reopen = open(&mut story, &key, &uncertain[0]["tap"]);
    no_mutation(&reopen);
    assert!(sheet(&mut story)["state"].is_array());
    assert!(
        story
            .live()
            .install
            .under_way()
            .next()
            .unwrap()
            .is_installing
    );
    assert!(matches!(
        story.live().install.page().unwrap().state,
        install::State::NoReply { .. }
    ));

    let mut restarted = Story::new(&["studio"], vec![keep["records"][0].clone()]);
    let first = restarted.connect("studio");
    assert_eq!(first["asks"][0]["operation"], "catalog.review_status");
    no_mutation(&first);
    restarted.heard(id(&first, "asks", 0), skill_reply("phone-status-by-review"));
    no_mutation(&restarted.send(json!({"tick": {}})));
    let stale = restarted.send(
        json!({"open": {"key": key, "version": uncertain[0]["tap"]["version"],
        "command": uncertain[0]["tap"]["command"]}}),
    );
    assert_eq!(stale["packages"], json!([key]));
    assert!(sheet(&mut restarted).is_null());
    story.turns.extend(restarted.turns);
    story.questions.extend(restarted.questions);
    story.fixture()
}

fn signing_key() -> SigningKey {
    SigningKey::from_slice(&[7; 32]).unwrap()
}

fn signature(turn: &Value) -> Value {
    let bytes = STANDARD
        .decode(turn["sign"]["bytes"].as_str().unwrap())
        .unwrap();
    let signature: Signature = signing_key().sign(&bytes);
    json!({"signed": {"id": turn["sign"]["id"], "end": {"signature": {
        "bytes": STANDARD.encode(signature.to_der().as_bytes())
    }}}})
}

fn signing_story() -> (Story, Value) {
    let (mut story, key) = setup("plugin", MAIL, "en");
    story.send(json!({"signing": {"computer": "studio", "place": {
        "this_computer": {"known": {"id": MACHINE}}, "this_vault": null,
        "own_names": [{"machine_id": MACHINE, "name": "Private Studio"}],
        "own_fonsos": [{"agent_id": ADA, "name": "Private Ada"}]
    }, "signing": {"ready": {"signer": {
        "key": STANDARD.encode(signing_key().verifying_key().to_encoded_point(false).as_bytes()),
        "pairing": null, "session": null
    }}}}}));
    let opened = prepare(&mut story, &key);
    let mut body = producer(
        "catalog-option-grants-v1/review.json",
        "two-sections-with-grants",
    );
    let mut known = producer(
        "catalog-review-v2/agent-plugin-server.json",
        "agent-plugin-server-prepare",
    );
    // The test producer's second list uses an unsupported kind. Keep its known Fonso list and
    // join it with a recorded connector description.
    let package = &mut known["result"]["sections"][0]["facts"][0];
    package["package"] = json!(MAIL);
    package["version"] = json!("1.0.0");
    known["result"]["needs"][0]["package"] = json!(MAIL);
    known["result"]["needs"][0]["version"] = json!("1.0.0");
    body["result"]["needs"] = known["result"]["needs"].take();
    body["result"]["sections"] = known["result"]["sections"].take();
    body["result"]["picks"]["sections"]
        .as_array_mut()
        .unwrap()
        .truncate(1);
    body["result"]["packages"][0]["publisher"]["first_party"] = json!(false);
    story.heard(id(&opened, "asks", 0), answer(&body));
    let page = ready(&mut story);
    assert_eq!(page["can_say_yes"], true, "{}", page["yes"]);
    assert!(page["yes"]["asks_once_more"].is_null());
    let offered = review(&mut story);
    let option = offered["choices"][0]["options"]
        .as_array()
        .unwrap()
        .iter()
        .find(|one| one["id"] == ADA)
        .unwrap();
    assert_eq!(option["version"], page["version"]);
    let chosen = story.send(
        json!({"choose": {"version": option["version"], "list": option["list"],
        "choice": option["id"], "on": true}}),
    );
    assert_eq!(chosen["changed"], json!(["sheet"]));
    story.at = chosen["wake_at"].as_i64().unwrap();
    let ask = story.send(json!({"tick": {}}));
    assert_eq!(ask["asks"][0]["operation"], "catalog.review_picked_grants");
    let params: Value = serde_json::from_str(ask["asks"][0]["params"].as_str().unwrap()).unwrap();
    let mut reply = producer(
        "catalog-option-grants-v1/picked-grants.json",
        "ticked-fonsos",
    );
    assert_eq!(reply["result"]["review_digest"], params["review_digest"]);
    reply["result"]["selections"] = params["selections"].clone();
    reply["result"]["grants"]
        .as_array_mut()
        .unwrap()
        .truncate(1);
    story.heard(id(&ask, "asks", 0), answer(&reply));
    let unread = ready(&mut story);
    assert!(unread["yes"]["asks_once_more"].is_object());
    assert_eq!(unread["waits_for_the_end"], true);
    no_mutation(&story.send(yes(&unread, "unread")));
    story.send(json!({"rows_were_read": {"id": unread["rows"]["id"]}}));
    let read = ready(&mut story);
    assert_eq!(read["can_say_yes"], true);
    (story, page)
}

fn prompt(story: &mut Story) -> Value {
    let read = ready(story);
    let sign = story.send(yes(&read, "signed-mail"));
    assert_eq!(sign["signing"], sign["sign"]["id"]);
    assert!(sign["sign"]["bytes"].is_string());
    assert_eq!(sign["calls"], json!([]));
    assert_eq!(sign["records"], json!([]));
    sign
}

fn record_signed(story: &mut Story) -> Value {
    let sign = prompt(story);
    let kept = story.send(signature(&sign));
    assert!(kept["signing"].is_null());
    assert_eq!(kept["calls"], json!([]));
    assert_eq!(kept["records"].as_array().unwrap().len(), 1);
    assert_eq!(kept["records"][0]["key"], "signed-mail");
    assert!(kept["records"][0]["sealed"].is_string());
    kept["records"][0].clone()
}

pub(super) fn sealed_before_apply() -> Value {
    let (mut story, _) = signing_story();
    let record = record_signed(&mut story);
    let released = story.send(json!({"kept": {"key": "signed-mail"}}));
    assert_eq!(released["calls"].as_array().unwrap().len(), 1);
    let params: Value =
        serde_json::from_str(released["calls"][0]["params"].as_str().unwrap()).unwrap();
    assert_eq!(params["grant_containers"].as_array().unwrap().len(), 1);
    assert_eq!(params["selections"], json!({"alfonsos": [ADA]}));
    let sealed: Value = serde_json::from_str(record["sealed"].as_str().unwrap()).unwrap();
    assert_eq!(
        sealed,
        json!([params["grant_containers"][0]["container_b64url"]])
    );
    no_mutation(&story.send(json!({"tick": {}})));
    story.fixture()
}

pub(super) fn stale_yes() -> Value {
    let (mut story, old_choice) = signing_story();
    let current = ready(&mut story);
    assert_ne!(old_choice["choices"], current["choices"]);
    let mut stale = yes(&current, "stale-choice");
    stale["yes"]["choices"] = old_choice["choices"].clone();
    no_mutation(&story.send(stale));
    let (mut later, key) = skill("en");
    let previous = ready(&mut later);
    later.send(json!({"close_sheet": {}}));
    let opened = prepare(&mut later, &key);
    later.heard(id(&opened, "asks", 0), skill_reply("phone-prepare-skill"));
    let current = ready(&mut later);
    assert_eq!(current["review_id"], previous["review_id"]);
    assert_ne!(current["version"], previous["version"]);
    let mut stale = yes(&current, "stale-page");
    stale["yes"]["version"] = previous["version"].clone();
    no_mutation(&later.send(stale));
    story.turns.extend(later.turns);
    story.questions.extend(later.questions);
    story.fixture()
}

pub(super) fn cancelled_signature() -> Value {
    let (mut story, _) = signing_story();
    let sign = prompt(&mut story);
    let cancelled =
        story.send(json!({"signed": {"id": sign["sign"]["id"], "end": {"cancelled": {}}}}));
    no_mutation(&cancelled);
    assert!(cancelled["signing"].is_null());
    assert_eq!(sheet(&mut story)["choosing"][0]["chosen"], json!([ADA]));
    story.fixture()
}

pub(super) fn late_signature() -> Value {
    let (mut story, _) = signing_story();
    let sign = prompt(&mut story);
    let closed = story.send(json!({"close_sheet": {}}));
    assert!(closed["signing"].is_null());
    no_mutation(&story.send(signature(&sign)));
    story.fixture()
}

pub(super) fn unopenable_seal() -> Value {
    let (mut story, _) = signing_story();
    let record = record_signed(&mut story);
    let apply = story.send(json!({"kept": {"key": "signed-mail"}}));
    assert_eq!(apply["calls"].as_array().unwrap().len(), 1);
    let persisted = json!({"key": record["key"], "record": record["record"]});
    let mut restarted = Story::new(&["studio"], vec![persisted]);
    assert_eq!(restarted.turns[0]["unseal"], json!(["signed-mail"]));
    no_mutation(&restarted.send(json!({"found": {"key": "signed-mail", "bytes": null}})));
    let session = restarted.connect("studio");
    assert_eq!(session["asks"][0]["operation"], "catalog.review_status");
    let key = key("plugin", MAIL);
    let pending = requests(&mut restarted, &key);
    assert_eq!(pending.as_array().unwrap().len(), 1);
    no_mutation(&open(&mut restarted, &key, &pending[0]["tap"]));
    let unknown = restarted.heard(id(&session, "asks", 0), skill_reply("phone-status-unknown"));
    no_mutation(&unknown);
    assert!(!ready(&mut restarted)["can_say_yes"].as_bool().unwrap());
    no_mutation(&restarted.send(json!({"check_again": {}})));
    assert!(
        restarted
            .turns
            .iter()
            .all(|turn| turn["calls"] == json!([]))
    );
    story.turns.extend(restarted.turns);
    story.questions.extend(restarted.questions);
    story.fixture()
}

pub(super) fn flawed_review() -> Value {
    let (mut story, key) = setup("persona", "@example/persona-cron", "en");
    let opened = prepare(&mut story, &key);
    let incomplete = producer(
        "catalog-review-v2/incomplete.json",
        "prepare-capability-missing",
    );
    story.heard(id(&opened, "asks", 0), answer(&incomplete));
    let page = ready(&mut story);
    assert_eq!(page["can_say_yes"], false);
    assert!(page["yes"]["why_not"].is_object());
    assert!(review(&mut story)["not_checked"].is_object());
    assert!(needs(&mut story).is_null());
    no_mutation(&story.send(yes(&page, "incomplete")));
    story.fixture()
}

/// Where the computer wants a key for the first sign-in of this review.
fn reference(recording: &Value) -> &Value {
    let reference = &recording["result"]["needs"][0]["connect_ref"];
    assert!(reference.is_string());
    reference
}

pub(super) fn review_needs() -> Value {
    let name = "@cortexkit/plugin-api-key";
    let (mut story, key) = setup("plugin", name, "en");
    assert!(needs(&mut story).is_null());
    let opened = prepare(&mut story, &key);
    let recording = producer(
        "catalog-review-v2/phone-key-provider.json",
        "phone-prepare-plugin-api-key",
    );
    story.heard(id(&opened, "asks", 0), answer(&recording));
    let page = ready(&mut story);
    let facts = needs(&mut story);
    assert_eq!(facts["version"], page["version"]);
    assert_eq!(facts["review_digest"], page["review_digest"]);
    assert_eq!(facts["ends_at"], page["ends_at"]);
    assert_eq!(
        facts["sign_ins"],
        json!([{"provider": "exa", "address": null, "reference": reference(&recording),
        "packages": [{"kind": "plugin", "name": name, "version": "1.0.0"}]}])
    );
    assert!(review(&mut story)["sign_ins"].is_object());
    let anew = story.send(json!({"check_again": {}}));
    assert!(
        anew["changed"]
            .as_array()
            .unwrap()
            .contains(&json!("review"))
    );
    assert!(needs(&mut story).is_null());
    let mut next = recording;
    next["result"]["review_id"] = json!("replacement-review-id");
    let changed = story.heard(id(&anew, "asks", 0), answer(&next));
    assert!(
        changed["changed"]
            .as_array()
            .unwrap()
            .contains(&json!("review"))
    );
    let new_facts = needs(&mut story);
    assert_ne!(new_facts["version"], facts["version"]);
    assert_eq!(new_facts["review_id"], "replacement-review-id");

    let again = story.send(json!({"check_again": {}}));
    next["result"]["review_id"] = json!("flawed-review-id");
    next["result"]["review_digest"] = json!("c".repeat(64));
    next["result"]["packages"][0]["unfamiliar_access"] = json!(true);
    story.heard(id(&again, "asks", 0), answer(&next));
    assert!(!review(&mut story)["flaws"].as_array().unwrap().is_empty());
    assert!(needs(&mut story).is_null());
    let page = ready(&mut story);
    assert!(page["yes"]["why_not"].is_object());
    no_mutation(&story.send(yes(&page, "flawed")));

    let (mut another, key) = setup("skill", "@cortexkit/skill-issue-workflow", "en");
    let opened = prepare(&mut another, &key);
    let recorded = producer(
        "catalog-review-v2/agent-plugin-present-dependency.json",
        "agent-plugin-present-dependency-prepare",
    );
    another.heard(id(&opened, "asks", 0), answer(&recorded));
    let drawn = review(&mut another);
    let packages = drawn["packages"].as_array().unwrap();
    assert_eq!(
        (
            &packages[0]["key"],
            &packages[0]["change"],
            &packages[0]["is_subject"]
        ),
        (&key, &json!("added"), &json!(true))
    );
    assert_eq!(
        packages[1]["key"],
        json!({"kind": "plugin", "name": "@example/plugin-linear"})
    );
    assert_eq!(
        (&packages[1]["change"], &packages[1]["is_subject"]),
        (&json!("present"), &json!(false))
    );
    story.turns.extend(another.turns);
    story.questions.extend(another.questions);
    story.fixture()
}

pub(super) fn program() -> Value {
    let name = "@example/flow-board-tidy";
    let (mut story, key) = setup("flow", name, "en");
    let opened = prepare(&mut story, &key);
    let mut recording = producer(
        "catalog-review-v2/sections.json",
        "phone-install-with-picks",
    );
    let program = (0..450)
        .map(|i| format!("// private program {i:03} {}", "x".repeat(60)))
        .collect::<Vec<_>>()
        .join("\n");
    let hash = "ce6e5500d7465de8d042064113d277a6b13fed776ee8ee950547ed29228f3729";
    for path in [
        "/result/sources/0",
        "/result/sections/0/facts/0/flow/source",
    ] {
        let source = recording.pointer_mut(path).unwrap();
        source["bytes"] = json!(program.len());
        source["sha256"] = json!(hash);
    }
    story.heard(id(&opened, "asks", 0), answer(&recording));
    let page = ready(&mut story);
    let tap = review(&mut story)["packages"][0]["source_tap"].take();
    assert_eq!(tap, json!({"version": page["version"], "package": name}));
    let mut fetching = story.send(json!({"open_source": tap}));
    assert_eq!(fetching["asks"][0]["operation"], "catalog.review_source");
    let text_id = sheet(&mut story)["text_id"].take();
    for (offset, chunk) in program.as_bytes().chunks(16_384).enumerate() {
        let request: Value =
            serde_json::from_str(fetching["asks"][0]["params"].as_str().unwrap()).unwrap();
        let offset = offset * 16_384;
        assert_eq!(request["offset"], offset);
        let part = json!({"bytes": STANDARD.encode(chunk), "expires_at_ms": 600100,
            "language": "javascript", "offset": offset, "sha256": hash, "total": program.len()});
        fetching = story.heard(id(&fetching, "asks", 0), answer(&json!({"result": part})));
    }
    assert_eq!(fetching["asks"], json!([]));
    let after = sheet(&mut story);
    assert!(!after.to_string().contains("private program"));
    assert_eq!(after["text_id"], text_id);
    for (offset, count, next) in [
        (0, 200, json!(200)),
        (200, 200, json!(400)),
        (400, 50, Value::Null),
    ] {
        let part = story.view("text", json!({"id": text_id, "offset": offset}));
        let lines = part["text"]["lines"].as_array().unwrap();
        assert_eq!(lines.len(), count);
        assert!(
            lines[0]["line"]["parts"][0]["words"]["text"]
                .as_str()
                .unwrap()
                .starts_with(&format!("// private program {offset:03}"))
        );
        assert_eq!(part["text"]["next_offset"], next);
    }
    let closed = story.send(json!({"close_sheet": {}}));
    assert!(
        closed["changed"]
            .as_array()
            .unwrap()
            .contains(&json!("text"))
    );
    assert!(story.view("text", json!({"id": text_id, "offset": 0}))["text"].is_null());
    story.fixture()
}

pub(super) fn turkish() -> Value {
    let (mut story, _) = skill("tr");
    assert!(sentence_count(&sheet(&mut story), "tr") > 0);
    assert!(sentence_count(&review(&mut story), "tr") > 0);
    story.fixture()
}

pub(super) fn standing() -> Value {
    let (mut story, key) = setup("flow", "@cortexkit/flow", "en");
    let read = story.send(json!({"must_read": {"computer": "studio"}}));
    let recording = sample("catalog-installed-v1.11/readiness.json");
    story.heard(id(&read, "asks", 0), answer(&recording[3]["reply"]));
    let package = story.package(&key);
    let computer = &package["page"]["computers"][0];
    assert_eq!(computer["standing"], "not_ready");
    let mut versions: Vec<_> = computer["versions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one["standing"].as_str().unwrap())
        .collect();
    versions.sort_unstable();
    assert_eq!(versions, ["not_ready", "ready"]);
    story.fixture()
}

// Run the safety stories independently as well as exporting their replies for Swift.
macro_rules! checks {
    ($($check:ident => $story:ident),* $(,)?) => {$(
        #[test]
        fn $check() { $story(); }
    )*};
}

checks! {
    one_yes_sends_once_and_never_claims_installation_early => whole_installation,
    displayed_review_and_choices_are_required => stale_yes,
    end_sign_retires_the_signature => late_signature,
    signed_permissions_are_kept_before_apply => sealed_before_apply,
    cancellation_keeps_choices_without_a_record => cancelled_signature,
    lost_answer_reopens_and_restart_asks_without_sending => lost_and_restored,
    unopenable_seal_does_not_prevent_a_status_read => unopenable_seal,
    incomplete_review_cannot_be_approved => flawed_review,
    sign_in_facts_follow_only_the_current_complete_review => review_needs,
    source_is_paged_until_sheet_closes => program,
    sheet_and_review_use_turkish => turkish,
    package_computer_and_versions_have_standing => standing,
}
