use std::collections::BTreeMap;

use chat_files::{File, OwnerId};
use chat_outbox::{self as out, Address, ComputerId, FileId, FonsoId, MessageId, Room, To};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::{Map, Value};

use super::{Refusal, chat, words};
use crate::bytes::Bytes;

pub(super) fn read<T: DeserializeOwned>(bytes: &[u8]) -> Result<T, Refusal> {
    let mut decoder = serde_json::Deserializer::from_slice(bytes);
    let mut ignored = false;
    let request = serde_ignored::deserialize(&mut decoder, |_| ignored = true)
        .map_err(|_| Refusal::BadRequest("request"))?;
    decoder.end().map_err(|_| Refusal::BadRequest("request"))?;
    if ignored {
        return Err(Refusal::BadRequest("request"));
    }
    Ok(request)
}

#[derive(Deserialize)]
pub(super) struct Start {
    pub now: Now,
    pub messages: Vec<KeptMessage>,
    pub files: Vec<KeptFile>,
    pub follow: bool,
}

#[derive(Deserialize)]
pub(super) struct KeptMessage {
    id: MessageId,
    record: Bytes,
}

impl From<KeptMessage> for out::Kept {
    fn from(KeptMessage { id, record }: KeptMessage) -> Self {
        Self {
            id,
            record: out::Record::new(record.0),
        }
    }
}

#[derive(Deserialize)]
pub(super) struct KeptFile {
    owner: String,
    file: FileSays,
    record: Option<Bytes>,
}

impl From<KeptFile> for chat_files::Kept {
    fn from(
        KeptFile {
            owner,
            file,
            record,
        }: KeptFile,
    ) -> Self {
        Self {
            owner: OwnerId::new(owner),
            file: file.into(),
            record: record.map(|record| chat_files::Record::new(record.0)),
        }
    }
}

#[derive(Clone, Copy, Deserialize)]
pub(super) struct Now {
    steady: i64,
    real: i64,
}

impl From<Now> for out::Now {
    fn from(Now { steady, real }: Now) -> Self {
        Self { steady, real }
    }
}

#[derive(Deserialize)]
pub(super) struct Request {
    pub now: Now,
    pub event: Event,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Event {
    Send {
        letter: Letter,
    },
    SendTogether {
        letters: Vec<Letter>,
    },
    TakeIn {
        brought: Brought,
    },
    TakeOver {
        letter: Letter,
        chat: Address,
    },
    RetryListed {
        to: To,
        chat: Address,
        id: MessageId,
        new_id: MessageId,
    },
    RetryOffer {
        chat: Address,
        model: Option<RetryModel>,
    },
    TryNow {
        id: MessageId,
    },
    Edit {
        id: MessageId,
    },
    Delete {
        id: MessageId,
    },
    Agree {
        id: MessageId,
    },
    SendAgain {
        id: MessageId,
        new_id: MessageId,
    },
    Stored {
        of: Store,
        number: u64,
    },
    NotStored {
        of: Store,
        number: u64,
    },
    Ended {
        of: Call,
        chat: Option<Address>,
        number: u64,
        end: End,
    },
    Leaves {
        number: u64,
    },
    NotReadable {
        number: u64,
    },
    Smaller {
        file: FileId,
        made: Option<FileSays>,
    },
    Computer {
        id: ComputerId,
        standing: Standing,
    },
    Takes {
        chat: Address,
        limits: Limits,
    },
    Fonso {
        id: FonsoId,
        place: Place,
    },
    AnswersWith {
        fonso: FonsoId,
        model: String,
    },
    Opened {},
    Tick {},
    ChatOpened {
        chat: Address,
    },
    ChatClosed {
        chat: Address,
    },
    WatchOpened {
        chat: Address,
    },
    ChatList {
        chat: Address,
        end: Option<chat::End>,
        gives_back: bool,
        entries: BTreeMap<MessageId, chat::Entry>,
    },
    DeletesOther {
        chat: Address,
        id: MessageId,
    },
    RoomShows {
        room: Room,
        events: Vec<String>,
        posts: Vec<MessageId>,
        oldest: Option<i64>,
        answer: Option<String>,
    },
}

#[derive(Deserialize)]
pub(super) struct RetryModel {
    provider: String,
    model: String,
    variant: Option<String>,
    service_tier: Option<String>,
}

impl From<RetryModel> for out::RetryModel {
    fn from(
        RetryModel {
            provider,
            model,
            variant,
            service_tier,
        }: RetryModel,
    ) -> Self {
        Self {
            provider,
            model,
            variant,
            service_tier,
        }
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Store {
    Messages,
    Files,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Call {
    Message,
    File,
    Chat,
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum End {
    Answered { body: Bytes },
    Refused { code: String, detail: Option<Bytes> },
    DidNotRun { why: NotRun },
    Unknown {},
    LeftOut {},
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum NotRun {
    NoConnection,
    NotReady,
    Restoring,
    TooLarge,
    NotOffered,
}

impl TryFrom<End> for out::Outcome {
    type Error = Refusal;

    fn try_from(end: End) -> Result<Self, Refusal> {
        fn text(bytes: Bytes) -> Result<String, Refusal> {
            String::from_utf8(bytes.0).map_err(|_| Refusal::BadRequest("end"))
        }
        Ok(match end {
            End::Answered { body } => Self::Answered(text(body)?),
            End::Refused { code, detail } => Self::Refused {
                code,
                detail: detail.map(text).transpose()?,
            },
            End::DidNotRun { why } => Self::DidNotRun(match why {
                NotRun::NoConnection => out::NotRun::NoConnection,
                NotRun::NotReady => out::NotRun::NotReady,
                NotRun::Restoring => out::NotRun::Restoring,
                NotRun::TooLarge => out::NotRun::TooLarge,
                NotRun::NotOffered => out::NotRun::NotOffered,
            }),
            End::Unknown {} => Self::Unknown,
            End::LeftOut {} => Self::LeftOut,
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Standing {
    Here {
        session: u64,
        wakes_sleeping: bool,
        max_bytes: Option<u64>,
        photos: Option<Photos>,
    },
    Away {},
    NotPaired {},
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Photos {
    AsText {},
    Pieces { max_bytes: u64 },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Place {
    At { chat: Address },
    Moving {},
    OutOfReach {},
    Archived {},
    Unknown {},
}

impl From<Place> for out::Place {
    fn from(place: Place) -> Self {
        match place {
            Place::At { chat } => Self::At(chat),
            Place::Moving {} => Self::Moving,
            Place::OutOfReach {} => Self::OutOfReach,
            Place::Archived {} => Self::Archived,
            Place::Unknown {} => Self::Unknown,
        }
    }
}

#[derive(Deserialize)]
pub(super) struct FileSays {
    id: FileId,
    stored_as: String,
    name: String,
    mime: String,
    size: u64,
    sha256: String,
    long_side: Option<u64>,
}

impl From<FileSays> for File {
    fn from(
        FileSays {
            id,
            stored_as,
            name,
            mime,
            size,
            sha256,
            long_side,
        }: FileSays,
    ) -> Self {
        Self {
            id,
            stored_as,
            name,
            mime,
            size,
            sha256,
            long_side,
        }
    }
}

#[derive(Deserialize)]
pub(super) struct Letter {
    id: MessageId,
    to: To,
    text: String,
    files: Vec<FileSays>,
    written: i64,
}

impl Letter {
    pub fn split(self) -> (out::Letter, Vec<File>) {
        let Self {
            id,
            to,
            text,
            files,
            written,
        } = self;
        let files: Vec<File> = files.into_iter().map(Into::into).collect();
        let letter = out::Letter {
            id,
            to,
            text: text.into(),
            written,
            files: files.iter().map(|file| file.id.clone()).collect(),
        };
        (letter, files)
    }
}

#[derive(Deserialize)]
pub(super) struct Brought {
    id: MessageId,
    first_id: Option<MessageId>,
    to: To,
    text: String,
    files: Vec<FileSays>,
    written: i64,
    was: Was,
}

impl Brought {
    pub fn split(self) -> (out::Brought, Vec<File>) {
        let Self {
            id,
            first_id,
            to,
            text,
            files,
            written,
            was,
        } = self;
        let files: Vec<File> = files.into_iter().map(Into::into).collect();
        let brought = out::Brought {
            id,
            first_id,
            to,
            text: text.into(),
            written,
            was: was.into(),
            files: files.iter().map(|file| file.id.clone()).collect(),
        };
        (brought, files)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Was {
    NeverLeft {
        home: Option<ComputerId>,
        refused: Option<Turned>,
    },
    MayHaveLeft {
        door: out::Door,
        first_at: i64,
        given: Vec<out::Part>,
    },
    Stopped {
        #[serde(deserialize_with = "why")]
        why: out::Why,
        code: Option<String>,
        since: i64,
        again: SendAgain,
        left: Option<out::Door>,
    },
}

fn why<'de, D: serde::Deserializer<'de>>(input: D) -> Result<out::Why, D::Error> {
    use serde::de::Error as _;
    let mut why = Value::deserialize(input)?;
    // The crate keeps this field under the service's spelling in its own records, not the bridge's spelling.
    if let Some(fields) = why
        .get_mut("request_too_long")
        .and_then(Value::as_object_mut)
    {
        let bound = fields
            .remove("max_bytes")
            .ok_or_else(|| D::Error::missing_field("max_bytes"))?;
        if fields.insert("maxBytes".to_owned(), bound).is_some() {
            return Err(D::Error::unknown_field("maxBytes", &["bytes", "max_bytes"]));
        }
    }
    let bytes = serde_json::to_vec(&why).map_err(D::Error::custom)?;
    read(&bytes).map_err(|_| D::Error::custom("invalid stop reason"))
}

impl From<Was> for out::Was {
    fn from(was: Was) -> Self {
        match was {
            Was::NeverLeft { home, refused } => Self::NeverLeft {
                home,
                refused: refused.map(Into::into),
            },
            Was::MayHaveLeft {
                door,
                first_at,
                given,
            } => Self::MayHaveLeft {
                door,
                first_at,
                given,
            },
            Was::Stopped {
                why,
                code,
                since,
                again,
                left,
            } => Self::Stopped {
                why,
                code,
                since,
                again: again.into(),
                left,
            },
        }
    }
}

#[derive(Deserialize)]
struct Turned {
    by: out::ForNow,
    code: String,
    door: out::Door,
    first_at: i64,
    not_before: Option<i64>,
}

impl From<Turned> for out::Turned {
    fn from(
        Turned {
            by,
            code,
            door,
            first_at,
            not_before,
        }: Turned,
    ) -> Self {
        Self {
            by,
            code,
            door,
            first_at,
            not_before,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum SendAgain {
    No {},
    SameId {},
    NewId { not_before: Option<i64> },
}

impl From<SendAgain> for out::SendAgain {
    fn from(again: SendAgain) -> Self {
        match again {
            SendAgain::No {} => Self::No,
            SendAgain::SameId {} => Self::SameId,
            SendAgain::NewId { not_before } => Self::NewId { not_before },
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Question {
    Messages {
        line: Option<Line>,
        around: words::Around,
    },
    Entry {
        state: String,
        content: Map<String, Value>,
        to: To,
        around: words::Around,
    },
    CanRetry {
        state: String,
        content: Map<String, Value>,
    },
    Chat {
        chat: Address,
        is_sure: bool,
    },
    WantedIds {
        chat: Address,
    },
    Fonsos {},
    LeftToSend {},
    IsUnsure {
        id: MessageId,
    },
    MayDispatch {
        number: u64,
        now: Now,
    },
    Progress {
        owner: String,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Line {
    Fonso { fonso: FonsoId },
    Chat { chat: Address },
    Room { room: Room },
}

impl From<Line> for out::Line {
    fn from(line: Line) -> Self {
        match line {
            Line::Fonso { fonso } => Self::Fonso(fonso),
            Line::Chat { chat } => Self::Chat(chat),
            Line::Room { room } => Self::Room(room),
        }
    }
}

#[derive(Deserialize)]
pub(super) struct CheckLimits {
    pub files: Vec<FileSize>,
    pub limits: Limits,
}

#[derive(Deserialize)]
pub(super) struct FileSize {
    pub size: u64,
    pub mime: String,
}

#[derive(Deserialize)]
pub(super) struct Limits {
    photos: u64,
    files: u64,
    files_bytes: Option<u64>,
    photo_bytes: Option<u64>,
    photo_side: Option<u64>,
}

impl From<Limits> for chat_files::Limits {
    fn from(
        Limits {
            photos,
            files,
            files_bytes,
            photo_bytes,
            photo_side,
        }: Limits,
    ) -> Self {
        Self {
            photos,
            files,
            files_bytes,
            photo_bytes,
            photo_side,
        }
    }
}
