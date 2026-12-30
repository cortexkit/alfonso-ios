use std::{
    collections::{BTreeMap, HashMap, HashSet},
    sync::Arc,
};

use package_words::{self as words, By, Fact, Line, catalog as drawn};
use phone_catalog as catalog;
use serde_json::{Value, json};

use crate::say::{Say, enums, members, object, structs};

use super::pages::{PageTap, Tap};

macro_rules! fields {
    ($($field:ident),* $(,)?) => {
        crate::say::object(&[$((stringify!($field), &$field)),*])
    };
}
pub(super) use fields;

structs! {
    By { name, certified }
    Fact { label, values }
}

enums! {
    Line {
        Self::Ours(words) => "ours" (words),
        Self::Own(text) => "own" (text),
        Self::Prose(prose) => "prose" (prose),
    }
}

#[derive(PartialEq, Eq)]
pub(super) struct List {
    pub page: Value,
    /// The numbers of the rows on the page of each category.
    pub shelves: BTreeMap<&'static str, Vec<u64>>,
}

/// More rows than one list has, so that a search and the way back find theirs again.
const KEPT_ROWS: usize = 3_000;

/// The rows as they're drawn, each with a number. The list names its rows by their numbers, and the app asks for those that it doesn't have yet.
/// So a letter in the search doesn't send some hundred rows again. A row that looks different gets another number.
#[derive(Default)]
pub(super) struct Rows {
    last: u64,
    numbers: HashMap<(u8, catalog::PackageId), (Arc<catalog::Row>, u64)>,
    says: HashMap<u64, Value>,
}

impl Rows {
    pub fn says(&self, number: u64) -> Option<&Value> {
        self.says.get(&number)
    }

    fn number(
        &mut self,
        one: &Arc<catalog::Row>,
        place: drawn::Place,
        lang: words::Language,
    ) -> u64 {
        let slot = (place as u8, one.id.clone());
        if let Some((from, number)) = self.numbers.get(&slot)
            && from == one
        {
            return *number;
        }
        let says = row(one, place, lang);
        if let Some((from, number)) = self.numbers.get_mut(&slot) {
            if self.says.get(number) == Some(&says) {
                *from = one.clone();
                return *number;
            }
            self.says.remove(number);
        }
        self.last += 1;
        self.says.insert(self.last, says);
        self.numbers.insert(slot, (one.clone(), self.last));
        self.last
    }

    /// Rows that nobody has seen for long go, but never one of the list that has just been made.
    fn forget_all_but(&mut self, shown: &HashSet<u64>) {
        if self.says.len() > KEPT_ROWS {
            self.says.retain(|number, _| shown.contains(number));
            self.numbers
                .retain(|_, (_, number)| shown.contains(number));
        }
    }
}

pub(super) fn list(
    list: &catalog::List,
    view: &catalog::View,
    app: &words::App<'_>,
    seen: Option<u64>,
    drawn_rows: &mut Rows,
) -> List {
    let drawn::PageSays {
        title,
        search,
        in_use,
        find,
        switch,
        empty,
        public,
        notes,
        try_again,
    } = drawn::page(list, view, app);
    let switch = switch.zip(list.switch.as_ref()).map(|(words, switch)| {
        let drawn::SwitchSays {
            title,
            status,
            scope,
            access,
        } = words;
        let on = switch.on;
        let can_tap = switch.tap.is_some();
        fields!(on, can_tap, seen, title, status, scope, access)
    });
    let notes: Vec<_> = notes
        .into_iter()
        .map(|one| {
            let drawn::NoteSays { words, is_checking } = one;
            fields!(words, is_checking)
        })
        .collect();
    let lang = app.language;
    let show_shelves = view.filter == catalog::Filter::Plugins && view.search.trim().is_empty();
    let rows: Vec<_> = if show_shelves {
        Vec::new()
    } else {
        list.rows
            .iter()
            .map(|one| drawn_rows.number(one, drawn::Place::List, lang))
            .collect()
    };
    let (in_use_rows, shelves, category_rows) = if show_shelves {
        plugin_groups(list, lang, drawn_rows)
    } else {
        (vec![], vec![], BTreeMap::new())
    };
    let numbers = rows.iter().chain(&in_use_rows);
    let shown = numbers.chain(category_rows.values().flatten());
    drawn_rows.forget_all_but(&shown.copied().collect());
    let (rows, in_use_rows) = (json!(rows), json!(in_use_rows));
    let top = if show_shelves { None } else { list.top };
    let is_reading = list.public.is_reading;
    let plugins_only = view.filter == catalog::Filter::Plugins;
    let filter = match view.filter {
        catalog::Filter::All => "all",
        catalog::Filter::Plugins => "plugins",
        catalog::Filter::Skills => "skills",
        catalog::Filter::Flows => "flows",
        catalog::Filter::Personas => "personas",
        catalog::Filter::MemoryPacks => "memory_packs",
        catalog::Filter::Abilities => "abilities",
    };
    let query = json!(view.search);
    let page = fields!(
        title,
        search,
        in_use,
        find,
        switch,
        empty,
        public,
        notes,
        try_again,
        rows,
        top,
        is_reading,
        plugins_only,
        filter,
        query,
        in_use_rows,
        shelves
    );
    List {
        page,
        shelves: category_rows,
    }
}

type PluginGroups = (Vec<u64>, Vec<Value>, BTreeMap<&'static str, Vec<u64>>);

fn plugin_groups(
    list: &catalog::List,
    lang: words::Language,
    drawn_rows: &mut Rows,
) -> PluginGroups {
    let in_use = list
        .rows
        .iter()
        .filter(|row| {
            // The wording for InUse treats a package as used only when somebody is known to use it.
            matches!(&row.used, catalog::Used::By { fonsos, projects, computers, .. }
            if *fonsos > 0 || *projects > 0 || !computers.is_empty())
        })
        .map(|one| drawn_rows.number(one, drawn::Place::InUse, lang))
        .collect();
    let mut category_rows = BTreeMap::new();
    let shelves = drawn::Category::ALL
        .into_iter()
        .filter_map(|category| {
            let group: Vec<_> = list
                .rows
                .iter()
                .filter(|one| drawn::Category::of(one) == category)
                .collect();
            if group.is_empty() {
                return None;
            }
            let code = category.code();
            let title = category.label(lang);
            let count = list.can_count_plugins.then_some(group.len());
            let examples = drawn::examples(group.iter().map(|one| one.as_ref()), lang);
            let rows = group
                .into_iter()
                .map(|one| drawn_rows.number(one, drawn::Place::Category, lang))
                .collect();
            category_rows.insert(code, rows);
            Some(fields!(code, title, count, examples))
        })
        .collect();
    (in_use, shelves, category_rows)
}

fn row(row: &catalog::Row, place: drawn::Place, lang: words::Language) -> Value {
    let drawn::RowSays {
        title,
        by,
        summary,
        detail,
        update,
    } = drawn::row(row, place, lang);
    let key = json!(row.id);
    let picture = json!(row.picture);
    fields!(key, picture, title, by, summary, detail, update)
}

pub(super) fn package(
    id: &catalog::PackageId,
    package: Option<&catalog::Package>,
    public: &catalog::Public,
    app: &words::App<'_>,
    tap: Option<PageTap<'_>>,
) -> Value {
    let key = json!(id);
    let Some(package) = package else {
        let words = drawn::missing(public, app.language);
        return object(&[("missing", &fields!(key, words))]);
    };
    let drawn::PackageSays {
        title,
        name,
        kind,
        by,
        version,
        summary,
        outside,
        public,
        facts,
        tools,
        button,
        on_computers,
        computers,
        users,
        turn_on,
        remove,
    } = drawn::package(package, app);
    let picture = json!(package.row.picture);
    let button = button_says(&button, tap.as_ref().and_then(PageTap::button));
    let computers: Vec<_> = package
        .computers
        .iter()
        .zip(computers)
        .map(|(one, words)| {
            let approval = tap.as_ref().and_then(|tap| tap.approval(&one.computer.key));
            computer(words, one, approval)
        })
        .collect();
    let users = users.map(|words| users_says(words, &package.users));
    let turn_on = turn_on.map(|(button, title)| fields!(button, title));
    object(&[(
        "page",
        &fields!(
            key,
            picture,
            title,
            name,
            kind,
            by,
            version,
            summary,
            outside,
            public,
            facts,
            tools,
            button,
            on_computers,
            computers,
            users,
            turn_on,
            remove
        ),
    )])
}

structs! {
    ToolsSays { title, facts, note }
}
use drawn::ToolsSays;

fn button_says(button: &drawn::ButtonSays, tap: Option<Tap<'_>>) -> Value {
    use drawn::ButtonSays::*;
    match button {
        Review(words) => json!({"review": {"words": words.say(), "tap": tap.say()}}),
        Checking(words) => json!({"checking": {"words": words.say()}}),
        Not(words) => json!({"not": {"words": words.say()}}),
        Nothing => json!({"nothing": {}}),
    }
}

fn computer(words: drawn::ComputerSays, one: &catalog::OnComputer, tap: Option<Tap<'_>>) -> Value {
    let drawn::ComputerSays {
        name,
        state,
        seen,
        trouble,
        review,
        chosen,
        versions,
        check,
    } = words;
    let key = json!(one.computer.key.as_str());
    let standing = standing(&one.state);
    let versions: Vec<_> = one
        .versions
        .iter()
        .zip(versions)
        .map(|(one, words)| version_says(words, one))
        .collect();
    let check: Vec<_> = check
        .into_iter()
        .map(|(words, whom)| fields!(words, whom))
        .collect();
    fields!(
        key, name, state, standing, seen, trouble, review, tap, chosen, versions, check
    )
}

fn version_says(words: drawn::VersionSays, one: &catalog::OneVersion) -> Value {
    let drawn::VersionSays {
        version,
        title,
        by,
        selection,
        state,
        update,
        came_by_itself,
        needed,
        memory,
        github,
        users,
    } = words;
    let needed = needed.map(|(words, packages)| fields!(words, packages));
    let users = users.map(|words| users_says(words, &one.users));
    let standing = standing(&one.state);
    fields!(
        version,
        title,
        by,
        selection,
        state,
        standing,
        update,
        came_by_itself,
        needed,
        memory,
        github,
        users
    )
}

fn standing(state: &catalog::State) -> &'static str {
    match state {
        catalog::State::Ready { is_going: _ } => "ready",
        catalog::State::NeedsApproval => "needs_approval",
        catalog::State::NotReady { waits_for: _ } => "not_ready",
        catalog::State::NotAvailable => "not_available",
        catalog::State::NotInstalled => "not_installed",
        catalog::State::Unknown => "unknown",
        catalog::State::Offline => "offline",
    }
}

fn users_says(words: drawn::UsersSays, users: &catalog::Users) -> Value {
    let drawn::UsersSays {
        title,
        fonsos,
        projects,
        computers,
        show_all,
    } = words;
    let fonsos: Vec<_> = users
        .fonsos
        .iter()
        .zip(fonsos)
        .map(|(one, name)| {
            let id = json!(one.id.as_str());
            fields!(id, name)
        })
        .collect();
    fields!(title, fonsos, projects, computers, show_all)
}
