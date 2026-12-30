use permission_words::folders as view;
use phone_folders::{Kind, PathStep};
use phone_permissions::ComputerName;
use serde_json::{Value, json};

use super::{Live, wire::Question};
use crate::say::{Say, members, object, structs};

impl Live {
    pub(super) fn ask(&self, question: Question) -> Value {
        match question {
            Question::Page { project, .. } => {
                let page = match project {
                    Some(project) => self.rules.page_of(&project),
                    None => self.rules.page(),
                };
                json!({"page": page.map(|page| self.page(&page))})
            }
            Question::Path { path } => json!({"path": phone_approval::path_steps(&path).say()}),
        }
    }

    fn page(&self, page: &phone_folders::Page) -> Value {
        let computer = self
            .computers
            .iter()
            .find(|one| one.key == page.computer.as_str());
        let name = computer.map(|one| ComputerName {
            key: page.computer.clone(),
            name: one.name.as_str().into(),
            mark: one.mark.as_deref().map(Into::into),
        });
        let around = view::Around {
            language: sentences::Language::choose(&self.languages),
            computer: name.as_ref(),
            is_starting: computer.is_some_and(|one| one.is_starting),
        };
        let view::PageSays {
            title,
            warning,
            workspaces,
            projects,
            notes:
                view::NotesSays {
                    lines,
                    retry,
                    causes,
                },
        } = view::page(page, &around);
        let rows = |rows: &[phone_folders::Row], kind| -> Vec<Value> {
            rows.iter()
                .map(|one| row(Some(one.key.as_str()), view::row(one, kind, &around)))
                .collect()
        };
        let tapped: Vec<_> = page
            .tapped
            .iter()
            .map(|one| row(None, view::tapped(one, &around)))
            .collect();
        let sheet = page.sheet.as_ref().map(|one| {
            let view::SheetSays { title, name, path, warning, status, approve } = view::sheet(one, &around);
            json!({"id": self.sheet.map(|(number, _)| number), "title": title.say(), "name": name.say(), "path": path.say(),
                "warning": warning.say(), "status": status.say(), "approve": approve.say()})
        });
        json!({"computer": page.computer.as_str(), "title": title.say(), "warning": warning.say(),
            "workspaces_title": workspaces.say(), "projects_title": projects.say(), "notes": lines.say(), "causes": causes.say(), "retry": retry.say(),
            "nothing": page.nothing, "is_reading": page.is_reading,
            "workspaces": rows(&page.workspaces, Kind::Workspace), "projects": rows(&page.projects, Kind::Project),
            "tapped": tapped, "sheet": sheet})
    }
}

fn row(key: Option<&str>, row: view::RowSays) -> Value {
    let view::RowSays {
        name,
        path,
        kind,
        status,
        why,
        causes,
        button,
    } = row;
    json!({"key": key, "name": name.say(), "path": path.say(), "kind": kind.say(),
        "status": status.say(), "why": why.say(), "causes": causes.say(), "button": button.say()})
}

structs! { PathStep { parts } }
