use std::collections::HashMap;

use restore_words::{CauseStep, CauseWords, NoticeWords};
use sentences::Language;
use serde::Deserialize;
use serde_json::Value;

use super::{BadRequest, Numbers};
use crate::{
    causes::NamesSay,
    say::{Say, members, object, structs},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Start {
    pub(crate) languages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Words {
    pub(crate) computer: String,
    pub(crate) languages: Option<Vec<String>>,
    pub(crate) names: NamesSay,
}

impl Words {
    pub(crate) fn language(&self, fallback: &[String]) -> Language {
        Language::choose(self.languages.as_deref().unwrap_or(fallback))
    }
}

structs! {
    CauseStep { step, about }
    CauseWords { text, advice, step }
    NoticeWords { text, causes }
}

/// A shown key is the crate's whole value, not just its visible ids. Never reuse its number for a different key.
pub(crate) fn shown<Key: Clone + Eq>(
    pool: &mut Vec<(u64, Key)>,
    numbers: &mut Numbers,
    key: &Key,
) -> u64 {
    if let Some((number, _)) = pool.iter().find(|(_, old)| old == key) {
        return *number;
    }
    let number = numbers.next();
    pool.push((number, key.clone()));
    number
}

pub(crate) fn pressed<Key: Clone>(pool: &[(u64, Key)], number: u64) -> Result<Key, BadRequest> {
    pool.iter()
        .find(|(id, _)| *id == number)
        .map(|(_, key)| key.clone())
        .ok_or(BadRequest("key"))
}

/// Keep enough identity to distinguish a duplicate completion from a number that was never issued.
pub(crate) struct Calls<Kind>(HashMap<u64, (Kind, Option<u64>)>);

impl<Kind: Copy + Eq> Calls<Kind> {
    pub(crate) fn new() -> Self {
        Self(HashMap::new())
    }

    pub(crate) fn issued(&mut self, numbers: &mut Numbers, kind: Kind, id: u64) -> u64 {
        let number = numbers.next();
        self.0.insert(number, (kind, Some(id)));
        number
    }

    pub(crate) fn pending(&self, number: u64, kind: Kind) -> Result<Option<u64>, BadRequest> {
        self.0
            .get(&number)
            .filter(|(one, _)| *one == kind)
            .map(|(_, id)| *id)
            .ok_or(BadRequest("number"))
    }

    pub(crate) fn finish(&mut self, number: u64, kind: Kind) -> Result<Option<u64>, BadRequest> {
        let (_, id) = self
            .0
            .get_mut(&number)
            .filter(|(one, _)| *one == kind)
            .ok_or(BadRequest("number"))?;
        Ok(id.take())
    }
}
