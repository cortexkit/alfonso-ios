//! Keep storage independent of the order in which a new handle assigns names to computers.

use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use signed_answers::{Card, CardLine, NotGranted, RecordsLine, VaultLine, YesKey};

use super::{
    Ids, Refusal, Result,
    read::{CardName, Object, nullable},
};

const VERSION: u32 = 1;

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields, bound(deserialize = "T: DeserializeOwned"))]
struct Kept<T> {
    version: u32,
    line: Object<T>,
}

fn sealable<T: Serialize>(line: T) -> String {
    let Ok(text) = serde_json::to_string(&Kept {
        version: VERSION,
        line: Object(line),
    }) else {
        panic!("a stored line could not be written");
    };
    text
}

fn readable<T: DeserializeOwned>(text: &str) -> Option<T> {
    let Object(Kept {
        version,
        line: Object(line),
    }) = serde_json::from_str(text).ok()?;
    (version == VERSION).then_some(line)
}

/// Keep the routing fields even when the sealed content cannot be opened, so the crate can still guard the card.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct VaultText {
    card: Object<CardName>,
    vault: String,
    content: String,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct KeptVault {
    card: Object<CardName>,
    vault: String,
    #[serde(deserialize_with = "nullable")]
    key: Option<u64>,
    content: String,
}

impl VaultText {
    pub(super) fn open(self, ids: &mut Ids) -> VaultLine {
        let Self {
            card: Object(card),
            vault,
            content,
        } = self;
        let (key, content) = readable::<KeptVault>(&content)
            .filter(|kept| kept.card.0 == card && kept.vault == vault)
            .map_or_else(
                || (None, String::new()),
                |kept| (kept.key.map(YesKey), kept.content),
            );
        VaultLine {
            card: card.into_card(ids),
            vault: ids.intern(vault),
            key,
            content,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct CardText {
    card: Object<CardName>,
    content: String,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct KeptCard {
    card: Object<CardName>,
    #[serde(deserialize_with = "nullable")]
    key: Option<u64>,
    answer: String,
    until: i64,
    since: i64,
    left_out: Vec<Object<LeftOut>>,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct LeftOut {
    request: String,
    code: String,
}

impl CardText {
    pub(super) fn open(self, ids: &mut Ids) -> Result<CardLine> {
        let Self {
            card: Object(card),
            content,
        } = self;
        // There is no empty CardLine: it would make the machine report a grant and try to send a card answer.
        let Some(KeptCard {
            card: _,
            key,
            answer,
            until,
            since,
            left_out,
        }) = readable::<KeptCard>(&content).filter(|kept| kept.card.0 == card)
        else {
            return Err(Refusal::BadRequest("card_line"));
        };
        let left_out = left_out
            .into_iter()
            .map(|Object(LeftOut { request, code })| NotGranted {
                request,
                code: code.into(),
            })
            .collect();
        Ok(CardLine {
            card: card.into_card(ids),
            key: key.map(YesKey),
            answer,
            until,
            since,
            left_out,
        })
    }
}

/// Signed records for one computer. Without a readable content the crate deletes the line: nobody can send them any more.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RecordsText {
    computer: String,
    key: String,
    content: String,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct KeptRecords {
    computer: String,
    key: String,
    content: String,
}

impl RecordsText {
    pub(super) fn open(self, ids: &mut Ids) -> RecordsLine {
        let Self {
            computer,
            key,
            content,
        } = self;
        let content = readable::<KeptRecords>(&content)
            .filter(|kept| kept.computer == computer && kept.key == key)
            .map_or_else(String::new, |kept| kept.content);
        RecordsLine {
            computer: ids.intern(computer),
            key,
            content,
        }
    }
}

impl Ids {
    pub(super) fn say_records_line(&self, line: &RecordsLine) -> Value {
        let RecordsLine {
            computer,
            key,
            content,
        } = line;
        let computer = self.name(*computer);
        let content = sealable(KeptRecords {
            computer: computer.to_owned(),
            key: key.clone(),
            content: content.clone(),
        });
        json!({"computer": computer, "key": key, "content": content})
    }

    fn card_name(&self, card: &Card) -> CardName {
        let Card {
            computer,
            id,
            round,
        } = card;
        CardName {
            computer: self.name(*computer).to_owned(),
            id: id.clone(),
            round: *round,
        }
    }

    pub(super) fn say_vault_line(&self, line: &VaultLine) -> Value {
        let VaultLine {
            card,
            vault,
            key,
            content,
        } = line;
        let vault = self.name(*vault);
        let content = sealable(KeptVault {
            card: Object(self.card_name(card)),
            vault: vault.to_owned(),
            key: key.map(|key| key.0),
            content: content.clone(),
        });
        json!({"card": self.card(card), "vault": vault, "content": content})
    }

    pub(super) fn say_card_line(&self, line: &CardLine) -> Value {
        let CardLine {
            card,
            key,
            answer,
            until,
            since,
            left_out,
        } = line;
        let left_out = left_out
            .iter()
            .map(|NotGranted { request, code }| {
                Object(LeftOut {
                    request: request.clone(),
                    code: code.as_str().to_owned(),
                })
            })
            .collect();
        let content = sealable(KeptCard {
            card: Object(self.card_name(card)),
            key: key.map(|key| key.0),
            answer: answer.clone(),
            until: *until,
            since: *since,
            left_out,
        });
        json!({"card": self.card(card), "content": content})
    }
}
