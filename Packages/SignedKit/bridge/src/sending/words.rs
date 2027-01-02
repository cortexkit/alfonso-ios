use std::collections::BTreeMap;

use chat_outbox::{ComputerId, FonsoId, Message, Room, Shows, State, To, Why};
use outbox_words::{Device, Help, Language, Names, Says};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::say::Say;

use super::say::command_word;

#[derive(Deserialize)]
pub(super) struct Around {
    languages: Vec<String>,
    device: DeviceSays,
    is_offline: bool,
    #[serde(default)]
    computers: BTreeMap<ComputerId, String>,
    #[serde(default)]
    fonsos: BTreeMap<FonsoId, String>,
    #[serde(default)]
    rooms: Vec<NamedRoom>,
    #[serde(default)]
    models: Vec<NamedModel>,
    fonso_is_on: Option<ComputerId>,
    this_computer: Option<ComputerId>,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum DeviceSays {
    AndroidPhone,
    Iphone,
    Ipad,
    Computer,
}

#[derive(Deserialize)]
struct NamedRoom {
    room: Room,
    name: String,
}

#[derive(Deserialize)]
struct NamedModel {
    provider: String,
    model: String,
    name: String,
}

impl Names for Around {
    fn fonso(&self, id: &FonsoId) -> Option<String> {
        self.fonsos.get(id).cloned()
    }

    fn computer(&self, id: &ComputerId) -> Option<String> {
        self.computers.get(id).cloned()
    }

    fn room(&self, room: &Room) -> Option<String> {
        self.rooms
            .iter()
            .find(|named| named.room == *room)
            .map(|named| named.name.clone())
    }

    fn model(&self, provider: &str, model: &str) -> Option<String> {
        self.models
            .iter()
            .find(|named| named.provider == provider && named.model == model)
            .map(|named| named.name.clone())
    }

    fn is_here(&self, id: &ComputerId) -> bool {
        self.this_computer.as_ref() == Some(id)
    }
}

impl Around {
    fn context<'a>(&'a self, known: Option<&'a ComputerId>) -> outbox_words::Around<'a> {
        outbox_words::Around {
            language: Language::choose(&self.languages),
            device: match self.device {
                DeviceSays::AndroidPhone => Device::AndroidPhone,
                DeviceSays::Iphone => Device::IPhone,
                DeviceSays::Ipad => Device::IPad,
                DeviceSays::Computer => Device::Computer,
            },
            is_offline: self.is_offline,
            names: self,
            fonso_is_on: self.fonso_is_on.as_ref().or(known),
        }
    }

    pub fn message(&self, message: &Message, known: Option<&ComputerId>) -> Value {
        let around = self.context(known);
        let words = outbox_words::message(&message.state, &message.to, &around);
        let buttons = outbox_words::buttons(&message.offers, around.language)
            .into_iter()
            .map(|(command, label)| json!({"command": command_word(command), "label": label.say()}))
            .collect();
        say(words.as_ref(), buttons)
    }

    pub fn entry(&self, shows: Shows, to: &To, known: Option<&ComputerId>) -> Option<Value> {
        let around = self.context(known);
        let words = match shows {
            // It waits for its turn only, and nothing has to be said about that.
            Shows::Waits { awaits } => outbox_words::held(&awaits?, to, &around),
            Shows::Refused(unsent) => outbox_words::unsent(&unsent, to, &around),
            // The same title as for a message that this phone holds. Its text says that the message goes away once it has arrived, and an
            // entry of the chat's list doesn't.
            Shows::Unknown => {
                let stopped = State::Stopped {
                    why: Why::MayHaveArrived,
                    code: None,
                    since: 0,
                    causes: None,
                    account_reset_at_ms: None,
                };
                let mut says = outbox_words::message(&stopped, to, &around)?;
                says.text = None;
                says
            }
            _ => return None,
        };
        Some(say(Some(&words), Vec::new()))
    }
}

fn say(words: Option<&Says>, buttons: Vec<Value>) -> Value {
    json!({"title": words.map(|words| words.title.say()),
           "text": words.and_then(|words| words.text.as_ref()).map(Say::say),
           "help": words.and_then(|words| words.helps.as_ref()).map(help),
           "details": words.and_then(|words| words.details.as_ref()),
           "buttons": buttons})
}

fn help(help: &Help) -> Value {
    match help {
        Help::Step(step) => json!({"step": {"step": step.say()}}),
        Help::Models => json!({"models": {}}),
        Help::InstallProgram(program) => json!({"install_program": {"program": program}}),
        Help::SwitchProgramOn(program) => json!({"switch_program_on": {"program": program}}),
        Help::ChooseFolder(path) => json!({"choose_folder": {"path": path}}),
        Help::AllowProjectFiles => json!({"allow_project_files": {}}),
    }
}
