use approval_words::{GlanceWords, Headline};
use phone_approval::GlanceAsker;
use serde_json::{Value, json, value::RawValue};

use super::{Refusal, Result, private_turn, read, success};
use crate::{
    Reply, input,
    say::{Say, enums, members, object},
};

enums! {
    Headline {
        Self::Card(text) => "card" (text),
        Self::App(text) => "app" (text),
    }
    GlanceAsker {
        Self::Person { person } => "person" (person),
        Self::Issuer { module } => "issuer" (module),
        Self::Computer => "computer" (),
        Self::ApprovalNeeded => "approval_needed" (),
    }
}

fn row(card: &[u8], facts: &[u8]) -> Result<Value> {
    let (names, app) = read::glance(facts)?;
    // Let the rules describe an unreadable card, even when its bytes are not JSON at all.
    let raw = serde_json::from_slice::<Box<RawValue>>(card).unwrap_or_default();
    let reading = phone_approval::glance(&raw.into(), &names);
    let glance = reading.glance();
    let GlanceWords {
        above,
        line,
        place,
        asked_on,
        card,
    } = app.with(|app| approval_words::glance(&reading, app));
    Ok(json!({
        "above": above.say(),
        "line": line.say(),
        "place": place.say(),
        "asked_on": asked_on.say(),
        "card": card.say(),
        "asker": glance.asker.say(),
        "expires_at_ms": glance.expires_at_ms,
        "protected": glance.protected,
    }))
}

/// Gives the words and facts for one bell row. Neither argument is retained.
///
/// # Safety
/// The byte pointers are NULL or point to readable buffers of their stated lengths, and `reply` points to writable memory.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_glance(
    card: *const u8,
    card_len: usize,
    facts: *const u8,
    facts_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises these buffers for the call.
    let (card, facts) = unsafe { (input(card, card_len), input(facts, facts_len)) };
    let says = match private_turn(|| row(card, facts).map(success)) {
        Ok(Ok(reply)) => reply,
        Ok(Err(refusal)) => refusal.reply(),
        Err(_) => Refusal::Panicked.reply(),
    };
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(says) };
}
