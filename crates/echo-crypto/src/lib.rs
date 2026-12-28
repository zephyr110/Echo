//! JSON 调度层 + C ABI。Swift 端只认识 `dispatch` 的 JSON 协议，
//! 账户与 Olm session 由调用方以 pickle JSON 保存和回传。

use serde_json::{json, Value};
use sha2::{Digest, Sha512};
use vodozemac::olm::{Account, AccountPickle, OlmMessage, Session, SessionConfig, SessionPickle};
use vodozemac::Curve25519PublicKey;

pub mod ffi;

pub fn dispatch(input: &str) -> String {
    let response = match serde_json::from_str::<Value>(input)
        .map_err(|e| format!("invalid json: {e}"))
        .and_then(|req| handle(&req))
    {
        Ok(Value::Object(mut data)) => {
            data.insert("ok".into(), Value::Bool(true));
            Value::Object(data)
        }
        Ok(_) => json!({ "ok": false, "error": "internal: non-object result" }),
        Err(e) => json!({ "ok": false, "error": e }),
    };
    response.to_string()
}

fn handle(req: &Value) -> Result<Value, String> {
    match str_field(req, "op")? {
        "generate_account" => op_generate_account(),
        "account_info" => op_account_info(req),
        "generate_one_time_keys" => op_generate_one_time_keys(req),
        "create_outbound" => op_create_outbound(req),
        "create_inbound" => op_create_inbound(req),
        "encrypt" => op_encrypt(req),
        "decrypt" => op_decrypt(req),
        "safety_number" => op_safety_number(req),
        other => Err(format!("unknown op: {other}")),
    }
}

fn field<'a>(v: &'a Value, key: &str) -> Result<&'a Value, String> {
    v.get(key).ok_or_else(|| format!("missing field: {key}"))
}

fn str_field<'a>(v: &'a Value, key: &str) -> Result<&'a str, String> {
    field(v, key)?
        .as_str()
        .ok_or_else(|| format!("field {key} must be a string"))
}

fn curve_key(s: &str, what: &str) -> Result<Curve25519PublicKey, String> {
    Curve25519PublicKey::from_base64(s).map_err(|e| format!("invalid {what} key: {e}"))
}

fn account_from(req: &Value) -> Result<Account, String> {
    let v = field(req, "pickle")?;
    let pickle: AccountPickle =
        serde_json::from_value(v.clone()).map_err(|e| format!("bad account pickle: {e}"))?;
    Ok(Account::from_pickle(pickle))
}

fn account_pickle_value(account: &Account) -> Result<Value, String> {
    serde_json::to_value(account.pickle()).map_err(|e| format!("serialize account pickle: {e}"))
}

fn session_from(req: &Value) -> Result<Session, String> {
    let v = field(req, "session_pickle")?;
    let pickle: SessionPickle =
        serde_json::from_value(v.clone()).map_err(|e| format!("bad session pickle: {e}"))?;
    Ok(Session::from_pickle(pickle))
}

fn session_pickle_value(session: &Session) -> Result<Value, String> {
    serde_json::to_value(session.pickle()).map_err(|e| format!("serialize session pickle: {e}"))
}

fn parse_envelope(envelope: &str) -> Result<OlmMessage, String> {
    serde_json::from_str(envelope).map_err(|e| format!("bad envelope: {e}"))
}

/// 非 UTF-8 明文不算解密失败：棘轮状态已前进，pickle 必须照常回传给调用方。
fn plaintext_fields(bytes: Vec<u8>) -> (String, bool) {
    match String::from_utf8(bytes) {
        Ok(s) => (s, true),
        Err(e) => (String::from_utf8_lossy(e.as_bytes()).into_owned(), false),
    }
}

fn op_generate_account() -> Result<Value, String> {
    let account = Account::new();
    Ok(json!({
        "identity_key": account.curve25519_key().to_base64(),
        "signing_key": account.ed25519_key().to_base64(),
        "pickle": account_pickle_value(&account)?,
    }))
}

fn op_account_info(req: &Value) -> Result<Value, String> {
    let account = account_from(req)?;
    Ok(json!({
        "identity_key": account.curve25519_key().to_base64(),
        "signing_key": account.ed25519_key().to_base64(),
    }))
}

fn op_generate_one_time_keys(req: &Value) -> Result<Value, String> {
    let mut account = account_from(req)?;
    let count = match req.get("count") {
        None | Some(Value::Null) => 50,
        Some(v) => v
            .as_u64()
            .ok_or_else(|| "field count must be a number".to_string())?,
    }
    .clamp(1, 200) as usize;
    account.generate_one_time_keys(count);
    // 按 KeyId 的 base64 字符串排序，只为顺序确定
    let mut pairs: Vec<(String, String)> = account
        .one_time_keys()
        .iter()
        .map(|(id, k)| (id.to_base64(), k.to_base64()))
        .collect();
    pairs.sort();
    let one_time_keys: Vec<String> = pairs.into_iter().map(|(_, k)| k).collect();
    account.mark_keys_as_published();
    Ok(json!({
        "one_time_keys": one_time_keys,
        "pickle": account_pickle_value(&account)?,
    }))
}

fn op_create_outbound(req: &Value) -> Result<Value, String> {
    let account = account_from(req)?;
    let identity = curve_key(str_field(req, "identity_key")?, "identity")?;
    let one_time = curve_key(str_field(req, "one_time_key")?, "one-time")?;
    let session = account
        .create_outbound_session(SessionConfig::version_1(), identity, one_time)
        .map_err(|e| format!("create outbound session: {e}"))?;
    Ok(json!({ "session_pickle": session_pickle_value(&session)? }))
}

fn op_create_inbound(req: &Value) -> Result<Value, String> {
    let mut account = account_from(req)?;
    let identity = curve_key(str_field(req, "identity_key")?, "identity")?;
    let msg = parse_envelope(str_field(req, "envelope")?)?;
    let OlmMessage::PreKey(prekey) = msg else {
        return Err("envelope is not a prekey message".into());
    };
    // 一次性密钥的消费由 vodozemac 内部完成并体现在更新后的 account pickle 里
    let result = account
        .create_inbound_session(SessionConfig::version_1(), identity, &prekey)
        .map_err(|e| format!("create inbound session: {e}"))?;
    let (plaintext, utf8) = plaintext_fields(result.plaintext);
    Ok(json!({
        "plaintext": plaintext,
        "utf8": utf8,
        "pickle": account_pickle_value(&account)?,
        "session_pickle": session_pickle_value(&result.session)?,
    }))
}

fn op_encrypt(req: &Value) -> Result<Value, String> {
    let mut session = session_from(req)?;
    let plaintext = str_field(req, "plaintext")?;
    let msg = session
        .encrypt(plaintext.as_bytes())
        .map_err(|e| format!("encrypt failed: {e}"))?;
    let envelope = serde_json::to_string(&msg).map_err(|e| format!("serialize envelope: {e}"))?;
    Ok(json!({
        "envelope": envelope,
        "session_pickle": session_pickle_value(&session)?,
    }))
}

fn op_decrypt(req: &Value) -> Result<Value, String> {
    let mut session = session_from(req)?;
    let msg = parse_envelope(str_field(req, "envelope")?)?;
    let plaintext = session
        .decrypt(&msg)
        .map_err(|e| format!("decrypt failed: {e}"))?;
    let (plaintext, utf8) = plaintext_fields(plaintext);
    Ok(json!({
        "plaintext": plaintext,
        "utf8": utf8,
        "session_pickle": session_pickle_value(&session)?,
    }))
}

fn op_safety_number(req: &Value) -> Result<Value, String> {
    let a = curve_key(str_field(req, "identity_key")?, "identity")?;
    let b = curve_key(str_field(req, "other_identity_key")?, "identity")?;
    Ok(json!({ "safety_number": safety_number(&a, &b) }))
}

fn safety_number(a: &Curve25519PublicKey, b: &Curve25519PublicKey) -> String {
    let (sa, sb) = (a.to_base64(), b.to_base64());
    let (first, second) = if sa <= sb { (sa, sb) } else { (sb, sa) };
    let mut groups = Vec::with_capacity(12);
    for i in 0..12u8 {
        let mut hasher = Sha512::new();
        hasher.update(b"EchoSafetyNumber");
        hasher.update(first.as_bytes());
        hasher.update(second.as_bytes());
        hasher.update([i]);
        let digest = hasher.finalize();
        let mut n = 0u32;
        for byte in &digest[..5] {
            n = (n << 8) | u32::from(*byte);
        }
        groups.push(format!("{:05}", n % 100_000));
    }
    groups.join(" ")
}
