//! The lists in which a person picks where a new Fonso works.

use std::panic::{AssertUnwindSafe, catch_unwind};

use new_fonso::{
    Abilities, Head, Lead, List, Lists, Pick, Project, SectionKind, Space, Step, Workspace, above,
    rows,
};
use new_fonso::{Problem, Spot, making, own_project};
use sentences::Language;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{Reply, input, say::Say};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Asked {
    /// The languages of the app, the wanted one first.
    languages: Vec<String>,
    /// Null while they're still read.
    workspaces: Option<Vec<Room>>,
    projects: Option<Vec<Work>>,
    /// Whether the workspace of the step can get a head now.
    workspace_head: bool,
    /// Whether this app may make a project, which a Fonso without one needs, too.
    can_make_project: bool,
    can_make_workspace: bool,
    step: At,
    typed: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Room {
    /// Null for the projects that belong to none.
    id: Option<String>,
    name: String,
    projects: u64,
    /// Who works in it, or its projects if nobody does. Tells two workspaces of the same name apart.
    known_by: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Work {
    id: String,
    name: String,
    workspace: Option<String>,
    head: Led,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Led {
    Unknown,
    Nobody,
    By(String),
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum At {
    AnyProject { chosen: Option<Place> },
    AnyWorkspace { chosen: Option<Place> },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Place {
    Listed { id: String, name: String },
    Unassigned,
    New { name: String },
}

impl From<Place> for Space {
    fn from(place: Place) -> Self {
        match place {
            Place::Listed { id, name } => Self::Listed { id, name },
            Place::Unassigned => Self::Unassigned,
            Place::New { name } => Self::New { name },
        }
    }
}

fn space(space: &Space) -> Value {
    match space {
        Space::Listed { id, name } => json!({"listed": {"id": id, "name": name}}),
        Space::Unassigned => json!({"unassigned": {}}),
        Space::New { name } => json!({"new": {"name": name}}),
    }
}

fn pick(pick: &Pick) -> Value {
    match pick {
        Pick::Space(to) => json!({"space": {"space": space(to)}}),
        Pick::NameWorkspace => json!({"name_workspace": {}}),
        Pick::FromFolder => json!({"from_folder": {}}),
        Pick::NameProject => json!({"name_project": {}}),
        Pick::WithoutFolder { name } => json!({"new_project": {"name": name}}),
        Pick::Project { id, name } => json!({"project": {"id": id, "name": name}}),
        Pick::NoProject(to) => json!({"no_project": {"space": space(to)}}),
        Pick::WorkspaceHead => json!({"workspace_head": {}}),
        Pick::AnotherComputer => json!({"another_computer": {}}),
    }
}

fn read(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<Asked>(request) else {
        return json!({"refused": {"bad_request": {"part": "new_fonso"}}});
    };
    let language = Language::choose(&asked.languages);
    let lists = Lists {
        workspaces: asked.workspaces.map_or(List::Reading, |rooms| {
            List::Read(
                rooms
                    .into_iter()
                    .map(|room| Workspace {
                        id: room.id,
                        name: room.name,
                        projects: Some(room.projects),
                        fonsos: None,
                        known_by: room.known_by,
                    })
                    .collect(),
            )
        }),
        projects: asked.projects.map_or(List::Reading, |projects| {
            List::Read(
                projects
                    .into_iter()
                    .map(|project| Project {
                        id: project.id,
                        workspace: project.workspace,
                        name: project.name,
                        head: match project.head {
                            Led::Unknown => Head::Unknown,
                            Led::Nobody => Head::None,
                            Led::By(name) => Head::Named(name),
                        },
                    })
                    .collect(),
            )
        }),
        computers: Vec::new(),
    };
    let step = match asked.step {
        At::AnyProject { chosen } => Step::AnyProject {
            chosen: chosen.map(Into::into),
        },
        At::AnyWorkspace { chosen } => Step::AnyWorkspace {
            chosen: chosen.map(Into::into),
        },
    };
    let abilities = Abilities {
        from_folder: false,
        on_another_computer: false,
        workspace_head: asked.workspace_head,
        without_project: true,
        can_make_project: asked.can_make_project,
        can_make_workspace: asked.can_make_workspace,
    };
    let sections: Vec<Value> = rows(&lists, abilities, &step, &asked.typed, language)
        .iter()
        .map(|section| {
            let rows: Vec<Value> = section
                .rows
                .iter()
                .map(|row| {
                    json!({
                        "title": row.title.say(),
                        "detail": row.detail.say(),
                        "lead": match row.lead {
                            Lead::Workspace => "workspace",
                            Lead::Project => "project",
                            Lead::New => "new",
                        },
                        "pick": pick(&row.pick),
                    })
                })
                .collect();
            json!({
                "kind": match section.kind {
                    SectionKind::Listed => "listed",
                    SectionKind::New => "new",
                    SectionKind::WorkspaceHead => "workspace_head",
                    SectionKind::AnotherComputer => "another_computer",
                },
                "title": section.title.say(),
                "rows": rows,
            })
        })
        .collect();
    let above = above(&lists, abilities, &step, language);
    json!({"ok": {
        "search": above.search.say(),
        "line": above.line.say(),
        "sections": sections,
    }})
}

/// The rows of a list for what is typed, and what stands above them.
///
/// `request` is `{languages, workspaces: [{id, name, projects}] or null, projects: [{id, name, workspace, head}] or null, workspace_head,
/// can_make_project, can_make_workspace, step, typed}`. `head` is `"unknown"`, `"nobody"` or `{"by": name}`. `step` is `{"any_project":
/// {chosen}}` or `{"any_workspace": {chosen}}`, and `chosen` null, `"unassigned"`, `{"listed": {id, name}}` or `{"new": {name}}`. The reply is
/// `{search, line, sections: [{kind, title, rows: [{title, detail, lead, pick}]}]}`.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_new_fonso_rows(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the bytes.
    let request = unsafe { input(request, len) };
    let says = catch_unwind(AssertUnwindSafe(|| read(request)))
        .unwrap_or_else(|_| json!({"refused": {"panicked": {}}}));
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WordsAsked {
    languages: Vec<String>,
    words: Words,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Words {
    Making {
        with_workspace: bool,
    },
    OwnProject {
        name: String,
    },
    Problem {
        #[serde(with = "PlaceProblem")]
        problem: Problem,
        name: String,
    },
    NewProject {
        name: String,
    },
    NewWorkspace {
        name: String,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", remote = "Problem")]
enum PlaceProblem {
    ProjectTaken,
    WorkspaceTaken,
    NoProjectTaken,
    TooLong,
    WorkspaceGone,
    Characters,
    MaybeMade,
    NotMade,
    MadeNotHired,
}

fn words(request: &[u8]) -> Value {
    let Ok(asked) = serde_json::from_slice::<WordsAsked>(request) else {
        return json!({"refused": {"bad_request": {"part": "new_fonso_words"}}});
    };
    let language = Language::choose(&asked.languages);
    let sentence = match asked.words {
        Words::Making { with_workspace } => making(with_workspace, language).say(),
        Words::OwnProject { name } => own_project(&name, language).say(),
        Words::Problem { problem, name } => problem.says(&name, language).say(),
        Words::NewProject { name } => Spot::NewProject { name, folder: None }
            .crumb(language)
            .say(),
        Words::NewWorkspace { name } => Space::New { name }.crumb(language).say(),
    };
    json!({"ok": sentence})
}

/// A sentence for making a place, a problem making it, or a name marked as new.
///
/// `request` is `{languages, words}`. `words` is `{"making": {with_workspace}}`, `{"own_project": {name}}`, `{"problem": {problem, name}}`,
/// `{"new_project": {name}}`, or `{"new_workspace": {name}}`. Problem names are the crate's variants in snake case.
///
/// # Safety
/// `request` is NULL or points to `len` readable bytes for the call, and `reply` points to writable memory for a [`Reply`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rules_new_fonso_words(request: *const u8, len: usize, reply: *mut Reply) {
    // SAFETY: the caller promises the bytes.
    let request = unsafe { input(request, len) };
    let says = catch_unwind(AssertUnwindSafe(|| words(request)))
        .unwrap_or_else(|_| json!({"refused": {"panicked": {}}}));
    // SAFETY: the caller promises the output pointer.
    unsafe { reply.write(Reply::new(says.to_string())) };
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_for_making_and_naming_new_places_come_across() {
        let sentence = |asked| {
            words(
                json!({"languages": ["en"], "words": asked})
                    .to_string()
                    .as_bytes(),
            )["ok"]
                .to_string()
        };
        assert!(
            sentence(json!({"making": {"with_workspace": false}})).contains("Making the project")
        );
        assert!(
            sentence(json!({"making": {"with_workspace": true}}))
                .contains("Making the workspace and the project")
        );
        for (name, expected) in [("Mira", "Mira gets a project"), (" ", "It gets a project")] {
            let own = sentence(json!({"own_project": {"name": name}}));
            assert!(
                own.contains("a project of its own") && (name != "Mira" || own.contains("Mira")),
                "{expected}: {own}"
            );
        }
        for kind in ["new_project", "new_workspace"] {
            let marked = sentence(json!({(kind): {"name": "Garden"}}));
            assert!(
                marked.contains("Garden") && marked.contains("(new)"),
                "{marked}"
            );
        }
    }

    #[test]
    fn each_place_problem_comes_across() {
        for (problem, expected) in [
            ("project_taken", "already a project called"),
            ("workspace_taken", "already a workspace called"),
            ("no_project_taken", "Give the Fonso another name"),
            ("characters", "characters that can’t be used"),
            ("maybe_made", "whether the project was made"),
            ("not_made", "Nothing was made"),
            ("made_not_hired", "nobody has been hired yet"),
        ] {
            let asked = json!({"languages": ["en"], "words": {"problem": {"problem": problem, "name": "Garden"}}});
            let answer = words(asked.to_string().as_bytes());
            assert!(answer["ok"].to_string().contains(expected), "{answer}");
        }
        let unknown =
            br#"{"languages":["en"],"words":{"problem":{"problem":"unknown","name":"Garden"}}}"#;
        assert_eq!(
            words(unknown)["refused"]["bad_request"]["part"],
            "new_fonso_words"
        );
    }

    fn asked(step: &Value, typed: &str, can_make: bool) -> Value {
        let reply = read(
            json!({
                "languages": ["en"],
                "workspaces": [{"id": "wk-home", "name": "Home", "projects": 1, "known_by": []}],
                "projects": [
                    {"id": "pj-garden", "name": "Garden", "workspace": "wk-home", "head": {"by": "Maple"}},
                    {"id": "pj-photos", "name": "Photos", "workspace": null, "head": "nobody"},
                ],
                "workspace_head": true, "can_make_project": can_make, "can_make_workspace": can_make,
                "step": step, "typed": typed,
            })
            .to_string()
            .as_bytes(),
        );
        assert!(reply["ok"].is_object(), "{reply}");
        reply["ok"].clone()
    }

    fn picks(reply: &Value) -> Vec<Value> {
        let sections = reply["sections"].as_array().unwrap();
        sections
            .iter()
            .flat_map(|section| section["rows"].as_array().unwrap())
            .map(|row| row["pick"].clone())
            .collect()
    }

    #[test]
    fn every_kind_of_row_comes_across() {
        let home = json!({"listed": {"id": "wk-home", "name": "Home"}});
        let projects = json!({"any_project": {"chosen": home}});
        let rooms = json!({"any_workspace": {"chosen": home}});
        let garden = json!({"project": {"id": "pj-garden", "name": "Garden"}});
        let picked = picks(&asked(&projects, "", true));
        for pick in [
            garden.clone(),
            json!({"project": {"id": "pj-photos", "name": "Photos"}}),
            json!({"no_project": {"space": home}}),
            json!({"name_project": {}}),
        ] {
            assert!(picked.contains(&pick), "{pick} isn't in {picked:?}");
        }
        assert_eq!(picks(&asked(&projects, "gard", true))[0], garden);
        assert_eq!(
            picks(&asked(&projects, "Attic", true)),
            [json!({"new_project": {"name": "Attic"}})]
        );
        let picked = picks(&asked(&rooms, "", true));
        for pick in [
            json!({"space": {"space": home}}),
            json!({"name_workspace": {}}),
            json!({"workspace_head": {}}),
        ] {
            assert!(picked.contains(&pick), "{pick} isn't in {picked:?}");
        }
        assert_eq!(
            picks(&asked(&rooms, "Attic", true)),
            [json!({"space": {"space": {"new": {"name": "Attic"}}}})]
        );
        assert_eq!(picks(&asked(&rooms, "Attic", false)), Vec::<Value>::new());
    }

    #[test]
    fn who_works_in_a_workspace_tells_two_of_one_name_apart() {
        let reply = read(
            json!({
                "languages": ["en"],
                "workspaces": [
                    {"id": "wk-one", "name": "Personal", "projects": 1, "known_by": ["Maple"]},
                    {"id": "wk-two", "name": "Personal", "projects": 1, "known_by": ["Bakery website"]},
                ],
                "projects": [], "workspace_head": false, "can_make_project": false, "can_make_workspace": false,
                "step": {"any_workspace": {"chosen": null}}, "typed": "",
            })
            .to_string()
            .as_bytes(),
        )
        .to_string();
        assert!(
            reply.contains("Maple") && reply.contains("Bakery website"),
            "{reply}"
        );
    }

    #[test]
    fn a_list_that_is_still_read_says_so() {
        let request = json!({
            "languages": ["en"], "workspaces": null, "projects": null, "workspace_head": false, "can_make_project": false,
            "can_make_workspace": false, "step": {"any_project": {"chosen": "unassigned"}}, "typed": "",
        });
        let reply = read(request.to_string().as_bytes());
        assert!(reply["ok"]["line"].is_object(), "{reply}");
        assert_eq!(reply["ok"]["sections"], json!([]));
        assert!(read(b"{}")["refused"].is_object());
    }
}
