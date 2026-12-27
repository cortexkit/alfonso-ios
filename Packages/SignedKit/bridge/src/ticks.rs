//! What a tap does in a list of things to tick, also where a mailbox lies in its account.

use std::panic::{AssertUnwindSafe, catch_unwind};

use serde::Deserialize;
use serde_json::{Value, json};
use tick_list::{Mark, Row, Tapped, TickList};

use crate::{Reply, input};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    rows: Vec<RowSays>,
    max: u64,
    /// The ids ticked before the tap.
    ticked: Vec<String>,
    /// The id of the row that was tapped, or `null` to learn only how the rows stand.
    tap: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RowSays {
    id: String,
    within: Option<String>,
    stays_out: bool,
    stands_alone: bool,
}

fn word(mark: Mark) -> &'static str {
    match mark {
        Mark::Off => "off",
        Mark::Partly => "partly",
        Mark::On => "on",
        Mark::Through => "through",
    }
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Asked>(request) else {
        return json!({"refused": {"bad_request": {"part": "ticks"}}});
    };
    let rows = asked.rows.into_iter().map(|row| Row {
        id: row.id,
        within: row.within,
        stays_out: row.stays_out,
        stands_alone: row.stands_alone,
    });
    let list = TickList::new(rows.collect(), asked.max);
    let before = || asked.ticked.iter().map(String::as_str);
    let mut ticked = list.settled(before());
    let mut no_longer_follows = None;
    let mut needs = None;
    if let Some(id) = &asked.tap {
        match list.tap(before(), id) {
            Tapped::Changed(change) => {
                ticked = change.ticked;
                no_longer_follows = change.no_longer_follows;
            }
            Tapped::TooMany { needs: ids } => needs = Some(ids),
            Tapped::Nothing => {}
        }
    }
    let rows: Vec<Value> = (list.rows())
        .zip(list.shown(ticked.iter().map(String::as_str)))
        .map(|((id, within), row)| {
            json!({"id": id, "within": within, "mark": word(row.mark), "can_change": row.can_change})
        })
        .collect();
    json!({"ok": {"rows": rows, "ticked": ticked, "no_longer_follows": no_longer_follows, "needs": needs}})
}

/// Says how the rows of a list stand, after a tap on one of them if there was one.
///
/// `request` is `{rows: [{id, within, stays_out, stands_alone}], max, ticked, tap}`, and the reply
/// `{rows: [{id, within, mark, can_change}], ticked, no_longer_follows, needs}`. `within` in the reply is null in every row when the
/// layers make no sense. `needs` says how many ids there would be when that's more than `max`; then nothing has changed.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_ticks(request: *const u8, len: usize, reply: *mut Reply) {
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

    fn asked(ticked: &[&str], tap: Option<&str>, max: u64) -> Value {
        let row = |id, within, stays_out| json!({"id": id, "within": within, "stays_out": stays_out, "stands_alone": false});
        let rows = [
            row("icloud", None, false),
            row("inbox", Some("icloud"), false),
            row("archive", Some("icloud"), false),
            row("junk", Some("icloud"), true),
        ];
        read(
            json!({"rows": rows, "max": max, "ticked": ticked, "tap": tap})
                .to_string()
                .as_bytes(),
        )
    }

    #[test]
    fn a_tap_on_an_account_ticks_what_lies_in_it() {
        let row = |id, within: Option<&str>, mark| json!({"id": id, "within": within, "mark": mark, "can_change": true});
        assert_eq!(
            asked(&["inbox"], Some("icloud"), 64),
            json!({"ok": {
                "rows": [
                    row("icloud", None, "on"),
                    row("inbox", Some("icloud"), "through"),
                    row("archive", Some("icloud"), "through"),
                    row("junk", Some("icloud"), "off"),
                ],
                "ticked": ["icloud"],
                "no_longer_follows": null,
                "needs": null,
            }})
        );
    }

    #[test]
    fn what_a_tap_costs_and_what_it_cannot_do_is_told() {
        let out = asked(&["icloud"], Some("inbox"), 64);
        assert_eq!(out["ok"]["ticked"], json!(["archive"]));
        assert_eq!(out["ok"]["no_longer_follows"], "icloud");
        let many = asked(&["icloud"], Some("junk"), 1);
        assert_eq!(
            many["ok"]["ticked"],
            json!(["junk"]),
            "one takes the place of the other"
        );
        let many = asked(&["inbox", "archive"], Some("junk"), 2);
        assert_eq!(
            (&many["ok"]["needs"], &many["ok"]["ticked"]),
            (&json!(3), &json!(["inbox", "archive"]))
        );
        assert_eq!(many["ok"]["rows"][3]["can_change"], false);
    }

    #[test]
    fn what_is_no_list_is_refused() {
        for request in [
            "",
            "{}",
            r#"{"rows": [], "max": 1, "ticked": [], "tap": null, "more": 1}"#,
        ] {
            assert_eq!(
                read(request.as_bytes()),
                json!({"refused": {"bad_request": {"part": "ticks"}}})
            );
        }
    }
}
