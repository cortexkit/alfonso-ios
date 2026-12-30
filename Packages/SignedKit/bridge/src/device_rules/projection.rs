use computer_devices::{ActionKey, Call, Ticket};
use devices_page::{Button, Icon, Link, Question, Rename, Row, Section};
use serde_json::{Value, json};

use crate::say::{Say, members, object, structs, words};

use super::fresh;

#[derive(Default)]
pub(super) struct Display {
    section: Option<Section>,
    keys: Vec<(u64, ActionKey)>,
}

impl Display {
    pub fn invalidate(&mut self) {
        self.keys.clear();
    }

    pub fn key(&self, number: u64) -> Option<ActionKey> {
        self.keys
            .iter()
            .find(|(id, _)| *id == number)
            .map(|(_, key)| *key)
    }

    pub fn project(&mut self, section: Option<Section>) -> Value {
        if self.section != section {
            self.invalidate();
        }
        self.section = section;
        let Some(Section {
            title,
            rename,
            rows,
            links,
            lines,
        }) = &self.section
        else {
            return Value::Null;
        };
        let mut button = |button: &Option<Button>| {
            button.as_ref().map(|Button { label, key }| {
                let key = key.map(|key| {
                    if let Some((number, _)) = self.keys.iter().find(|(_, old)| *old == key) {
                        return *number;
                    }
                    let number = fresh();
                    self.keys.push((number, key));
                    number
                });
                json!({"label": label.say(), "key": key})
            })
        };
        let rename = rename.as_ref().map(|Rename { label, name, main, no_name, button: control, why, ask, text, save, cancel }| {
            json!({"label": label.say(), "name": name, "main": main.say(), "no_name": no_name.say(), "button": button(control),
                "why": why.say(), "ask": ask.say(), "text": text.say(), "save": save.say(), "cancel": cancel.say()})
        });
        let rows: Vec<_> = rows.iter().map(|Row { id, icon, name, details, button: control, why }| {
            json!({"id": id, "icon": icon.say(), "name": name.say(), "details": details.say(),
                "button": button(control), "why": why.say()})
        }).collect();
        let links: Vec<_> = links.iter().map(|Link { id: (left, right), text, button: control, why }| {
            json!({"left": left, "right": right, "text": text.say(), "button": button(control), "why": why.say()})
        }).collect();
        json!({"title": title.say(), "rename": rename, "rows": rows, "links": links, "lines": lines.say()})
    }
}

words! { Icon { Computer => "computer", Phone => "phone", Unknown => "unknown", } }
structs! { Question { title, texts, yes, no } }

impl Say for Ticket {
    fn say(&self) -> Value {
        json!({"number": self.sequence(), "session": self.session().0 as u64})
    }
}

impl Say for Call {
    fn say(&self) -> Value {
        let Call {
            ticket,
            method,
            params,
        } = self;
        json!({"ticket": ticket.say(), "method": method.as_str(), "params": params.to_string()})
    }
}
