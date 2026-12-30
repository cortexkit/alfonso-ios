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
mod review;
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
    signing: Option<(u64, install::SignId)>,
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
        let mut rows = views::Rows::default();
        let list = views::list(&catalog.list(), &view, &app.words(), None, &mut rows);
        let pages = Pages::new(list, rows);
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
            signing: None,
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
        let turn = live.finish(turn, start.now);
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
                    self.replace_sheet(install::Event::Open(asked), now, &mut turn);
                }
            }
            Event::CloseSheet {} => {
                self.replace_sheet(install::Event::Close, now, &mut turn);
            }
            Event::Yes {
                version,
                choices,
                review,
                digest,
                key,
            } => self.installs(
                install::Event::Yes(install::Yes {
                    version: install::Version(version),
                    choices: install::ChoicesVersion(choices),
                    review,
                    digest,
                    key,
                }),
                now,
                &mut turn,
            ),
            Event::Choose {
                version,
                list,
                choice,
                on,
            } => self.installs(
                install::Event::Choose {
                    version: install::Version(version),
                    list,
                    choice,
                    on,
                },
                now,
                &mut turn,
            ),
            Event::TickAccess {
                version,
                package,
                on,
            } => self.installs(
                install::Event::TickAccess {
                    version: install::Version(version),
                    package,
                    on,
                },
                now,
                &mut turn,
            ),
            Event::RowsWereRead { id } => self.installs(
                install::Event::RowsWereRead(install::RowsId(id)),
                now,
                &mut turn,
            ),
            Event::ReadTicksAgain {} => {
                self.installs(install::Event::ReadTicksAgain, now, &mut turn)
            }
            Event::CheckAgain {} => self.installs(install::Event::CheckAgain, now, &mut turn),
            Event::OpenSource { version, package } => self.installs(
                install::Event::OpenSource {
                    version: install::Version(version),
                    package,
                },
                now,
                &mut turn,
            ),
            Event::OpenFiles { version, package } => self.installs(
                install::Event::OpenFiles {
                    version: install::Version(version),
                    package,
                },
                now,
                &mut turn,
            ),
            Event::ReadAgain {} => self.installs(install::Event::ReadAgain, now, &mut turn),
            Event::CloseText {} => self.installs(install::Event::CloseText, now, &mut turn),
            Event::Signing {
                computer,
                place,
                signing,
            } => {
                self.paired(computer.clone())?;
                self.installs(
                    install::Event::Signing {
                        computer,
                        place: Box::new(place),
                        signing,
                    },
                    now,
                    &mut turn,
                );
            }
            Event::Signed { id, end } => {
                if let Some((_, sign)) = self.signing.filter(|(active, _)| *active == id) {
                    self.signing = None;
                    self.installs(install::Event::Signed(sign, end), now, &mut turn);
                }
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
        Ok(self.finish(turn, now))
    }

    fn finish(&mut self, mut turn: Turn, now: wire::Now) -> Value {
        let names = |id: &str| self.fonsos.get(id).map(ToString::to_string);
        let app = package_words::App {
            fonso: &names,
            ..self.app.words()
        };
        let computer = |id: &str| {
            let known = self.computers.iter().find(|one| one.key.as_str() == id)?;
            let name = known.name.trim().to_lowercase();
            let same = self
                .computers
                .iter()
                .any(|one| one.key != known.key && one.name.trim().to_lowercase() == name);
            Some(Arc::new(catalog::ComputerName {
                key: known.key.clone(),
                name: known.name.clone(),
                mark: same.then(|| id.chars().take(4).collect::<String>().into()),
            }))
        };
        let around = package_words::install::Around {
            app: &app,
            computer: &computer,
        };
        self.pages.refresh(
            &self.catalog,
            &self.install,
            &self.view,
            &around,
            &mut self.numbers,
            &mut turn,
        );
        turn.wake_at = self
            .catalog
            .wake_at()
            .into_iter()
            .chain(self.install.wake_at())
            .chain(self.pages.wake_for_sheet(now.steady, &mut turn))
            .min();
        turn.signing = self.signing.map(|(id, _)| id);
        turn.say()
    }

    fn to_store(&self, question: wire::StoreQuestion) -> Result<Value, BadRequest> {
        let what = kept_named(&question.name).ok_or(BadRequest("name"))?;
        Ok(json!({"bytes": self.catalog.to_keep(&what).map(|bytes| Bytes(bytes).say())}))
    }

    fn ask(&self, question: wire::Question) -> Value {
        let app = self.app.words();
        match question {
            wire::Question::List { now: _now } => self.pages.list.page.clone(),
            wire::Question::Shelf { code, now: _now } => {
                json!({"rows": self.pages.list.shelves.get(code.as_str())})
            }
            wire::Question::Rows { numbers } => {
                let rows: Vec<_> = numbers
                    .iter()
                    .map(|number| self.pages.rows.says(*number))
                    .collect();
                json!({"rows": rows})
            }
            wire::Question::Sheet { now } => json!({"sheet": self.pages.sheet(now.steady)}),
            wire::Question::Review { now: _now } => json!({"review": self.pages.review()}),
            wire::Question::Needs { now } => json!({"needs": self.pages.needs(now.steady)}),
            wire::Question::UnderWay { key } => {
                json!({"requests": self.pages.under_way(&key.into())})
            }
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
