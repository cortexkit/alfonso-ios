use phone_folders as phone;
use serde::Deserialize;

use crate::rules_handle::{CallEnd, ReadEnd, call_ends, read_ends};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub languages: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Computers { computers: Vec<Computer> },
    Language { languages: Vec<String> },
    Open { computer: String },
    Look {},
    Close {},
    Press { row: String },
    Approve { id: u64 },
    Dismiss {},
    Heard { id: u64, end: ReadEnd },
    Ended { id: u64, end: CallEnd },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    Page {
        #[serde(rename = "now")]
        _now: i64,
        /// Only the folders of the project with this id.
        project: Option<String>,
    },
    /// How a path that isn't from a list is drawn.
    Path { path: String },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    pub key: String,
    pub name: String,
    pub mark: Option<String>,
    pub is_starting: bool,
    session: Option<Session>,
}

impl From<&Computer> for phone::Computer {
    fn from(value: &Computer) -> Self {
        Self {
            key: value.key.as_str().into(),
            session: value.session.as_ref().map(Into::into),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Session {
    number: u64,
    lists: bool,
    approves_projects: bool,
    approves_workspaces: bool,
}

impl From<&Session> for phone::Session {
    fn from(value: &Session) -> Self {
        let &Session {
            number,
            lists,
            approves_projects,
            approves_workspaces,
        } = value;
        Self {
            number,
            lists,
            approves_projects,
            approves_workspaces,
        }
    }
}

read_ends!(phone);
call_ends!(phone);
