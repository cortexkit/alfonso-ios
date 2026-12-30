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

pub(super) fn list(
    list: &catalog::List,
    view: &catalog::View,
    app: &words::App<'_>,
    seen: Option<u64>,
) -> Value {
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
    let rows: Vec<_> = list
        .rows
        .iter()
        .map(|one| row(one, drawn::Place::List, lang))
        .collect();
    let (in_use_rows, shelves) = if view.filter == catalog::Filter::Plugins {
        plugin_groups(list, lang)
    } else {
        (vec![], vec![])
    };
    let top = list.top;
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
    fields!(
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
    )
}

fn plugin_groups(list: &catalog::List, lang: words::Language) -> (Vec<Value>, Vec<Value>) {
    let in_use = list
        .rows
        .iter()
        .filter(|row| {
            // The wording for InUse treats a package as used only when somebody is known to use it.
            matches!(&row.used, catalog::Used::By { fonsos, projects, computers, .. }
            if *fonsos > 0 || *projects > 0 || !computers.is_empty())
        })
        .map(|one| row(one, drawn::Place::InUse, lang))
        .collect();
    let shelves = drawn::Category::ALL
        .into_iter()
        .filter_map(|category| {
            let group: Vec<_> = list
                .rows
                .iter()
                .map(AsRef::as_ref)
                .filter(|one| drawn::Category::of(one) == category)
                .collect();
            if group.is_empty() {
                return None;
            }
            let code = category.code();
            let title = category.label(lang);
            let count = list.can_count_plugins.then_some(group.len());
            let examples = drawn::examples(group.iter().copied(), lang);
            let rows: Vec<_> = group
                .into_iter()
                .map(|one| row(one, drawn::Place::Category, lang))
                .collect();
            Some(fields!(code, title, count, examples, rows))
        })
        .collect();
    (in_use, shelves)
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
        key, name, state, seen, trouble, review, tap, chosen, versions, check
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
    fields!(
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
        users
    )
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
