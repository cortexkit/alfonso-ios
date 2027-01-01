use remove_computer::{
    Button, Card, Do, Entry, KeyNames, KeyPage, KeyRow, KeysLeft, Page, Press, Roster,
};
use serde_json::Value;

use crate::say::{Say, enums, members, object, structs, words};

structs! {
    Button { press, label, works }
    Page { title, text, cards, lines, button, close }
    Entry { roster, id }
    KeyRow { name, kind, changed, state }
    KeyNames { rows, more, incomplete, open }
    KeyPage { title, text, rows, incomplete, delete }
    KeysLeft { title, text }
}

enums! {
    Card {
        Self::List { title, points } => "list" (title, points),
        Self::Lost(title) => "lost" (title),
        Self::Others { title, text, remove } => "others" (title, text, remove),
        Self::Keys { title, text, names, open } => "keys" (title, text, names, open),
    }
    Do {
        Self::MakeKey { number } => "make_key" (number),
        Self::Ask { number, body } => "ask" (number, body),
        Self::Sign { number, challenge } => "sign" (number, challenge),
        Self::Send { number, body } => "send" (number, body),
    }
}

words! {
    Press { Remove => "remove", TryAgain => "try_again", }
    Roster { Devices => "devices", Keys => "keys", }
}
