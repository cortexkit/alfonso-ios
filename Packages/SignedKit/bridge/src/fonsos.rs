//! Who decides which Fonsos the person knows. The app says it with each reading, in one of two ways:
//!
//! - **`{"known": [{"agent_id", "name"}, …]}`**: this phone's own names for all Fonsos that it knows. The crate trusts only these, and
//!   puts the id behind every other name, also inside of a sentence. An empty list means that the phone knows none, so then each one gets
//!   its id.
//! - **`"judged_by_app"`**, for cards. The crate takes the names on the card as good, and the app puts the id beside those that it doesn't
//!   know. **What is given up with it:** the crate no longer finds a Fonso that carries the name of another one. Only the app's
//!   `SignedCard.Holder.nameWithID` does. It shows the id for a Fonso that this phone doesn't know, and for one that a computer calls by
//!   another's name. `ChoicePermissionTests.aFonsoIsNamedAsThisPhoneKnowsIt` in `AlfonsoTests/Grant` has a test case for each.

use phone_signed::{ChoiceGrant, Facts, Holder, Named, OwnFonso, Permission, Place};
use serde::Deserialize;
use serde_json::Value;

/// How the app wants Fonsos to be judged. It has to say so: a missing answer is refused.
#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Fonsos {
    Known(Vec<KnownFonso>),
    JudgedByApp,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct KnownFonso {
    agent_id: String,
    name: String,
}

impl Fonsos {
    /// This phone's names, or `None` if the app judges.
    pub fn known(self) -> Option<Vec<OwnFonso>> {
        let Self::Known(known) = self else {
            return None;
        };
        let own = |KnownFonso { agent_id, name }| OwnFonso { agent_id, name };
        Some(known.into_iter().map(own).collect())
    }
}

/// The same place for a second reading, in which the Fonsos are called as the first one has found them on the card. It's only for what
/// the page says. What gets signed always comes from the first reading.
pub(crate) fn named_as_found<'a>(place: &Place, found: impl Iterator<Item = &'a Named>) -> Place {
    let own = |named: &Named| {
        Some(OwnFonso {
            agent_id: named.id.clone(),
            name: named.name.clone()?,
        })
    };
    Place {
        own_fonsos: found.filter_map(own).collect(),
        ..place.clone()
    }
}

/// The Fonsos on a card.
pub(crate) fn on_card(facts: Option<&Facts>) -> Vec<&Named> {
    match facts {
        Some(Facts::Permission(permission)) => in_permission(permission).collect(),
        Some(Facts::Permissions(all)) => all.iter().flat_map(in_permission).collect(),
        Some(Facts::Install(install)) => (install.permissions.iter())
            .flat_map(|one| in_permission(&one.permission))
            .collect(),
        Some(Facts::SecretUse(asked)) => (asked.requests.iter())
            .filter_map(|one| one.says.as_ref()?.asks.fonso.as_ref())
            .collect(),
        Some(Facts::Settings(_) | Facts::VaultAccess(_) | Facts::RecoveryTransfer(_)) | None => {
            Vec::new()
        }
    }
}

/// The Fonsos behind a choice.
pub(crate) fn behind(grant: &ChoiceGrant) -> impl Iterator<Item = &Named> {
    in_permission(grant.permission())
}

fn in_permission(permission: &Permission) -> impl Iterator<Item = &Named> {
    permission.rows.iter().filter_map(|row| match &row.holder {
        Holder::Fonso { name, .. } => Some(name),
        _ => None,
    })
}

/// In the second reading it's this phone that has given the names. But they come from the card, so it says again who has given them there.
pub(crate) fn named_by_the_card(first: &Value, again: &mut Value) {
    match (first, again) {
        (Value::Object(first), Value::Object(again)) => {
            for (name, value) in again {
                match first.get(name) {
                    Some(says) if name == "named_by" => *value = says.clone(),
                    Some(says) => named_by_the_card(says, value),
                    None => {}
                }
            }
        }
        (Value::Array(first), Value::Array(again)) => {
            for (first, again) in first.iter().zip(again) {
                named_by_the_card(first, again);
            }
        }
        _ => {}
    }
}
