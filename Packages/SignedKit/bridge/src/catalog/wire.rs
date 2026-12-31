use std::{collections::BTreeSet, sync::Arc};

use phone_catalog as catalog;
use phone_install as install;
use serde::{Deserialize, Deserializer, de::Error as _};

use crate::bytes::Bytes;

#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Now {
    pub steady: i64,
    pub real: i64,
    pub lasting: i64,
}

impl From<Now> for catalog::Now {
    fn from(now: Now) -> Self {
        Self {
            steady: now.steady,
            real: now.real,
        }
    }
}

impl From<Now> for install::Now {
    fn from(now: Now) -> Self {
        Self {
            steady: now.steady,
            real: now.real,
            lasting: now.lasting,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    pub now: Now,
    #[serde(default)]
    pub app: App,
    #[serde(deserialize_with = "computers")]
    pub computers: Vec<Computer>,
    pub lists: Vec<StoredList>,
    #[serde(deserialize_with = "records")]
    pub records: Vec<StoredRecord>,
}

#[derive(Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct App {
    languages: Vec<String>,
    device: Device,
    #[serde(default)]
    check: Check,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Check {
    FaceId,
    TouchId,
    #[default]
    ScreenLock,
    /// The button wears the sign of the check, so its words don't name it.
    Sign,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Device {
    #[default]
    Iphone,
    Ipad,
}

impl App {
    pub fn words(&self) -> package_words::App<'_> {
        package_words::App {
            language: sentences::Language::choose(&self.languages),
            device: match self.device {
                Device::Iphone => package_words::Device::IPhone,
                Device::Ipad => package_words::Device::IPad,
            },
            check: match self.check {
                Check::FaceId => package_words::CheckBy::FaceId,
                Check::TouchId => package_words::CheckBy::TouchId,
                Check::ScreenLock => package_words::CheckBy::ScreenLock,
                Check::Sign => package_words::CheckBy::Icon,
            },
            computer: &|_| None,
            fonso: &|_| None,
            project: &|_| None,
            workspace: &|_| None,
            provider: &|_| None,
            saved: &|_| None,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Question {
    List { now: Now },
    Shelf { code: String, now: Now },
    Rows { numbers: Vec<u64> },
    Package { key: Key, now: Now },
    UnderWay { key: Key },
    Sheet { now: Now },
    Review { now: Now },
    Needs { now: Now },
    Text { id: u64, offset: usize },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct StoredList {
    pub name: String,
    pub bytes: Bytes,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct StoredRecord {
    pub key: String,
    pub record: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Computer {
    pub key: String,
    pub name: Arc<str>,
    pub machine: Option<Arc<str>>,
    #[serde(default)]
    pub modules: Vec<Named>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Named {
    pub id: Arc<str>,
    pub name: Arc<str>,
}

impl From<Computer> for catalog::Computer {
    fn from(computer: Computer) -> Self {
        Self {
            key: computer.key.into(),
            name: computer.name,
            machine: computer.machine,
            modules: computer
                .modules
                .into_iter()
                .map(|one| (one.id, one.name))
                .collect(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Request {
    pub now: Now,
    pub event: Event,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Event {
    Computers {
        #[serde(deserialize_with = "computers")]
        computers: Vec<Computer>,
    },
    Names {
        fonsos: Vec<Named>,
        projects: Vec<Named>,
    },
    SessionUp {
        computer: String,
    },
    SessionDown {
        computer: String,
    },
    Offers {
        computer: String,
        review: bool,
        switch: bool,
    },
    Opens {},
    Closes {},
    TryAgain {},
    Looks {
        filter: Filter,
        search: String,
        top: Option<Key>,
    },
    MustRead {
        computer: String,
    },
    Restore {
        name: String,
        bytes: Bytes,
    },
    Fetched {
        id: u64,
        end: FetchEnd,
    },
    Heard {
        id: u64,
        end: ReadEnd,
        asked: i64,
        clock_ahead: Option<i64>,
    },
    Noticed {
        id: u64,
        body: Bytes,
    },
    WatchEnded {
        id: u64,
    },
    TapSwitch {
        seen: u64,
        on: bool,
        request_key: String,
    },
    Ended {
        id: u64,
        end: CallEnd,
    },
    PackageOpens {
        key: Key,
    },
    PackageCloses {
        key: Key,
    },
    Open {
        key: Key,
        version: u64,
        command: Command,
    },
    CloseSheet {},
    Yes {
        version: u64,
        choices: u64,
        review: String,
        digest: String,
        key: String,
    },
    Choose {
        version: u64,
        list: String,
        choice: String,
        on: bool,
    },
    TickAccess {
        version: u64,
        package: String,
        on: bool,
    },
    RowsWereRead {
        id: u64,
    },
    ReadTicksAgain {},
    CheckAgain {},
    OpenSource {
        version: u64,
        package: String,
    },
    OpenFiles {
        version: u64,
        package: String,
    },
    ReadAgain {},
    CloseText {},
    Signing {
        computer: String,
        #[serde(deserialize_with = "crate::approval::read_place")]
        place: install::phone_signed::Place,
        #[serde(deserialize_with = "crate::approval::read_signing_here")]
        signing: install::SigningHere,
    },
    Signed {
        id: u64,
        #[serde(deserialize_with = "crate::approval::read_sign_end")]
        end: install::SignEnd,
    },
    Found {
        key: String,
        bytes: Option<Bytes>,
    },
    Kept {
        key: String,
    },
    NotKept {
        key: String,
    },
    Tick {},
}

// The crate's key deserializer also serves disk reads, where extra fields may be from a later writer.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Key {
    kind: Arc<str>,
    name: Arc<str>,
}

impl From<Key> for catalog::PackageId {
    fn from(key: Key) -> Self {
        Self {
            kind: key.kind,
            name: key.name,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Command {
    Button {},
    Approval { computer: String },
    UnderWay { computer: String, change: Change },
}

#[derive(Clone, Copy, PartialEq, Eq, Deserialize, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Change {
    Add,
    Update,
    ApproveHere,
}

impl From<&install::What> for Change {
    fn from(what: &install::What) -> Self {
        match what {
            install::What::Add => Self::Add,
            install::What::Update { from: _ } => Self::Update,
            install::What::ApproveHere => Self::ApproveHere,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Filter {
    All,
    Plugins,
    Skills,
    Flows,
    Personas,
    MemoryPacks,
    Abilities,
}

impl From<Filter> for catalog::Filter {
    fn from(filter: Filter) -> Self {
        match filter {
            Filter::All => Self::All,
            Filter::Plugins => Self::Plugins,
            Filter::Skills => Self::Skills,
            Filter::Flows => Self::Flows,
            Filter::Personas => Self::Personas,
            Filter::MemoryPacks => Self::MemoryPacks,
            Filter::Abilities => Self::Abilities,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum FetchEnd {
    Answer { status: u16, body: Bytes },
    NoAnswer {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum ReadEnd {
    Answer { body: Bytes },
    Refused { code: String, detail: Option<Bytes> },
    NoAnswer {},
}

impl From<ReadEnd> for catalog::Came {
    fn from(end: ReadEnd) -> Self {
        match end {
            ReadEnd::Answer { body } => Self::Answer(catalog::Body(body.0)),
            ReadEnd::Refused { code, .. } => Self::Refused(code),
            ReadEnd::NoAnswer {} => Self::NoAnswer,
        }
    }
}

impl From<ReadEnd> for install::Reply {
    fn from(end: ReadEnd) -> Self {
        match end {
            ReadEnd::Answer { body } => Self::Answered(body.0),
            ReadEnd::Refused { code, detail } => Self::Refused {
                code,
                detail: detail.map(|bytes| bytes.0),
            },
            ReadEnd::NoAnswer {} => Self::NoAnswer,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum CallEnd {
    Answer { body: Bytes },
    Refused { code: String, detail: Option<Bytes> },
    NotSent {},
    NotKnown {},
    NotStored {},
    Done {},
}

impl From<CallEnd> for install::Ended {
    fn from(end: CallEnd) -> Self {
        match end {
            CallEnd::Answer { body } => Self::Answered(body.0),
            CallEnd::Refused { code, detail } => Self::Refused {
                code,
                detail: detail.map(|bytes| bytes.0),
            },
            CallEnd::NotSent {} => Self::NotSent,
            CallEnd::NotKnown {} => Self::NotKnown,
            CallEnd::NotStored {} => Self::NotStored,
            CallEnd::Done {} => Self::Done,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct StoreQuestion {
    pub name: String,
}

fn computers<'de, D: Deserializer<'de>>(input: D) -> Result<Vec<Computer>, D::Error> {
    unique(input, |computer: &Computer| &computer.key)
}

fn records<'de, D: Deserializer<'de>>(input: D) -> Result<Vec<StoredRecord>, D::Error> {
    unique(input, |record: &StoredRecord| &record.key)
}

fn unique<'de, T: Deserialize<'de>, D: Deserializer<'de>>(
    input: D,
    key: impl Fn(&T) -> &str,
) -> Result<Vec<T>, D::Error> {
    let items = Vec::deserialize(input)?;
    let mut keys = BTreeSet::new();
    if items.iter().all(|item| keys.insert(key(item))) {
        Ok(items)
    } else {
        Err(D::Error::custom("a key occurs twice"))
    }
}
