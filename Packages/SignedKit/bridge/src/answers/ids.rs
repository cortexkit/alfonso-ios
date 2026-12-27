use std::collections::BTreeMap;

use signed_answers::ComputerId;

/// The crate orders work by these numbers. Keep both directions, including after an unpair, so a number
/// always means the same computer. Only names are written to storage or sent to Swift.
#[derive(Default)]
pub(super) struct Ids {
    by_name: BTreeMap<String, ComputerId>,
    by_id: Vec<String>,
}

impl Ids {
    pub(super) fn intern(&mut self, name: String) -> ComputerId {
        *self.by_name.entry(name).or_insert_with_key(|name| {
            let Ok(id) = u32::try_from(self.by_id.len()) else {
                panic!("too many computer ids");
            };
            self.by_id.push(name.clone());
            ComputerId(id)
        })
    }

    pub(super) fn name(&self, id: ComputerId) -> &str {
        let Some(name) = self.by_id.get(id.0 as usize) else {
            panic!("unknown computer id");
        };
        name
    }
}
