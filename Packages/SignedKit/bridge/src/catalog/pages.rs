use std::collections::BTreeMap;

use package_words::App;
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

use super::{text::TextSlot, turn::Turn, views, wire::Command};

pub(super) struct Pages {
    pub list: Value,
    sheet: Option<install::Page>,
    pub switch: Option<(u64, catalog::SwitchId)>,
    packages: BTreeMap<catalog::PackageId, Open>,
    pub text_slot: TextSlot,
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
    pub fn new(list: Value) -> Self {
        Self {
            list,
            sheet: None,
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
        };
        asked.cloned().map(Some).ok_or(BadRequest("command"))
    }

    pub fn refresh(
        &mut self,
        catalog: &catalog::Catalog,
        install: &install::Install,
        view: &catalog::View,
        app: &App<'_>,
        numbers: &mut Numbers,
        turn: &mut Turn,
    ) {
        let list = catalog.list();
        numbers.current(
            &mut self.switch,
            list.switch.as_ref().and_then(|switch| switch.tap),
        );
        let drawn = views::list(&list, view, app, self.switch.map(|(seen, _)| seen));
        if drawn != self.list {
            self.list = drawn;
            turn.changed.push("list");
        }
        let sheet = install.page();
        let text_changed = self
            .text_slot
            .refresh(sheet.as_ref().and_then(|page| page.text.as_ref()), app);
        if sheet != self.sheet {
            self.sheet = sheet;
            turn.changed.push("sheet");
        }
        if text_changed {
            turn.changed.push("text");
        }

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

    #[cfg(test)]
    pub fn version(&self, key: &catalog::PackageId) -> Option<u64> {
        self.packages.get(key).map(|page| page.version)
    }
}
