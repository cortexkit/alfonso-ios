//! Common request boundary for stateful page rules. Refusals never include request values or panic text.

use serde::{Deserialize, Deserializer, de::DeserializeOwned};
use serde_json::{Value, json};
use service_answers::Why;

use crate::{Reply, approval::private_turn, bytes::Bytes, say::Say};

#[derive(Clone, Copy)]
pub(crate) struct BadRequest(pub &'static str);

fn refused(why: Value) -> Reply {
    Reply::new(json!({"refused": why}).to_string())
}

pub(crate) fn bad_request(part: &'static str) -> Reply {
    refused(json!({"bad_request": {"part": part}}))
}

fn success(value: Value) -> Reply {
    Reply::new(json!({"ok": value}).to_string())
}

fn read<T: DeserializeOwned>(request: &[u8]) -> Result<T, BadRequest> {
    serde_json::from_slice(request).map_err(|_| BadRequest("request"))
}

pub(crate) fn start<S, T: DeserializeOwned>(
    request: &[u8],
    make: impl FnOnce(T) -> (S, Value),
) -> (Option<S>, Reply) {
    match private_turn(|| {
        let (live, turn) = make(read(request)?);
        Ok::<_, BadRequest>((live, success(turn)))
    }) {
        Ok(Ok((live, reply))) => (Some(live), reply),
        Ok(Err(BadRequest(part))) => (None, bad_request(part)),
        Err(_) => (None, refused(json!({"panicked": {}}))),
    }
}

pub(crate) fn run<S, T: DeserializeOwned>(
    state: &mut Option<S>,
    request: &[u8],
    call: impl FnOnce(&mut S, T) -> Result<Value, BadRequest>,
) -> Reply {
    let Some(live) = state else {
        return refused(json!({"ended": {}}));
    };
    match private_turn(|| call(live, read(request)?).map(success)) {
        Ok(Ok(reply)) => reply,
        Ok(Err(BadRequest(part))) => bad_request(part),
        Err(_) => {
            *state = None;
            refused(json!({"panicked": {}}))
        }
    }
}

macro_rules! page_handle {
    ($handle:ident, $new:ident, $handle_event:ident, $free:ident) => {
        crate::rules_handle::page_handle!(@endpoints $handle, $new, $handle_event, $free);
    };
    ($handle:ident, $new:ident, $handle_event:ident, $ask:ident, $free:ident) => {
        crate::rules_handle::page_handle!(
            $handle,
            $new,
            $handle_event,
            $ask,
            $free,
            |live, request| Ok(live.ask(request))
        );
    };
    ($handle:ident, $new:ident, $handle_event:ident, $ask:ident, $free:ident, $question:expr) => {
        crate::rules_handle::page_handle!(@endpoints $handle, $new, $handle_event, $free, $ask, $question);
    };
    (@endpoints $handle:ident, $new:ident, $handle_event:ident, $free:ident $(, $ask:ident, $question:expr)?) => {
        /// A stateful rules handle. Calls must be serialized; a panic makes it unusable.
        pub struct $handle(Option<Live>);

        /// Starts the rules and returns their first turn, or returns NULL on refusal.
        ///
        /// # Safety
        /// `request` is NULL or points to `len` readable bytes; `reply` points to writable memory for a [`Reply`].
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $new(
            request: *const u8,
            len: usize,
            reply: *mut Reply,
        ) -> *mut $handle {
            // SAFETY: the caller promises the pointers for this call.
            let (live, says) =
                crate::rules_handle::start(unsafe { crate::input(request, len) }, Live::new);
            unsafe { reply.write(says) };
            live.map_or(std::ptr::null_mut(), |live| {
                Box::into_raw(Box::new($handle(Some(live))))
            })
        }

        /// Takes one event. An invalid request changes nothing.
        ///
        /// # Safety
        /// `rules` is NULL or exclusively borrowed from the constructor; the other pointers follow the constructor.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $handle_event(
            rules: *mut $handle,
            request: *const u8,
            len: usize,
            reply: *mut Reply,
        ) {
            // SAFETY: the caller promises the pointers for this call.
            unsafe { with_request(rules, request, len, reply, Live::handle) };
        }

        $(
        /// Reads the rules without advancing them or taking work out of a turn.
        ///
        /// # Safety
        /// `rules` is NULL or exclusively borrowed from the constructor; the other pointers follow the constructor.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $ask(
            rules: *mut $handle,
            request: *const u8,
            len: usize,
            reply: *mut Reply,
        ) {
            // SAFETY: the caller promises the pointers for this call.
            unsafe { with_request(rules, request, len, reply, $question) };
        }
        )?

        unsafe fn with_request<T: serde::de::DeserializeOwned>(
            rules: *mut $handle,
            request: *const u8,
            len: usize,
            reply: *mut Reply,
            call: impl FnOnce(&mut Live, T) -> Result<Value, BadRequest>,
        ) {
            // SAFETY: the caller promises the pointers for this call.
            let says = match unsafe { rules.as_mut() } {
                Some(rules) => crate::rules_handle::run(
                    &mut rules.0,
                    unsafe { crate::input(request, len) },
                    call,
                ),
                None => crate::rules_handle::bad_request("rules"),
            };
            unsafe { reply.write(says) };
        }

        /// Releases the handle. NULL is allowed.
        ///
        /// # Safety
        /// A non-NULL `rules` must be a live allocation from the constructor, not freed or in use by another call.
        #[unsafe(no_mangle)]
        pub unsafe extern "C" fn $free(rules: *mut $handle) {
            if !rules.is_null() {
                // SAFETY: the caller gives back the handle's unique ownership.
                drop(unsafe { Box::from_raw(rules) });
            }
        }
    };
}

pub(crate) use page_handle;

#[derive(Default)]
pub(crate) struct Numbers(u64);

impl Numbers {
    pub(crate) fn next(&mut self) -> u64 {
        self.0 = self.0.checked_add(1).expect("rules id space exhausted");
        self.0
    }

    pub(crate) fn current<T: Copy + Eq>(&mut self, slot: &mut Option<(u64, T)>, id: Option<T>) {
        if slot.map(|(_, id)| id) != id {
            *slot = id.map(|id| (self.next(), id));
        }
    }
}

/// The reason that a computer gave beside its code, from the bytes of the refusal's `detail`. One that can't be read is none, because a
/// reason only explains.
#[derive(Default)]
pub(crate) struct Detail(pub(crate) Option<Why>);

impl<'de> Deserialize<'de> for Detail {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        let detail = Option::<Bytes>::deserialize(from)?;
        Ok(Self(detail.and_then(|one| Why::of_detail(&one.0))))
    }
}

/// How a reading has ended.
#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(crate) enum ReadEnd {
    Answer {
        body: Bytes,
    },
    Refused {
        code: String,
        #[serde(default)]
        detail: Detail,
    },
    NoAnswer {},
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
pub(crate) enum CallEnd {
    Answer {
        body: Bytes,
    },
    Refused {
        code: String,
        #[serde(default)]
        detail: Detail,
    },
    NotSent {},
    NotKnown {},
}

macro_rules! read_ends {
    ($phone:ident) => {
        impl<'a> From<&'a ReadEnd> for $phone::Came<'a> {
            fn from(value: &'a ReadEnd) -> Self {
                match value {
                    ReadEnd::Answer { body } => Self::Answer(&body.0),
                    ReadEnd::Refused { code, detail } => Self::Refused(code, detail.0.as_ref()),
                    ReadEnd::NoAnswer {} => Self::NoAnswer,
                }
            }
        }
    };
}

macro_rules! call_ends {
    ($phone:ident) => {
        impl<'a> From<&'a CallEnd> for $phone::End<'a> {
            fn from(value: &'a CallEnd) -> Self {
                match value {
                    CallEnd::Answer { body } => Self::Answer(&body.0),
                    CallEnd::Refused { code, detail } => Self::Refused(code, detail.0.as_ref()),
                    CallEnd::NotSent {} => Self::NotSent,
                    CallEnd::NotKnown {} => Self::NotKnown,
                }
            }
        }
    };
}

pub(crate) use {call_ends, read_ends};

pub(crate) mod restore;

/// The JSON of the reason as the computer wrote it. The app puts it into words with `causes_tell`.
impl Say for Why {
    fn say(&self) -> Value {
        self.json().into()
    }
}

#[cfg(test)]
pub(crate) mod tests;
