//! Bytes inside of JSON: standard base64 with padding, which is how Swift's `Codable` writes and reads `Data`.

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::{Deserialize, Deserializer, de::Error as _};
use serde_json::Value;

use crate::say::Say;

pub(crate) struct Bytes(pub Vec<u8>);

impl<'de> Deserialize<'de> for Bytes {
    fn deserialize<D: Deserializer<'de>>(input: D) -> Result<Self, D::Error> {
        // Owned, because Swift writes the slash of base64 as `\/`, and then the text can't be borrowed.
        let text = String::deserialize(input)?;
        STANDARD.decode(text).map(Self).map_err(D::Error::custom)
    }
}

impl Say for Bytes {
    fn say(&self) -> Value {
        STANDARD.encode(&self.0).into()
    }
}
