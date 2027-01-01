//! A sentence of the shared crates in the pieces that the app draws. It's the same for a fault, a notice and an approval page.

use sentences::{Of, Piece, Sentence, TimeForm};
use serde_json::Value;

use crate::say::{Say, enums, members, object, words};

impl Say for Sentence {
    fn say(&self) -> Value {
        let Self { language, pieces } = self;
        let language = &language.tag();
        members!(language, pieces)
    }
}

words! {
    Of {
        Fonso => "fonso",
        Computer => "computer",
        Project => "project",
        Provider => "provider",
        Program => "program",
        Module => "module",
        Model => "model",
        Other => "other",
        Workspace => "workspace",
        Plugin => "plugin",
        Address => "address",
    }
    TimeForm {
        Moment => "moment",
        Day => "day",
        Left => "left",
        Clock => "clock",
    }
}

enums! {
    Piece {
        Self::Words(text) => "words" (text),
        Self::Name { text, of, id } => "name" (text, of, id),
        Self::Quote { text, from } => "quote" (text, from),
        Self::Count(count) => "count" (count),
        Self::Size(bytes) => "size" (bytes),
        Self::Money { nanos, currency } => "money" (nanos, currency),
        Self::Time { at, form } => "time" (at, form),
        Self::Countdown { until } => "countdown" (until),
        Self::Duration(milliseconds) => "duration" (milliseconds),
    }
}
