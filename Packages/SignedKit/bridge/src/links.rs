//! Whether the words of a link name another site than the one that it leads to.

use std::panic::{AssertUnwindSafe, catch_unwind};

use link_words::{Misled, misled};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply, input,
    say::{Say, members, object, structs},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Link {
    words: String,
    address: String,
}

structs! {
    Misled { says, leads, address }
}

fn read(request: &[u8]) -> Value {
    match serde_json::from_slice::<Link>(request) {
        Ok(link) => json!({"ok": {"misled": misled(&link.words, &link.address).say()}}),
        Err(_) => json!({"refused": {"bad_request": {"part": "link"}}}),
    }
}

/// Says what a link's words name and where it leads, when these are two different sites.
///
/// `request` is `{words, address}`, and the reply `{misled}`, which is null for a link that leads where its words say.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_link_misled(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the bytes.
    let request = unsafe { input(request, len) };
    let says = catch_unwind(AssertUnwindSafe(|| read(request)))
        .unwrap_or_else(|_| json!({"refused": {"panicked": {}}}));
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asked(words: &str, address: &str) -> Value {
        read(
            json!({"words": words, "address": address})
                .to_string()
                .as_bytes(),
        )
    }

    #[test]
    fn a_link_that_leads_elsewhere_is_told() {
        assert_eq!(
            asked(
                "example.com",
                "https://tickets.elsewhere.example/login?next=%2Fferry"
            ),
            json!({"ok": {"misled": {
                "says": "example.com",
                "leads": "tickets.elsewhere.example",
                "address": "https://tickets.elsewhere.example/login?next=%2Fferry",
            }}})
        );
    }

    #[test]
    fn a_link_that_leads_where_it_says_is_not() {
        for (words, address) in [
            ("github.com", "https://github.com/login"),
            ("the timetable", "https://tickets.elsewhere.example/"),
            ("", "https://tickets.elsewhere.example/"),
        ] {
            assert_eq!(
                asked(words, address),
                json!({"ok": {"misled": null}}),
                "{words}"
            );
        }
    }

    #[test]
    fn what_is_no_link_is_refused() {
        for request in ["", "{}", r#"{"words": "a", "address": "b", "more": 1}"#] {
            assert_eq!(
                read(request.as_bytes()),
                json!({"refused": {"bad_request": {"part": "link"}}})
            );
        }
    }
}
