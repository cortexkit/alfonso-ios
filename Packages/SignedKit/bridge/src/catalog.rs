//! C interface to the shared catalog and installation rules. An event yields all of its work in one turn.
//! Questions and list storage are read separately without advancing either machine.

use std::{
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};

use phone_catalog as catalog;
use phone_install as install;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    rules_handle::{BadRequest, Numbers, page_handle},
    say::Say,
};

mod pages;
mod text;
mod turn;
mod views;
mod wire;

#[cfg(test)]
mod tests;

use pages::Pages;
use turn::{Turn, Work};
use wire::Event;

struct Live {
    catalog: catalog::Catalog,
    install: install::Install,
    computers: Vec<catalog::Computer>,
    sessions: BTreeSet<catalog::ComputerKey>,
    work: BTreeMap<u64, Work>,
    unseal: BTreeSet<String>,
    keeping: BTreeSet<String>,
    numbers: Numbers,
    pages: Pages,
    app: wire::App,
    view: catalog::View,
    fonsos: BTreeMap<Arc<str>, Arc<str>>,
}

impl Live {
    fn new(start: wire::Start) -> (Self, Value) {
        let records = start
            .records
            .into_iter()
            .map(|one| (one.key, one.record))
            .collect();
        let (install, actions) = install::Install::start(records, start.now.into());
        let catalog = catalog::Catalog::new();
        let view = catalog::View::default();
        let app = start.app;
        let pages = Pages::new(views::list(&catalog.list(), &view, &app.words(), None));
        let mut live = Self {
            catalog,
            install,
            pages,
            app,
            view,
            fonsos: BTreeMap::new(),
            computers: Vec::new(),
            sessions: BTreeSet::new(),
            work: BTreeMap::new(),
            unseal: BTreeSet::new(),
            keeping: BTreeSet::new(),
            numbers: Numbers::default(),
        };
        let mut turn = Turn::default();
        live.install_actions(actions, start.now, &mut turn);
        live.pair(start.computers, start.now, &mut turn);
        for list in start.lists {
            if let Some(what) = kept_named(&list.name) {
                live.catalog.restore(&what, &list.bytes.0);
            }
        }
        let turn = live.finish(turn);
        (live, turn)
    }

    fn handle(&mut self, request: wire::Request) -> Result<Value, BadRequest> {
        let wire::Request { event, now } = request;
        let mut turn = Turn::default();
        match event {
            Event::Computers { computers } => self.pair(computers, now, &mut turn),
            Event::Names { fonsos, projects } => {
                self.fonsos = fonsos
                    .iter()
                    .map(|one| (one.id.clone(), one.name.clone()))
                    .collect();
                self.tells(
                    catalog::Event::Names(catalog::Names {
                        fonsos: fonsos
                            .into_iter()
                            .map(|one| (one.id.as_ref().into(), one.name))
                            .collect(),
                        projects: projects.into_iter().map(|one| (one.id, one.name)).collect(),
                    }),
                    now,
                    &mut turn,
                );
            }
            Event::SessionUp { computer } => {
                let key = self.paired(computer)?;
                if self.sessions.contains(&key) {
                    self.session_down(&key, now, &mut turn);
                }
                self.sessions.insert(key.clone());
                self.tells(catalog::Event::SessionUp(key.clone()), now, &mut turn);
                self.installs(
                    install::Event::Connected(key.as_str().to_owned(), true),
                    now,
                    &mut turn,
                );
            }
            Event::SessionDown { computer } => {
                let key = self.paired(computer)?;
                self.session_down(&key, now, &mut turn);
            }
            Event::Offers {
                computer,
                review,
                switch,
            } => {
                let key = self.paired(computer)?;
                if !self.sessions.contains(&key) {
                    return Err(BadRequest("computer"));
                }
                self.tells(
                    catalog::Event::Offers(key, catalog::Offers { review, switch }),
                    now,
                    &mut turn,
                );
            }
            Event::Opens {} => self.tells(catalog::Event::Opens, now, &mut turn),
            Event::Closes {} => {
                self.tells(catalog::Event::Closes, now, &mut turn);
                self.work
                    .retain(|_, work| !matches!(work, Work::Switch { late: true, .. }));
            }
            Event::TryAgain {} => self.tells(catalog::Event::TryAgain, now, &mut turn),
            Event::Looks {
                filter,
                search,
                top,
            } => {
                self.view = catalog::View {
                    filter: filter.into(),
                    search,
                    top: top.map(Into::into),
                };
                self.tells(catalog::Event::Looks(self.view.clone()), now, &mut turn);
            }
            Event::MustRead { computer } => {
                let key = self.paired(computer)?;
                self.tells(catalog::Event::MustRead(key), now, &mut turn);
            }
            Event::Restore { name, bytes } => {
                let what = kept_named(&name).ok_or(BadRequest("name"))?;
                if let catalog::Kept::Computer(key) = &what {
                    self.paired(key.as_str().to_owned())?;
                }
                self.catalog.restore(&what, &bytes.0);
            }
            Event::Fetched { id, end } => {
                let Some(Work::Fetch(fetch)) = self.work.get(&id) else {
                    return Err(BadRequest("id"));
                };
                let fetch = *fetch;
                let end = match end {
                    wire::FetchEnd::Answer { status, body } => {
                        catalog::Fetched::Answer(status, catalog::Body(body.0))
                    }
                    wire::FetchEnd::NoAnswer {} => catalog::Fetched::NoAnswer,
                };
                self.work.remove(&id);
                self.tells(catalog::Event::Fetched(fetch, end), now, &mut turn);
            }
            Event::Heard {
                id,
                end,
                asked,
                clock_ahead,
            } => {
                self.heard(id, end, install::Age { asked, clock_ahead }, now, &mut turn)?;
            }
            Event::Noticed { id, body } => {
                let Some(Work::Watch(watch, _)) = self.work.get(&id) else {
                    return Err(BadRequest("id"));
                };
                self.tells(
                    catalog::Event::Noticed(*watch, catalog::Body(body.0)),
                    now,
                    &mut turn,
                );
            }
            Event::WatchEnded { id } => {
                let Some(Work::Watch(watch, _)) = self.work.get(&id) else {
                    return Err(BadRequest("id"));
                };
                let watch = *watch;
                self.work.remove(&id);
                self.tells(catalog::Event::WatchEnded(watch), now, &mut turn);
            }
            Event::TapSwitch {
                seen,
                on,
                request_key,
            } => {
                let Some((number, tap)) = self.pages.switch else {
                    return Err(BadRequest("seen"));
                };
                if number != seen {
                    return Err(BadRequest("seen"));
                }
                let orders = self
                    .catalog
                    .handle(catalog::Event::TapSwitch { seen: tap, on }, now.into());
                self.catalog_orders(orders, Some(&request_key), &mut turn);
            }
            Event::Ended { id, end } => self.ended(id, end, now, &mut turn)?,
            Event::PackageOpens { key } => self.pages.opens(key.into()),
            Event::PackageCloses { key } => self.pages.closes(&key.into()),
            Event::Open {
                key,
                version,
                command,
            } => {
                let key = key.into();
                if let Some(asked) = self.pages.tapped(&key, version, command, &mut turn)? {
                    self.forget_sheet_questions(&mut turn);
                    self.installs(install::Event::Open(asked), now, &mut turn);
                }
            }
            Event::CloseSheet {} => {
                self.forget_sheet_questions(&mut turn);
                self.installs(install::Event::Close, now, &mut turn);
            }
            Event::Found { key, bytes } => {
                let text = bytes
                    .map(|bytes| String::from_utf8(bytes.0).map(install::RecordText))
                    .transpose()
                    .map_err(|_| BadRequest("bytes"))?;
                if !self.unseal.remove(&key) {
                    return Err(BadRequest("key"));
                }
                self.installs(install::Event::FoundSigned(key, text), now, &mut turn);
            }
            Event::Kept { key } => self.record_end(key, true, now, &mut turn)?,
            Event::NotKept { key } => self.record_end(key, false, now, &mut turn)?,
            Event::Tick {} => {
                self.tells(catalog::Event::Tick, now, &mut turn);
                self.installs(install::Event::Tick, now, &mut turn);
            }
        }
        Ok(self.finish(turn))
    }

    fn finish(&mut self, mut turn: Turn) -> Value {
        let names = |id: &str| self.fonsos.get(id).map(ToString::to_string);
        let app = package_words::App {
            fonso: &names,
            ..self.app.words()
        };
        self.pages.refresh(
            &self.catalog,
            &self.install,
            &self.view,
            &app,
            &mut self.numbers,
            &mut turn,
        );
        turn.wake_at = self
            .catalog
            .wake_at()
            .into_iter()
            .chain(self.install.wake_at())
            .min();
        turn.say()
    }

    fn to_store(&self, question: wire::StoreQuestion) -> Result<Value, BadRequest> {
        let what = kept_named(&question.name).ok_or(BadRequest("name"))?;
        Ok(json!({"bytes": self.catalog.to_keep(&what).map(|bytes| Bytes(bytes).say())}))
    }

    fn ask(&self, question: wire::Question) -> Value {
        let app = self.app.words();
        match question {
            wire::Question::List { now: _now } => self.pages.list.clone(),
            wire::Question::Package { key, now: _now } => {
                let key = key.into();
                self.pages.package(&key).cloned().unwrap_or_else(|| {
                    views::package(
                        &key,
                        self.catalog.package(&key).as_ref(),
                        &self.catalog.list().public,
                        &app,
                        None,
                    )
                })
            }
            wire::Question::Text { id, offset } => json!({"text": self.pages.text(id, offset)}),
        }
    }

    fn paired(&self, computer: String) -> Result<catalog::ComputerKey, BadRequest> {
        let key = computer.into();
        self.computers
            .iter()
            .any(|one| one.key == key)
            .then_some(key)
            .ok_or(BadRequest("computer"))
    }
}

fn kept_named(name: &str) -> Option<catalog::Kept> {
    if name == "public" {
        return Some(catalog::Kept::Public);
    }
    Some(catalog::Kept::Computer(
        name.strip_prefix("computer-")?.into(),
    ))
}

fn kept_name(what: &catalog::Kept) -> String {
    match what {
        catalog::Kept::Public => "public".to_owned(),
        catalog::Kept::Computer(key) => format!("computer-{}", key.as_str()),
    }
}

page_handle!(
    RulesCatalog,
    rules_catalog_new,
    rules_catalog_handle,
    rules_catalog_ask,
    rules_catalog_free
);

/// Reads a catalog cache entry without advancing the rules.
///
/// # Safety
/// The pointers follow the same contract as [`rules_catalog_ask`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_catalog_to_store(
    rules: *mut RulesCatalog,
    request: *const u8,
    len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises the pointers for this call.
    unsafe {
        with_request(rules, request, len, reply, |live, request| {
            live.to_store(request)
        })
    };
}
