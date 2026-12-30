use super::Carry;
use phone_merge as phone;
use serde::Serialize;

#[derive(Serialize)]
pub(super) struct News<'a> {
    changed: Vec<&'static str>,
    fonsos: Option<Vec<Fonso<'a>>>,
    questions: Option<Vec<Question<'a>>>,
    approvals: Option<Vec<Approval<'a>>>,
    rooms: Option<Vec<Room<'a>>>,
    bell: Option<Bell<'a>>,
    saved: Option<String>,
}

impl<'a> News<'a> {
    pub fn from_lists(
        before: Option<&'a phone::Merged<Carry>>,
        after: &'a phone::Merged<Carry>,
        saved: Option<String>,
    ) -> Self {
        let mut changed = Vec::new();
        let fonsos = section(
            before.map(|m| m.fonsos.as_slice()),
            &after.fonsos,
            Fonso::from_row,
        );
        let questions = section(
            before.map(|m| m.questions.as_slice()),
            &after.questions,
            Question::from_row,
        );
        let approvals = section(
            before.map(|m| m.approvals.as_slice()),
            &after.approvals,
            Approval::from_row,
        );
        let rooms = section(
            before.map(|m| m.rooms.as_slice()),
            &after.rooms,
            Room::from_row,
        );
        let bell = before
            .is_none_or(|m| {
                m.bell != after.bell
                    || m.names_read != after.names_read
                    || m.questions_may_be_missing != after.questions_may_be_missing
            })
            .then(|| Bell::from_list(after));
        for (name, differs) in [
            ("fonsos", fonsos.is_some()),
            ("questions", questions.is_some()),
            ("approvals", approvals.is_some()),
            ("rooms", rooms.is_some()),
            ("bell", bell.is_some()),
        ] {
            if differs {
                changed.push(name);
            }
        }
        Self {
            changed,
            fonsos,
            questions,
            approvals,
            rooms,
            bell,
            saved,
        }
    }
}

/// Compare what Swift actually receives. A change to a room's activity can affect its order, but the activity itself
/// isn't in the reply. The full row still goes into the latest list for the next turn.
fn section<'a, T: 'a, Projected: PartialEq>(
    before: Option<&'a [T]>,
    after: &'a [T],
    project: impl Fn(&'a T) -> Projected,
) -> Option<Vec<Projected>> {
    let rows = || after.iter().map(&project);
    before
        .is_none_or(|before| !before.iter().map(&project).eq(rows()))
        .then(|| rows().collect())
}

#[derive(PartialEq, Serialize)]
struct Fonso<'a> {
    fonso: &'a str,
    name_from: &'a str,
    at: At<'a>,
    epoch: Option<i64>,
    runs_on: Option<&'a str>,
    place_from: Option<&'a str>,
    silent_since: Option<i64>,
    #[serde(with = "Badge")]
    badge: phone::Badge,
}

#[derive(Serialize)]
#[serde(remote = "phone::Badge")]
struct Badge {
    waiting: u32,
    stopping: u32,
    exact: bool,
}

#[derive(PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum At<'a> {
    On(&'a str),
    NotRunning,
    Archived,
    Elsewhere {
        name: Option<&'a str>,
        not_paired: bool,
    },
    Unknown,
}

impl<'a> Fonso<'a> {
    fn from_row(row: &'a phone::FonsoRow<Carry>) -> Self {
        let at = match &row.location {
            phone::Location::On(computer) => At::On(computer.as_str()),
            phone::Location::NotRunning => At::NotRunning,
            phone::Location::Archived => At::Archived,
            phone::Location::Elsewhere { name, not_paired } => At::Elsewhere {
                name: name.as_deref(),
                not_paired: *not_paired,
            },
            phone::Location::Unknown => At::Unknown,
        };
        Self {
            fonso: row.fonso.as_str(),
            name_from: row.name_from.as_str(),
            at,
            epoch: row.epoch,
            runs_on: row.run.as_ref().map(|run| run.carry.as_str()),
            place_from: row.place.as_ref().map(phone::ComputerKey::as_str),
            silent_since: row.silent_since,
            badge: row.badge,
        }
    }
}

#[derive(PartialEq, Serialize)]
struct Question<'a> {
    question: &'a str,
    computer: &'a str,
    silent_since: Option<i64>,
    listed: bool,
    fonso: Option<&'a str>,
    revision: i64,
    stops: bool,
    readable: bool,
    counts: bool,
}

impl<'a> Question<'a> {
    fn from_row(row: &'a phone::QuestionRow<Carry>) -> Self {
        Self {
            question: row.question.as_str(),
            computer: row.computer.as_str(),
            silent_since: row.silent_since,
            listed: row.listed,
            fonso: row.fonso.as_ref().map(phone::FonsoId::as_str),
            revision: row.revision,
            stops: row.stops,
            readable: row.readable,
            counts: row.counts,
        }
    }
}

#[derive(PartialEq, Serialize)]
struct Approval<'a> {
    computer: &'a str,
    id: &'a str,
    round: Option<i64>,
    silent_since: Option<i64>,
    fonso: Option<&'a str>,
    stops: bool,
    readable: bool,
    counts: bool,
}

impl<'a> Approval<'a> {
    fn from_row(row: &'a phone::ApprovalRow<Carry>) -> Self {
        Self {
            computer: row.key.computer.as_str(),
            id: row.key.id.as_str(),
            round: row.round,
            silent_since: row.silent_since,
            fonso: row.fonso.as_ref().map(phone::FonsoId::as_str),
            stops: row.stops,
            readable: row.readable,
            counts: row.counts,
        }
    }
}

#[derive(PartialEq, Serialize)]
struct Room<'a> {
    room: &'a str,
    computer: &'a str,
    silent_since: Option<i64>,
    head_seq: u64,
}

impl<'a> Room<'a> {
    fn from_row(row: &'a phone::RoomRow<Carry>) -> Self {
        Self {
            room: row.room.as_str(),
            computer: row.computer.as_str(),
            silent_since: row.silent_since,
            head_seq: row.head_seq,
        }
    }
}

#[derive(Serialize)]
struct Bell<'a> {
    silent: Vec<Silent<'a>>,
    nothing_waits: bool,
    questions_may_be_missing: bool,
    names_read: bool,
}

impl<'a> Bell<'a> {
    fn from_list(list: &'a phone::Merged<Carry>) -> Self {
        Self {
            silent: list
                .bell
                .silent
                .iter()
                .map(|row| Silent {
                    computer: row.computer.as_str(),
                    since: row.since,
                })
                .collect(),
            nothing_waits: list.bell.nothing_waits,
            questions_may_be_missing: list.questions_may_be_missing,
            names_read: list.names_read,
        }
    }
}

#[derive(Serialize)]
struct Silent<'a> {
    computer: &'a str,
    since: i64,
}
