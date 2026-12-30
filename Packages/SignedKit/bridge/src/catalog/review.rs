use package_words::install as words;
use phone_catalog as catalog;
use phone_install as install;
use serde_json::{Value, json};

use crate::say::{Say, members, object, structs};

use super::{views::fields, wire::Change};

use words::{
    ChangeSays, FlowSays, NotCheckedSays, OutsideSays, PluginSays, RightSays, ScopeSays,
    ScopesSays, SectionSays, ServiceSays, SignInsSays, YesSays,
};

structs! {
    YesSays { button, is_verifying, why_not, scroll, asks_once_more }
    RightSays { words, exact }
    NotCheckedSays { title, lines }
    OutsideSays { words, packages }
    FlowSays { purpose, warnings, can_read, can_change, more, changes, access, news, details, account, source }
    ChangeSays { title, name, mark, before, after, also }
    PluginSays { warnings, service, no_service, sign_ins, scopes, changes, keeps_access }
    ServiceSays { title, name, address, tools, tools_note }
    ScopesSays { title, rows, note }
    ScopeSays { title, scope, mark }
    SectionSays { title, packages, text }
    SignInsSays { title, rows, note }
}

pub(super) fn sheet(page: &install::Page, around: &words::Around<'_>) -> Value {
    let words::PageSays {
        title,
        package,
        name,
        state,
        is_busy,
        about,
        computers,
        news,
        changed,
        access,
        only_here,
        ticks,
        yes,
        end,
        check_again,
        close,
    } = words::page(page, around);
    let version = page.version.0;
    let choices = page.choices.0;
    let review_id = page.review.as_ref().map(|one| &one.id).cloned();
    let review_digest = page.review.as_ref().map(|one| &one.digest).cloned();
    let computer = page.computer.id.clone();
    let key = json!(key(&page.asked));
    let change = json!(Change::from(&page.asked.what));
    let changed = changed.map(|one| {
        let words::ChangedSays {
            words,
            title,
            packages,
        } = one;
        fields!(words, title, packages)
    });
    let access: Vec<_> = access
        .into_iter()
        .zip(&page.access)
        .map(|(one, raw)| {
            let words::AccessSays {
                package,
                title,
                rights,
                allow,
            } = one;
            let ticked = raw.ticked;
            fields!(version, package, title, rights, allow, ticked)
        })
        .collect();
    let only_here: Vec<_> = only_here
        .into_iter()
        .map(|(list, id, words)| fields!(list, id, words))
        .collect();
    let ticks = ticks.map(|one| {
        let words::TicksSays {
            words,
            count,
            too_many,
        } = one;
        fields!(words, count, too_many)
    });
    let choosing: Vec<_> = page
        .choosing
        .iter()
        .map(|one| {
            let install::Choosing {
                list,
                chosen,
                only_here,
            } = one;
            members!(list, chosen, only_here)
        })
        .collect();
    let pale = match page.no_yes.as_ref() {
        Some(install::NoYes::CannotSign(pale)) => pale.say(),
        _ => Value::Null,
    };
    let can_say_yes = page.can_say_yes;
    let waits_for_the_end = page.waits_for_the_end;
    let choices_are_fixed = page.choices_are_fixed;
    let is_reviewing = page.state == install::State::Reviewing;
    let ready_at = page.ready_at;
    let yes_ready_at = page.yes_ready_at;
    let ends_at = ends_at(page);
    let text_id = page.text.as_ref().map(|one| one.id.0);
    let ticks_allow = page.ticks_allow.say();
    let rows = page.rows.say();
    fields!(
        version,
        choices,
        key,
        change,
        computer,
        review_id,
        review_digest,
        title,
        package,
        name,
        state,
        is_busy,
        about,
        computers,
        news,
        changed,
        access,
        only_here,
        ticks,
        yes,
        end,
        check_again,
        close,
        choosing,
        choices_are_fixed,
        is_reviewing,
        ticks_allow,
        rows,
        pale,
        can_say_yes,
        waits_for_the_end,
        ready_at,
        yes_ready_at,
        ends_at,
        text_id
    )
}

fn ends_at(page: &install::Page) -> Option<i64> {
    match page.end {
        Some(install::End::At { at }) => Some(at),
        Some(install::End::NotKnown) | None => None,
    }
}

pub(super) fn needs(page: &install::Page) -> Option<Value> {
    let review = page.review.as_deref()?;
    if page.state != install::State::Reviewing
        || !review.is_complete
        || !review.flaws.is_empty()
        || matches!(
            page.no_yes,
            Some(
                install::NoYes::NotWhatWasAsked
                    | install::NoYes::ForAProposal
                    | install::NoYes::Expired
            )
        )
    {
        return None;
    }
    let sign_ins: Vec<_> = review
        .sign_ins
        .iter()
        .map(|one| {
            let install::SignIn {
                need,
                needed_by,
                reference,
            } = one;
            let install::Need { provider, address } = need;
            let packages: Vec<_> = needed_by
                .iter()
                .filter_map(|one| {
                    let install::NeededBy {
                        package,
                        version,
                        module: _,
                    } = one;
                    let kind = review.package(package)?.kind.word();
                    Some(json!({"kind": kind, "name": package, "version": version}))
                })
                .collect();
            json!({"provider": provider, "address": address, "reference": reference, "packages": packages})
        })
        .collect();
    Some(
        json!({"version": page.version.0, "computer": page.computer.id,
        "review_id": review.id, "review_digest": review.digest, "ends_at": ends_at(page), "sign_ins": sign_ins}),
    )
}

pub(super) fn review(page: &install::Page, around: &words::Around<'_>) -> Option<Value> {
    let raw = page.review.as_deref()?;
    let words::ReviewSays {
        tabs,
        summary,
        notes,
        not_checked,
        flaws,
        outside,
        no_more_access,
        packages,
        sections,
        sign_ins,
        choices,
        no_notes,
        used_by,
    } = words::review(page, around)?;
    let version = page.version.0;
    // Both lists are in the computer's order. Use the rule's key, not the printable name.
    let packages: Vec<_> = packages
        .into_iter()
        .zip(&raw.packages)
        .map(|(one, package_facts)| package(one, package_facts, &raw.subject, version))
        .collect();
    let choices: Vec<_> = choices
        .into_iter()
        .map(|one| {
            let words::ChoicesSays {
                key,
                title,
                packages,
                note,
                options,
                limit,
            } = one;
            let options: Vec<_> = options
                .into_iter()
                .map(|one| {
                    let words::OptionSays { id, title, mark } = one;
                    let list = key.clone();
                    fields!(id, title, mark, version, list)
                })
                .collect();
            fields!(key, title, packages, note, options, limit)
        })
        .collect();
    let used_by = used_by.map(self::used_by);
    Some(fields!(
        tabs,
        summary,
        notes,
        not_checked,
        flaws,
        outside,
        no_more_access,
        packages,
        sections,
        sign_ins,
        choices,
        no_notes,
        used_by
    ))
}

fn package(
    words: words::PackageSays,
    facts: &install::Package,
    subject: &install::Subject,
    page_version: u64,
) -> Value {
    let words::PackageSays {
        title,
        name,
        kind,
        by,
        version,
        status,
        approval,
        parents,
        summary,
        skills,
        checksum,
        flow,
        plugin,
        notes,
        compare,
    } = words;
    let package = &facts.name;
    let key = json!({"kind": facts.kind.word(), "name": package});
    let change = match &facts.status {
        install::Status::Added => "added",
        install::Status::Present => "present",
        install::Status::Updated { from: _ } => "updated",
        install::Status::Removed => "removed",
        install::Status::Other(word) => word,
    }
    .to_owned();
    let is_subject = facts.name == subject.name
        && facts.kind == subject.kind
        && facts.version == subject.version;
    let source_tap = flow
        .as_ref()
        .map(|_| json!({"version": page_version, "package": package}));
    let compare = compare.map(|(words, why_not)| {
        let tap = why_not
            .is_none()
            .then(|| json!({"version": page_version, "package": package}));
        fields!(words, why_not, tap)
    });
    let notes = notes.map(|one| {
        let words::NotesSays {
            title,
            by,
            versions,
            missing,
        } = one;
        fields!(title, by, versions, missing)
    });
    fields!(
        key, change, is_subject, title, name, kind, by, version, status, approval, parents,
        summary, skills, checksum, flow, plugin, notes, compare, source_tap
    )
}

pub(super) fn used_by(one: words::UsedBySays) -> Value {
    let words::UsedBySays {
        title,
        fonsos,
        show_all,
        note,
    } = one;
    let fonsos: Vec<_> = fonsos
        .into_iter()
        .map(|(id, name)| fields!(id, name))
        .collect();
    fields!(title, fonsos, show_all, note)
}

pub(super) fn key(asked: &install::Asked) -> catalog::PackageId {
    catalog::PackageId {
        kind: asked.kind.word().into(),
        name: asked.name.as_str().into(),
    }
}

pub(super) fn under_way(
    run: &install::UnderWay,
    computer: &install::Computer,
    version: u64,
    around: &words::Around<'_>,
) -> Value {
    let words::UnderWaySays { title, state } = words::under_way(run, computer, around);
    let change = json!(Change::from(&run.asked.what));
    let is_installing = run.is_installing;
    let is_saved = matches!(run.state, install::State::Saved(_));
    let computer = computer.id.clone();
    let tap = json!({"version": version, "command": {"under_way": {"computer": computer, "change": change}}});
    fields!(computer, change, is_installing, is_saved, title, state, tap)
}
