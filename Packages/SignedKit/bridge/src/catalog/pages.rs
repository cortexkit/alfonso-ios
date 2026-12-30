use std::collections::BTreeMap;

use phone_catalog as catalog;
use phone_install::{
    self as install,
    catalog::{approvals_of, review_of},
};
use serde_json::{Value, json};

use crate::{
    rules_handle::{BadRequest, Numbers},
    say::Say,
};

use super::{review, text::TextSlot, turn::Turn, views, wire::Command};

pub(super) struct Pages {
    pub list: views::List,
    pub rows: views::Rows,
    sheet: Option<Value>,
    sheet_clock: Option<i64>,
    review: Option<Value>,
    needs: Option<Value>,
    under_way: BTreeMap<catalog::PackageId, Requests>,
    pub switch: Option<(u64, catalog::SwitchId)>,
    packages: BTreeMap<catalog::PackageId, Open>,
    pub text_slot: TextSlot,
}

struct Requests {
    version: u64,
    commands: Vec<install::Asked>,
    rows: Vec<Value>,
}

#[derive(Default)]
struct Open {
    visits: usize,
    drawn: Option<Value>,
    version: u64,
    commands: Commands,
}

#[derive(Default, PartialEq, Eq)]
struct Commands {
    button: Option<install::Asked>,
    approvals: Vec<(catalog::ComputerKey, install::Asked)>,
}

pub(super) struct PageTap<'a> {
    version: u64,
    commands: &'a Commands,
}

pub(super) struct Tap<'a> {
    version: u64,
    computer: Option<&'a str>,
}

impl PageTap<'_> {
    pub fn button(&self) -> Option<Tap<'_>> {
        self.commands.button.as_ref().map(|_| Tap {
            version: self.version,
            computer: None,
        })
    }

    pub fn approval<'a>(&self, key: &'a catalog::ComputerKey) -> Option<Tap<'a>> {
        self.commands
            .approvals
            .iter()
            .any(|(computer, _)| computer == key)
            .then(|| Tap {
                version: self.version,
                computer: Some(key.as_str()),
            })
    }
}

impl Say for Tap<'_> {
    fn say(&self) -> Value {
        let command = match self.computer {
            None => json!({"button": {}}),
            Some(computer) => json!({"approval": {"computer": computer}}),
        };
        json!({"version": self.version, "command": command})
    }
}

impl Pages {
    pub fn new(list: views::List, rows: views::Rows) -> Self {
        Self {
            list,
            rows,
            sheet: None,
            sheet_clock: None,
            review: None,
            needs: None,
            under_way: BTreeMap::new(),
            switch: None,
            packages: BTreeMap::new(),
            text_slot: TextSlot::default(),
        }
    }

    pub fn package(&self, key: &catalog::PackageId) -> Option<&Value> {
        self.packages.get(key)?.drawn.as_ref()
    }

    pub fn text(&self, id: u64, offset: usize) -> Option<Value> {
        self.text_slot.read(id, offset)
    }

    pub fn sheet(&self, now: i64) -> Option<Value> {
        let mut sheet = self.sheet.clone()?;
        let before_ready = sheet["yes_ready_at"].as_i64().is_some_and(|at| now < at);
        let expired = sheet["ends_at"].as_i64().is_some_and(|at| now >= at);
        if before_ready || expired {
            sheet["can_say_yes"] = false.into();
        }
        Some(sheet)
    }

    pub fn review(&self) -> Option<&Value> {
        self.review.as_ref()
    }

    pub fn needs(&self, now: i64) -> Option<&Value> {
        self.needs
            .as_ref()
            .filter(|needs| needs["ends_at"].as_i64().is_none_or(|at| now < at))
    }

    pub fn wake_for_sheet(&mut self, now: i64, turn: &mut Turn) -> Option<i64> {
        let last = self.sheet_clock.unwrap_or(now);
        let now = now.max(last);
        self.sheet_clock = Some(now);
        let sheet = self
            .sheet
            .as_ref()
            .filter(|sheet| sheet["is_reviewing"] == true)?;
        // A button can become usable even if no computer has sent another answer.
        let deadlines = [sheet["ready_at"].as_i64(), sheet["yes_ready_at"].as_i64()];
        if deadlines
            .into_iter()
            .flatten()
            .any(|at| last < at && at <= now)
            && !turn.changed.contains(&"sheet")
        {
            turn.changed.push("sheet");
        }
        deadlines.into_iter().flatten().filter(|at| *at > now).min()
    }

    pub fn under_way(&self, key: &catalog::PackageId) -> &[Value] {
        self.under_way
            .get(key)
            .map_or(&[], |requests| &requests.rows)
    }

    pub fn opens(&mut self, key: catalog::PackageId) {
        self.packages.entry(key).or_default().visits += 1;
    }

    pub fn closes(&mut self, key: &catalog::PackageId) {
        if let Some(page) = self.packages.get_mut(key) {
            page.visits -= 1;
            if page.visits == 0 {
                self.packages.remove(key);
            }
        }
    }

    pub fn tapped(
        &self,
        key: &catalog::PackageId,
        version: u64,
        command: Command,
        turn: &mut Turn,
    ) -> Result<Option<install::Asked>, BadRequest> {
        if let Command::UnderWay { computer, change } = command {
            let Some(requests) = self
                .under_way
                .get(key)
                .filter(|requests| requests.version == version)
            else {
                turn.package_changed(key);
                return Ok(None);
            };
            return requests
                .commands
                .iter()
                .find(|asked| {
                    asked.computer == computer && super::wire::Change::from(&asked.what) == change
                })
                .cloned()
                .map(Some)
                .ok_or(BadRequest("command"));
        }
        let page = self.packages.get(key).ok_or(BadRequest("key"))?;
        if page.version != version {
            turn.package_changed(key);
            return Ok(None);
        }
        let asked = match command {
            Command::Button {} => page.commands.button.as_ref(),
            Command::Approval { computer } => page
                .commands
                .approvals
                .iter()
                .find_map(|(key, asked)| (key.as_str() == computer).then_some(asked)),
            Command::UnderWay { .. } => return Err(BadRequest("command")),
        };
        asked.cloned().map(Some).ok_or(BadRequest("command"))
    }

    pub fn refresh(
        &mut self,
        catalog: &catalog::Catalog,
        install: &install::Install,
        view: &catalog::View,
        around: &package_words::install::Around<'_>,
        numbers: &mut Numbers,
        turn: &mut Turn,
    ) {
        let app = around.app;
        let list = catalog.list();
        numbers.current(
            &mut self.switch,
            list.switch.as_ref().and_then(|switch| switch.tap),
        );
        let seen = self.switch.map(|(seen, _)| seen);
        let drawn = views::list(&list, view, app, seen, &mut self.rows);
        if drawn != self.list {
            self.list = drawn;
            turn.changed.push("list");
        }
        self.refresh_review(catalog, install, around, numbers, turn);

        for (key, page) in &mut self.packages {
            let package = catalog.package(key);
            let commands = package
                .as_ref()
                .map(|package| Commands {
                    button: review_of(package),
                    approvals: approvals_of(package),
                })
                .unwrap_or_default();
            // A change elsewhere on the page is worth drawing but does not invalidate a tap.
            if page.drawn.is_none() || page.commands != commands {
                page.version = numbers.next();
                page.commands = commands;
            }
            let tap = PageTap {
                version: page.version,
                commands: &page.commands,
            };
            let drawn = views::package(key, package.as_ref(), &list.public, app, Some(tap));
            if page.drawn.as_ref() != Some(&drawn) {
                page.drawn = Some(drawn);
                turn.package_changed(key);
            }
        }
    }

    fn refresh_review(
        &mut self,
        catalog: &catalog::Catalog,
        install: &install::Install,
        fallback: &package_words::install::Around<'_>,
        numbers: &mut Numbers,
        turn: &mut Turn,
    ) {
        let page = install.page();
        let runs: Vec<_> = install.under_way().collect();
        // A catalog package describes every paired computer with the mark that distinguishes its name.
        let package = page
            .iter()
            .map(|one| &one.asked)
            .chain(runs.iter().map(|one| &one.asked))
            .find_map(|asked| catalog.package(&review::key(asked)));
        let app = fallback.app;
        let from_catalog = |id: &str| {
            package
                .as_ref()?
                .computers
                .iter()
                .find(|one| one.computer.key.as_str() == id)
                .map(|one| one.computer.clone())
        };
        let known = |id: &str| from_catalog(id).or_else(|| (fallback.computer)(id));
        let around = package_words::install::Around {
            app,
            computer: &known,
        };
        let sheet = page.as_ref().map(|page| review::sheet(page, &around));
        let review = page.as_ref().and_then(|page| review::review(page, &around));
        let needs = page.as_ref().and_then(review::needs);
        if sheet != self.sheet {
            self.sheet = sheet;
            turn.changed.push("sheet");
        }
        if review != self.review || needs != self.needs {
            self.review = review;
            self.needs = needs;
            turn.changed.push("review");
        }
        if self
            .text_slot
            .refresh(page.as_ref().and_then(|page| page.text.as_ref()), app)
        {
            turn.changed.push("text");
        }

        let mut by_package = BTreeMap::<_, Vec<_>>::new();
        for run in &runs {
            by_package
                .entry(review::key(&run.asked))
                .or_default()
                .push(run);
        }
        let under_way = by_package
            .into_iter()
            .map(|(key, runs)| {
                let commands: Vec<_> = runs.iter().map(|run| run.asked.clone()).collect();
                let previous = self.under_way.get(&key);
                let version = previous
                    .filter(|one| one.commands == commands)
                    .map_or_else(|| numbers.next(), |one| one.version);
                let rows: Vec<_> = runs
                    .iter()
                    .map(|run| {
                        let id = &run.asked.computer;
                        let named = known(id);
                        let computer = install::Computer {
                            id: id.clone(),
                            name: named
                                .as_ref()
                                .map_or_else(String::new, |one| one.name.to_string()),
                            shares_its_name: named.is_some_and(|one| one.mark.is_some()),
                        };
                        review::under_way(run, &computer, version, &around)
                    })
                    .collect();
                if previous.is_none_or(|one| one.rows != rows) {
                    turn.package_changed(&key);
                }
                (
                    key,
                    Requests {
                        version,
                        commands,
                        rows,
                    },
                )
            })
            .collect::<BTreeMap<_, _>>();
        for key in self.under_way.keys() {
            if !under_way.contains_key(key) {
                turn.package_changed(key);
            }
        }
        self.under_way = under_way;
    }

    #[cfg(test)]
    pub fn version(&self, key: &catalog::PackageId) -> Option<u64> {
        self.packages.get(key).map(|page| page.version)
    }
}
