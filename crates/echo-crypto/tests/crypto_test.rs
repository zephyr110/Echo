use std::ffi::{CStr, CString};

use echo_crypto::dispatch;
use echo_crypto::ffi::{echo_crypto_call, echo_crypto_free};
use serde_json::{json, Value};

fn call(req: Value) -> Value {
    let out = dispatch(&req.to_string());
    serde_json::from_str(&out).unwrap_or_else(|e| panic!("non-json output {out}: {e}"))
}

fn ok(req: Value) -> Value {
    let v = call(req);
    assert_eq!(v["ok"], true, "expected ok, got {v}");
    v
}

fn err(req: Value) -> String {
    let v = call(req);
    assert_eq!(v["ok"], false, "expected error, got {v}");
    v["error"].as_str().unwrap().to_string()
}

fn new_account() -> Value {
    let a = ok(json!({"op": "generate_account"}));
    assert!(!a["identity_key"].as_str().unwrap().is_empty());
    assert!(!a["signing_key"].as_str().unwrap().is_empty());
    assert!(a["pickle"].is_object());
    a
}

#[test]
fn generate_account_roundtrips_through_pickle() {
    let a = new_account();
    let info = ok(json!({"op": "account_info", "pickle": a["pickle"]}));
    assert_eq!(info["identity_key"], a["identity_key"]);
    assert_eq!(info["signing_key"], a["signing_key"]);

    let text = serde_json::to_string(&a["pickle"]).unwrap();
    let parsed: Value = serde_json::from_str(&text).unwrap();
    let info2 = ok(json!({"op": "account_info", "pickle": parsed}));
    assert_eq!(info2["identity_key"], a["identity_key"]);
}

#[test]
fn generate_one_time_keys_marks_published_and_is_idempotent() {
    let mut a = new_account();
    let r = ok(json!({"op": "generate_one_time_keys", "pickle": a["pickle"], "count": 5}));
    let keys = r["one_time_keys"].as_array().unwrap();
    assert_eq!(keys.len(), 5);
    for k in keys {
        assert!(!k.as_str().unwrap().is_empty());
    }
    let second = ok(json!({"op": "generate_one_time_keys", "pickle": r["pickle"], "count": 5}));
    assert_eq!(second["one_time_keys"].as_array().unwrap().len(), 5);
    a["pickle"] = second["pickle"].clone();
    ok(json!({"op": "account_info", "pickle": a["pickle"]}));
}

#[test]
fn full_handshake_and_bidirectional_ratchet() {
    let alice = new_account();
    let bob = new_account();
    let bob_keys = ok(json!({"op": "generate_one_time_keys", "pickle": bob["pickle"], "count": 3}));
    let bob_otk = bob_keys["one_time_keys"][0].as_str().unwrap();
    let bob_pickle = bob_keys["pickle"].clone();

    let out = ok(json!({
        "op": "create_outbound",
        "pickle": alice["pickle"],
        "identity_key": bob["identity_key"],
        "one_time_key": bob_otk,
    }));
    let mut a_session = out["session_pickle"].clone();

    let enc1 = ok(json!({"op": "encrypt", "session_pickle": a_session, "plaintext": "hello bob"}));
    a_session = enc1["session_pickle"].clone();
    let env1: Value = serde_json::from_str(enc1["envelope"].as_str().unwrap()).unwrap();
    assert_eq!(env1["type"], 0, "first message must be prekey");

    let inb = ok(json!({
        "op": "create_inbound",
        "pickle": bob_pickle,
        "identity_key": alice["identity_key"],
        "envelope": enc1["envelope"],
    }));
    assert_eq!(inb["plaintext"], "hello bob");
    let bob_pickle = inb["pickle"].clone();
    let mut b_session = inb["session_pickle"].clone();

    for i in 0..5 {
        let b = ok(
            json!({"op": "encrypt", "session_pickle": b_session, "plaintext": format!("bob {i}")}),
        );
        b_session = b["session_pickle"].clone();
        let env: Value = serde_json::from_str(b["envelope"].as_str().unwrap()).unwrap();
        assert_eq!(env["type"], 1, "reply should be a normal message");
        let d =
            ok(json!({"op": "decrypt", "session_pickle": a_session, "envelope": b["envelope"]}));
        assert_eq!(d["plaintext"], format!("bob {i}"));
        a_session = d["session_pickle"].clone();

        let a = ok(
            json!({"op": "encrypt", "session_pickle": a_session, "plaintext": format!("alice {i} 你好")}),
        );
        a_session = a["session_pickle"].clone();
        let d =
            ok(json!({"op": "decrypt", "session_pickle": b_session, "envelope": a["envelope"]}));
        assert_eq!(d["plaintext"], format!("alice {i} 你好"));
        b_session = d["session_pickle"].clone();
    }
    ok(json!({"op": "account_info", "pickle": bob_pickle}));
}

#[test]
fn out_of_order_messages_still_decrypt() {
    let alice = new_account();
    let bob = new_account();
    let bob_keys = ok(json!({"op": "generate_one_time_keys", "pickle": bob["pickle"], "count": 1}));
    let out = ok(json!({
        "op": "create_outbound",
        "pickle": alice["pickle"],
        "identity_key": bob["identity_key"],
        "one_time_key": bob_keys["one_time_keys"][0],
    }));
    let mut a_session = out["session_pickle"].clone();
    let prekey =
        ok(json!({"op": "encrypt", "session_pickle": a_session, "plaintext": "prekey hello"}));
    a_session = prekey["session_pickle"].clone();

    let inb = ok(json!({
        "op": "create_inbound",
        "pickle": bob_keys["pickle"],
        "identity_key": alice["identity_key"],
        "envelope": prekey["envelope"],
    }));
    assert_eq!(inb["plaintext"], "prekey hello");
    let mut b_session = inb["session_pickle"].clone();

    // 同一条链上连续发两条，Bob 先收到第二条再收到第一条
    let first = ok(json!({"op": "encrypt", "session_pickle": a_session, "plaintext": "first"}));
    a_session = first["session_pickle"].clone();
    let second = ok(json!({"op": "encrypt", "session_pickle": a_session, "plaintext": "second"}));

    let d2 =
        ok(json!({"op": "decrypt", "session_pickle": b_session, "envelope": second["envelope"]}));
    assert_eq!(d2["plaintext"], "second");
    b_session = d2["session_pickle"].clone();
    let d1 =
        ok(json!({"op": "decrypt", "session_pickle": b_session, "envelope": first["envelope"]}));
    assert_eq!(d1["plaintext"], "first");
    b_session = d1["session_pickle"].clone();

    // 乱序解密后会话仍可继续双向收发
    let reply = ok(json!({"op": "encrypt", "session_pickle": b_session, "plaintext": "ack"}));
    let d3 =
        ok(json!({"op": "decrypt", "session_pickle": a_session, "envelope": reply["envelope"]}));
    assert_eq!(d3["plaintext"], "ack");
}

#[test]
fn tampered_envelope_fails_to_decrypt() {
    let alice = new_account();
    let bob = new_account();
    let bob_keys = ok(json!({"op": "generate_one_time_keys", "pickle": bob["pickle"], "count": 1}));
    let out = ok(json!({
        "op": "create_outbound",
        "pickle": alice["pickle"],
        "identity_key": bob["identity_key"],
        "one_time_key": bob_keys["one_time_keys"][0],
    }));
    let enc = ok(
        json!({"op": "encrypt", "session_pickle": out["session_pickle"], "plaintext": "secret"}),
    );
    let inb = ok(json!({
        "op": "create_inbound",
        "pickle": bob_keys["pickle"],
        "identity_key": alice["identity_key"],
        "envelope": enc["envelope"],
    }));
    let mut env: Value = serde_json::from_str(enc["envelope"].as_str().unwrap()).unwrap();
    let body = env["body"].as_str().unwrap().to_string();
    let mut bytes = body.into_bytes();
    let mid = bytes.len() / 2;
    bytes[mid] = if bytes[mid] == b'A' { b'B' } else { b'A' };
    env["body"] = Value::String(String::from_utf8(bytes).unwrap());

    let r = call(json!({
        "op": "decrypt",
        "session_pickle": inb["session_pickle"],
        "envelope": env.to_string(),
    }));
    assert_eq!(r["ok"], false, "tampered envelope must not decrypt: {r}");
}

#[test]
fn non_utf8_plaintext_keeps_updated_pickles() {
    use vodozemac::olm::{Account, SessionConfig};
    let alice = Account::new();
    let mut bob = Account::new();
    bob.generate_one_time_keys(1);
    let otk = bob.one_time_keys().into_values().next().unwrap();
    bob.mark_keys_as_published();
    let mut session = alice
        .create_outbound_session(SessionConfig::version_1(), bob.curve25519_key(), otk)
        .unwrap();

    let prekey = session.encrypt(b"\xff\xfe").unwrap();
    let r = ok(json!({
        "op": "create_inbound",
        "pickle": serde_json::to_value(bob.pickle()).unwrap(),
        "identity_key": alice.curve25519_key().to_base64(),
        "envelope": serde_json::to_string(&prekey).unwrap(),
    }));
    assert_eq!(r["utf8"], false);
    assert!(r["plaintext"].as_str().unwrap().contains('\u{FFFD}'));
    assert!(r["pickle"].is_object());
    let mut bob_session = r["session_pickle"].clone();

    let normal = session.encrypt(b"ok").unwrap();
    let d = ok(json!({
        "op": "decrypt",
        "session_pickle": bob_session,
        "envelope": serde_json::to_string(&normal).unwrap(),
    }));
    assert_eq!(d["plaintext"], "ok");
    assert_eq!(d["utf8"], true);
    bob_session = d["session_pickle"].clone();

    let bad = session.encrypt(b"\xff\xfe").unwrap();
    let d = ok(json!({
        "op": "decrypt",
        "session_pickle": bob_session,
        "envelope": serde_json::to_string(&bad).unwrap(),
    }));
    assert_eq!(d["utf8"], false);

    // 非 UTF-8 那条也推进了棘轮，回传的 session_pickle 能继续解后续消息
    let after = session.encrypt(b"after").unwrap();
    let d = ok(json!({
        "op": "decrypt",
        "session_pickle": d["session_pickle"],
        "envelope": serde_json::to_string(&after).unwrap(),
    }));
    assert_eq!(d["plaintext"], "after");
}

#[test]
fn safety_number_is_symmetric_and_well_formed() {
    let a = new_account();
    let b = new_account();
    let c = new_account();
    let ab = ok(json!({
        "op": "safety_number",
        "identity_key": a["identity_key"],
        "other_identity_key": b["identity_key"],
    }));
    let ba = ok(json!({
        "op": "safety_number",
        "identity_key": b["identity_key"],
        "other_identity_key": a["identity_key"],
    }));
    assert_eq!(ab["safety_number"], ba["safety_number"]);
    let s = ab["safety_number"].as_str().unwrap();
    let groups: Vec<&str> = s.split(' ').collect();
    assert_eq!(groups.len(), 12);
    for g in groups {
        assert_eq!(g.len(), 5);
        assert!(g.chars().all(|ch| ch.is_ascii_digit()));
    }
    let ac = ok(json!({
        "op": "safety_number",
        "identity_key": a["identity_key"],
        "other_identity_key": c["identity_key"],
    }));
    assert_ne!(ab["safety_number"], ac["safety_number"]);
}

#[test]
fn errors_are_reported_for_bad_input() {
    let a = new_account();
    assert!(!err(json!({"op": "nope"})).is_empty());
    assert!(err(json!({"op": "account_info"})).contains("pickle"));
    assert!(err(json!({"op": "account_info", "pickle": {"bogus": 1}})).contains("pickle"));
    assert!(err(json!({"op": "account_info", "pickle": 42})).contains("pickle"));
    assert!(err(json!({"op": "create_outbound", "pickle": a["pickle"], "identity_key": "!!!", "one_time_key": "!!!"})).contains("key"));
    assert!(
        err(json!({"op": "encrypt", "session_pickle": {}, "plaintext": "x"})).contains("session")
    );
    assert!(
        !err(json!({"op": "generate_one_time_keys", "pickle": a["pickle"], "count": "many"}))
            .is_empty()
    );

    let bad = dispatch("not json");
    let v: Value = serde_json::from_str(&bad).unwrap();
    assert_eq!(v["ok"], false);
}

#[test]
fn c_abi_call_and_free_roundtrip() {
    let req = CString::new(json!({"op": "generate_account"}).to_string()).unwrap();
    let out = unsafe { echo_crypto_call(req.as_ptr()) };
    assert!(!out.is_null());
    let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_string();
    unsafe { echo_crypto_free(out) };
    let v: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(v["ok"], true);

    let null_out = unsafe { echo_crypto_call(std::ptr::null()) };
    assert!(!null_out.is_null());
    let text = unsafe { CStr::from_ptr(null_out) }
        .to_str()
        .unwrap()
        .to_string();
    unsafe { echo_crypto_free(null_out) };
    let v: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(v["ok"], false);

    let invalid_utf8: [u8; 3] = [0xff, 0xfe, 0x00];
    let out = unsafe { echo_crypto_call(invalid_utf8.as_ptr() as *const std::os::raw::c_char) };
    let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_string();
    unsafe { echo_crypto_free(out) };
    let v: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(v["ok"], false);

    unsafe { echo_crypto_free(std::ptr::null_mut()) };
}
