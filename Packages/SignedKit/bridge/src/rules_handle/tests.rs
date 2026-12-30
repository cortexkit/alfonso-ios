use std::{path::Path, ptr};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};

use crate::{Reply, input, signed_kit_free_reply};

type Request<T> = unsafe extern "C" fn(*mut T, *const u8, usize, *mut Reply);

pub(crate) struct Core<T> {
    pub ptr: *mut T,
    send: Request<T>,
    ask: Request<T>,
    free: unsafe extern "C" fn(*mut T),
}

impl<T> Core<T> {
    pub(crate) fn new(
        request: &[u8],
        make: unsafe extern "C" fn(*const u8, usize, *mut Reply) -> *mut T,
        send: Request<T>,
        ask: Request<T>,
        free: unsafe extern "C" fn(*mut T),
    ) -> (Self, Value) {
        let mut reply = empty_reply();
        let ptr = unsafe { make(request.as_ptr(), request.len(), &mut reply) };
        assert!(!ptr.is_null());
        (
            Self {
                ptr,
                send,
                ask,
                free,
            },
            ok(unpack(reply)),
        )
    }

    fn call(&mut self, call: Request<T>, request: &[u8]) -> Value {
        let mut reply = empty_reply();
        unsafe { call(self.ptr, request.as_ptr(), request.len(), &mut reply) };
        unpack(reply)
    }

    pub(crate) fn raw(&mut self, request: &[u8]) -> Value {
        self.call(self.send, request)
    }
    pub(crate) fn send(&mut self, event: Value) -> Value {
        self.raw(event.to_string().as_bytes())
    }
    pub(crate) fn handle(&mut self, event: Value) -> Value {
        ok(self.send(event))
    }
    pub(crate) fn raw_ask(&mut self, question: Value) -> Value {
        self.call(self.ask, question.to_string().as_bytes())
    }
    pub(crate) fn ask(&mut self, question: Value) -> Value {
        ok(self.raw_ask(question))
    }
}

impl<T> Drop for Core<T> {
    fn drop(&mut self) {
        unsafe { (self.free)(self.ptr) }
    }
}

fn empty_reply() -> Reply {
    Reply {
        bytes: ptr::null_mut(),
        len: 0,
    }
}

pub(crate) fn unpack(mut reply: Reply) -> Value {
    let value = serde_json::from_slice(unsafe { input(reply.bytes, reply.len) }).unwrap();
    unsafe { signed_kit_free_reply(&mut reply) };
    value
}

fn ok(mut reply: Value) -> Value {
    assert!(
        reply.get("ok").is_some(),
        "expected a successful bridge reply"
    );
    reply["ok"].take()
}

pub(crate) fn sample(path: &str) -> Value {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../AlfonsoTests/Fixtures")
        .join(path);
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

pub(crate) fn answer(body: &Value) -> Value {
    json!({"answer": {"body": STANDARD.encode(body.to_string().as_bytes())}})
}

/// How a request ends that a computer refuses and says why, and the reason as it has to come out again.
pub(crate) fn refusal_with_a_reason(code: &str) -> (Value, String) {
    let causes = r#"[{"module":"cingulate","code":"disk_full","group":"disk"}]"#;
    let detail = STANDARD.encode(format!(r#"{{"causes": {causes}}}"#));
    (
        json!({"refused": {"code": code, "detail": detail}}),
        causes.into(),
    )
}

pub(crate) fn fixture(area: &str, actual: Value) {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("fixtures")
        .join(area)
        .join("replies.json");
    if std::env::var_os("WRITE_RULES_FIXTURES").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(
            &path,
            format!("{}\n", serde_json::to_string_pretty(&actual).unwrap()),
        )
        .unwrap();
    }
    let expected: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    assert_eq!(actual, expected);
}

pub(crate) fn restore_words() -> Value {
    json!({"computer": "Studio", "names": {"computers": {}, "fonsos": {}, "projects": {}, "providers": {}, "modules": {}}})
}
