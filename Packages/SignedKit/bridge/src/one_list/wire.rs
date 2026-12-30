use phone_merge as phone;
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub saved: Option<String>,
    pub dock: StartDock,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct StartDock {
    pub order: Vec<String>,
    pub chosen: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Begins {
    pub computer: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Hears {
    pub paired: Vec<String>,
    pub said: Vec<Said>,
}

/// A required JSON member whose value may be null.
#[derive(Deserialize)]
pub(super) struct Nullable<T>(pub Option<T>);

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
pub(super) enum Said {
    Box {
        computer: String,
        #[serde(rename = "box")]
        box_id: Nullable<String>,
    },
    Names {
        computer: String,
        names: Names,
    },
    Running {
        computer: String,
        running: Vec<Run>,
    },
    Places {
        computer: String,
        places: Vec<Place>,
    },
    Questions {
        computer: String,
        questions: Questions,
    },
    Approvals {
        computer: String,
        approvals: Vec<Approval>,
    },
    Rooms {
        computer: String,
        rooms: Vec<Room>,
    },
    Silent {
        computer: String,
        silent: Nullable<i64>,
    },
}

impl Said {
    pub fn computer(&self) -> &str {
        match self {
            Self::Box { computer, .. }
            | Self::Names { computer, .. }
            | Self::Running { computer, .. }
            | Self::Places { computer, .. }
            | Self::Questions { computer, .. }
            | Self::Approvals { computer, .. }
            | Self::Rooms { computer, .. }
            | Self::Silent { computer, .. } => computer,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Names {
    pub log_position: i64,
    pub fonsos: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Run {
    pub fonso: String,
    pub running: bool,
    pub board: Option<Board>,
    pub questions: Option<u32>,
    pub active: Option<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Board {
    Blocked,
    Working,
    Other,
}

impl From<Board> for phone::BoardState {
    fn from(board: Board) -> Self {
        match board {
            Board::Blocked => Self::Blocked,
            Board::Working => Self::Working,
            Board::Other => Self::Other,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Place {
    pub fonso: String,
    pub status: String,
    pub known: bool,
    pub stale: bool,
    pub epoch: i64,
    pub holder_box: Option<String>,
    pub holder_name: Option<String>,
}

impl Place {
    pub fn carried(self, computer: &phone::ComputerKey) -> phone::Place<phone::ComputerKey> {
        let status = match self.status.as_str() {
            "held_here" => phone::PlaceStatus::HeldHere,
            "held_elsewhere" => phone::PlaceStatus::HeldElsewhere,
            "archived" => phone::PlaceStatus::Archived,
            "unclaimed" => phone::PlaceStatus::Unclaimed,
            _ => phone::PlaceStatus::Other,
        };
        phone::Place {
            fonso: self.fonso.into(),
            status,
            known: self.known,
            stale: self.stale,
            epoch: self.epoch,
            holder_box: self.holder_box.map(Into::into),
            holder_name: self.holder_name,
            carry: computer.clone(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Questions {
    pub reading: Option<i64>,
    pub rows: Vec<Question>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Question {
    id: String,
    revision: i64,
    asker: Option<String>,
    head: Option<String>,
    stops: bool,
    readable: bool,
    counts: bool,
    asked_at: Option<i64>,
}

impl From<Question> for phone::Question<()> {
    fn from(row: Question) -> Self {
        Self {
            id: row.id.into(),
            revision: row.revision,
            asker: row.asker.map(Into::into),
            head: row.head.map(Into::into),
            stops: row.stops,
            readable: row.readable,
            counts: row.counts,
            asked_at: row.asked_at,
            carry: (),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Approval {
    id: String,
    round: Option<i64>,
    fonso: Option<String>,
    stops: bool,
    readable: bool,
    counts: bool,
}

impl From<Approval> for phone::Approval<()> {
    fn from(row: Approval) -> Self {
        Self {
            id: row.id.into(),
            round: row.round,
            fonso: row.fonso.map(Into::into),
            stops: row.stops,
            readable: row.readable,
            counts: row.counts,
            carry: (),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Room {
    id: String,
    head_seq: u64,
    active: Option<i64>,
}

impl From<Room> for phone::Room<()> {
    fn from(row: Room) -> Self {
        Self {
            id: row.id.into(),
            head_seq: row.head_seq,
            last_activity: row.active,
            carry: (),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Dock {
    pub now: i64,
    pub event: Event,
    pub shown: Option<Vec<String>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Event {
    Rows,
    Answered { all: bool },
    Touched { on: bool },
    Front { away: i64 },
    Filter,
    Chosen { fonso: String },
}

impl From<Event> for phone::DockEvent {
    fn from(event: Event) -> Self {
        match event {
            Event::Rows => Self::Rows,
            Event::Answered { all } => Self::Answered { all },
            Event::Touched { on } => Self::Touched(on),
            Event::Front { away } => Self::Front { away },
            Event::Filter => Self::Filter,
            Event::Chosen { fonso } => Self::Chosen(fonso.into()),
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Saved {
    version: u8,
    holders: Vec<SavedHolder>,
    questions_read: Vec<SavedQuestionsRead>,
    rooms: Vec<SavedRoom>,
}

#[derive(Serialize, Deserialize)]
struct SavedHolder(#[serde(with = "Holder")] phone::SavedHolder);

#[derive(Serialize, Deserialize)]
#[serde(remote = "phone::SavedHolder", deny_unknown_fields)]
struct Holder {
    fonso: String,
    computer: String,
    epoch: i64,
}

#[derive(Serialize, Deserialize)]
struct SavedQuestionsRead(#[serde(with = "QuestionsRead")] phone::SavedQuestionsRead);

#[derive(Serialize, Deserialize)]
#[serde(remote = "phone::SavedQuestionsRead", deny_unknown_fields)]
struct QuestionsRead {
    fonso: String,
    epoch: i64,
}

#[derive(Serialize, Deserialize)]
struct SavedRoom(#[serde(with = "RoomServer")] phone::SavedRoom);

#[derive(Serialize, Deserialize)]
#[serde(remote = "phone::SavedRoom", deny_unknown_fields)]
struct RoomServer {
    room: String,
    computer: String,
}

impl Saved {
    const VERSION: u8 = 1;

    pub fn read(text: &str) -> Option<phone::SavedMemory> {
        let saved: Self = serde_json::from_str(text).ok()?;
        (saved.version == Self::VERSION).then(|| phone::SavedMemory {
            holders: saved.holders.into_iter().map(|row| row.0).collect(),
            questions_read: saved.questions_read.into_iter().map(|row| row.0).collect(),
            rooms: saved.rooms.into_iter().map(|row| row.0).collect(),
        })
    }

    pub fn write(saved: phone::SavedMemory) -> String {
        serde_json::to_string(&Self {
            version: Self::VERSION,
            holders: saved.holders.into_iter().map(SavedHolder).collect(),
            questions_read: saved
                .questions_read
                .into_iter()
                .map(SavedQuestionsRead)
                .collect(),
            rooms: saved.rooms.into_iter().map(SavedRoom).collect(),
        })
        .expect("saved memory contains only JSON values")
    }
}
