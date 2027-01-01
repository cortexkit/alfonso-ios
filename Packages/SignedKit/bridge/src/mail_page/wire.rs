//! Everything the app says. Answer bodies and edited text are handed to Mail without interpretation.

use mail_page::{
    Computer, Event, Lost, Part, Watched,
    facts::{Field, Fonso},
};
use serde::Deserialize;

use crate::approval_standing::Standing;

use super::keys::{Key, Keys};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct FonsoSays {
    id: String,
    name: String,
}

impl From<FonsoSays> for Fonso {
    fn from(FonsoSays { id, name }: FonsoSays) -> Self {
        Self {
            id,
            name: name.into(),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ComputerSays {
    key: String,
    name: String,
    answers: bool,
    parts: Vec<PartSays>,
    signs_in: bool,
}

impl From<ComputerSays> for Computer {
    fn from(
        ComputerSays {
            key,
            name,
            answers,
            parts,
            signs_in,
        }: ComputerSays,
    ) -> Self {
        Self {
            key,
            name: name.into(),
            answers,
            parts: parts.into_iter().map(Into::into).collect(),
            signs_in,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PartSays {
    id: String,
    operations: Vec<String>,
    features: Vec<String>,
}

impl From<PartSays> for Part {
    fn from(
        PartSays {
            id,
            operations,
            features,
        }: PartSays,
    ) -> Self {
        Self {
            id,
            operations,
            features,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum FieldSays {
    From,
    Subject,
}

impl From<FieldSays> for Field {
    fn from(field: FieldSays) -> Self {
        match field {
            FieldSays::From => Self::From,
            FieldSays::Subject => Self::Subject,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Answer {
    Body { text: String },
    NotSent {},
    MayHaveArrived {},
}

impl From<Answer> for Result<Vec<u8>, Lost> {
    fn from(answer: Answer) -> Self {
        match answer {
            Answer::Body { text } => Ok(text.into_bytes()),
            Answer::NotSent {} => Err(Lost::NotSent),
            Answer::MayHaveArrived {} => Err(Lost::MayHaveArrived),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Changed {
    New { number: u64 },
    Ended { number: u64 },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(super) enum Happened {
    Computers {
        computers: Vec<ComputerSays>,
    },
    Home {
        computer: Option<String>,
    },
    Named {
        agents: Vec<FonsoSays>,
    },
    Standing {
        computer: String,
        standing: Standing,
    },
    Kept {
        text: Option<String>,
    },
    Opened {},
    Back {},
    Closed {},
    Woke {},
    Online {},
    Answer {
        number: u64,
        answer: Answer,
    },
    Changed {
        watch: Changed,
    },
    Pressed {
        button: u64,
    },
    Picked {
        address: u64,
    },
    Searched {
        text: String,
    },
    Touching {
        touches: bool,
    },
    AddRule {
        field: FieldSays,
    },
    RemoveRule {
        field: FieldSays,
    },
    TypedFrom {
        text: String,
    },
    EndedFrom {},
    RemoveFrom {
        address: String,
    },
    TypedSubject {
        text: String,
    },
    SawEnd {
        boxes: u64,
    },
}

impl Happened {
    /// Unknown numbers, including a number for a different kind of key, do nothing.
    pub(super) fn read(self, keys: &Keys) -> Option<Event> {
        Some(match self {
            Self::Computers { computers } => {
                Event::Computers(computers.into_iter().map(Into::into).collect())
            }
            Self::Home { computer } => Event::Home(computer),
            Self::Named { agents } => Event::Named {
                agents: agents.into_iter().map(Into::into).collect(),
            },
            Self::Standing { computer, standing } => Event::Standing {
                computer,
                standing: standing.into(),
            },
            Self::Kept { text } => Event::Kept(text),
            Self::Opened {} => Event::Opened,
            Self::Back {} => Event::Back,
            Self::Closed {} => Event::Closed,
            Self::Woke {} => Event::Woke,
            Self::Online {} => Event::Online,
            Self::Answer { number, answer } => Event::Answer {
                number,
                answer: answer.into(),
            },
            Self::Changed { watch } => Event::Changed(match watch {
                Changed::New { number } => Watched::New(number),
                Changed::Ended { number } => Watched::Ended(number),
            }),
            Self::Pressed { button } => match keys.key(button)? {
                Key::Button(key) => Event::Pressed(key),
                _ => return None,
            },
            Self::Picked { address } => match keys.key(address)? {
                Key::Address(key) => Event::Picked(key),
                _ => return None,
            },
            Self::Searched { text } => Event::Searched(text),
            Self::Touching { touches } => Event::Touching(touches),
            Self::AddRule { field } => Event::AddRule(field.into()),
            Self::RemoveRule { field } => Event::RemoveRule(field.into()),
            Self::TypedFrom { text } => Event::TypedFrom(text),
            Self::EndedFrom {} => Event::EndedFrom,
            Self::RemoveFrom { address } => Event::RemoveFrom(address),
            Self::TypedSubject { text } => Event::TypedSubject(text),
            Self::SawEnd { boxes } => match keys.key(boxes)? {
                Key::Boxes(key) => Event::SawEnd(key),
                _ => return None,
            },
        })
    }
}
