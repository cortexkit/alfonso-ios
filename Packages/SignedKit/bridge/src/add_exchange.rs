//! The phone's side of the exchange with a new computer that shows a code. `cortexkit-add-computer` does all of it; this hands its steps
//! over one by one and keeps what stands between them, so the app never holds the code or a key.
//!
//! The handle is made of `{typed}` or `{scanned}`, what the person has typed or the camera has read, and says `{"finder": digits}`: the four
//! digits to look the request up with. The steps after that are events, and each can be taken once:
//!
//! | Event | Says |
//! |---|---|
//! | `{"begin": {request, m0}}` | `{"send": {"message"}}` |
//! | `{"read": {m2}}` | `{"question": {"about", "challenge"}}`: what the new computer says about itself, and what App Attest proves |
//! | `{"prepare": {…}}` | `{"to_sign": {"text"}}`, or `null` when no other computer is to hear of it. Can be repeated |
//! | `{"approve": {}}` | `{"send": {"message"}}`: the decision, exactly as it was prepared last |
//! | `{"decline": {}}` | `{"send": {"message"}}` |
//! | `{"receipt": {m4}}` | `{"stored": {}}` or `{"not_stored": {"reason"}}` |
//!
//! Any step can say `{"failed": {"why"}}` instead. The exchange is over then, and the person needs another code. An event that isn't the next
//! step is a bad request and changes nothing.
//!
//! Questions: `{"run": {m0}}` is the exchange's own id, to be counted before `begin`; and after a receipt that says `stored`,
//! `{"statements": {signature}}` is what the other computers get, with the signature over `to_sign`.

use std::mem::replace;

use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use cortexkit_add_computer::{
    Account, Approval, Approver, ApproverClass, ApprovingDevice, AwaitPerson, AwaitReceipt,
    Entered, Error, NotStoredReason, PairedComputer, PreparedStatement, Proof, Receipt, Recipient,
    Statement, StatementEntry, clean_name, run_of, write_statements,
};
use p256::ecdsa::Signature;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    Reply,
    bytes::Bytes,
    rules_handle::{BadRequest, page_handle},
    say::Say,
};

/// How long the other computers may take a statement for the first time, in milliseconds: one that was off for days still hears of it.
const STATEMENT_LIVES: u64 = 7 * 24 * 60 * 60 * 1_000;
/// After how long the other computers let one in that isn't in this phone's network.
const FAR_WAITS: u64 = 600_000;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Start {
    Typed(String),
    Scanned(String),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Step {
    Begin { request: String, m0: Bytes },
    Read { m2: Bytes },
    Prepare(Box<Decision>),
    Approve {},
    Decline {},
    Receipt { m4: Bytes },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Question {
    Run { m0: Bytes },
    Statements { signature: Bytes },
}

/// What the person says yes to.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Decision {
    account: AccountSays,
    phone: PhoneSays,
    computers: Vec<ComputerSays>,
    /// The key of an earlier entry of the same computer.
    replaces: Option<String>,
    /// Both are in one network.
    near: bool,
    /// Missing when this app can't prove what it is.
    proof: Option<ProofSays>,
    now_ms: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AccountSays {
    id: String,
    key_id: String,
    public_key: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PhoneSays {
    device_key: String,
    ed25519: String,
    name: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ComputerSays {
    device_key: String,
    machine_id: String,
    name: String,
    /// Under which it knows this phone.
    pairing_id: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ProofSays {
    key_id: Bytes,
    attestation: Bytes,
}

// One of these lives behind a handle at a time, so its size costs nothing.
#[allow(clippy::large_enum_variant)]
enum State {
    Entered(Entered),
    Reading(Approver),
    Question(Box<AwaitPerson>, Option<Box<Prepared>>),
    Waiting(Box<AwaitReceipt>, Option<PreparedStatement>),
    Stored(Option<Statement>),
    Over,
}

struct Prepared {
    approval: Approval,
    statement: Option<PreparedStatement>,
}

struct Live(State);

impl Say for Error {
    fn say(&self) -> Value {
        let why = match self {
            Self::Version => "version",
            Self::WrongCode => "wrong_code",
            Self::Malformed => "malformed",
            Self::NotAllowed => "not_allowed",
            Self::Signature => "signature",
        };
        why.into()
    }
}

fn failed(why: Error) -> Value {
    json!({"failed": {"why": why.say()}})
}

fn send(message: Vec<u8>) -> Value {
    json!({"send": {"message": Bytes(message).say()}})
}

impl Live {
    fn new(start: Start) -> (Self, Value) {
        let entered = match &start {
            Start::Typed(text) => Entered::typed(text),
            Start::Scanned(text) => Entered::scanned(text),
        };
        match entered {
            Ok(entered) => {
                let says = json!({"finder": entered.finder()});
                (Self(State::Entered(entered)), says)
            }
            Err(why) => (Self(State::Over), failed(why)),
        }
    }

    fn handle(&mut self, step: Step) -> Result<Value, BadRequest> {
        // Each step uses up the one before, also when it fails.
        let (next, says) = match (replace(&mut self.0, State::Over), step) {
            (State::Entered(entered), Step::Begin { request, m0 }) => {
                next(Approver::begin(entered, &request, &m0.0), |(it, m1)| {
                    (State::Reading(it), send(m1))
                })
            }
            (State::Reading(it), Step::Read { m2 }) => next(it.read(&m2.0), |(it, about)| {
                let challenge = Bytes(it.proof_challenge().to_vec()).say();
                let says = json!({"question": {"about": about, "challenge": challenge}});
                (State::Question(Box::new(it), None), says)
            }),
            (State::Question(it, _), Step::Prepare(decision)) => {
                next(prepare(&it, *decision), |prepared| {
                    let text = prepared.statement.as_ref().map(|one| one.text().to_vec());
                    let says =
                        json!({"to_sign": text.map(|text| json!({"text": Bytes(text).say()}))});
                    (State::Question(it, Some(Box::new(prepared))), says)
                })
            }
            (State::Question(it, Some(prepared)), Step::Approve {}) => {
                let Prepared {
                    approval,
                    statement,
                } = *prepared;
                next(it.approve(&approval), |(it, m3)| {
                    (State::Waiting(Box::new(it), statement), send(m3))
                })
            }
            (State::Question(it, _), Step::Decline {}) => (State::Over, send(it.decline())),
            (State::Waiting(it, statement), Step::Receipt { m4 }) => {
                next(it.read(&m4.0), |receipt| match receipt {
                    Receipt::Stored(stored) => next(
                        statement.map(|one| one.into_statement(&stored)).transpose(),
                        |statement| (State::Stored(statement), json!({"stored": {}})),
                    ),
                    Receipt::NotStored(reason) => {
                        let reason = match reason {
                            NotStoredReason::AccountNotAccepted => "account_not_accepted",
                            NotStoredReason::Storage => "storage",
                            NotStoredReason::Expired => "expired",
                        };
                        (State::Over, json!({"not_stored": {"reason": reason}}))
                    }
                })
            }
            (state, _) => {
                self.0 = state;
                return Err(BadRequest("step"));
            }
        };
        self.0 = next;
        Ok(says)
    }

    fn ask(&mut self, question: Question) -> Result<Value, BadRequest> {
        match question {
            Question::Run { m0 } => Ok(match run_of(&m0.0) {
                Ok(run) => json!({"run": Bytes(run.to_vec()).say()}),
                Err(why) => failed(why),
            }),
            Question::Statements { signature } => {
                let State::Stored(Some(statement)) = &self.0 else {
                    return Err(BadRequest("step"));
                };
                let signature = lower(&signature.0).ok_or(BadRequest("signature"))?;
                let entry = StatementEntry {
                    statement,
                    signature: &signature,
                    // The service knows another key of this phone, so the account's approval has a signature of its own.
                    approval_sha256: None,
                };
                Ok(match write_statements(&[entry]) {
                    Ok(all) => json!({"statements": Bytes(all).say()}),
                    Err(why) => failed(why),
                })
            }
        }
    }
}

fn next<T>(done: Result<T, Error>, then: impl FnOnce(T) -> (State, Value)) -> (State, Value) {
    done.map_or_else(|why| (State::Over, failed(why)), then)
}

fn prepare(it: &AwaitPerson, decision: Decision) -> Result<Prepared, Error> {
    let recipients: Vec<_> = decision
        .computers
        .iter()
        .map(|one| Recipient {
            device_key: one.device_key.clone(),
            pairing_id: one.pairing_id.clone(),
        })
        .collect();
    let approval = Approval {
        approval_id: Approval::random_id(),
        account: Account {
            id: decision.account.id,
            key_id: decision.account.key_id,
            public_key: decision.account.public_key,
        },
        approver: ApprovingDevice {
            device_key: decision.phone.device_key,
            ed25519: decision.phone.ed25519,
            class: ApproverClass::Phone,
            name: clean_name(&decision.phone.name),
            machine_id: None,
        },
        computers: decision
            .computers
            .into_iter()
            .map(|one| PairedComputer {
                device_key: one.device_key,
                machine_id: one.machine_id,
                name: clean_name(&one.name),
            })
            .collect(),
        replaces: decision.replaces,
        effective_after_ms: if decision.near { 0 } else { FAR_WAITS },
        proof: decision.proof.map(|proof| Proof::AppAttest {
            key_id: URL_SAFE_NO_PAD.encode(proof.key_id.0),
            attestation: URL_SAFE_NO_PAD.encode(proof.attestation.0),
        }),
    };
    let statement = if recipients.is_empty() {
        None
    } else {
        let ends = decision.now_ms.saturating_add(STATEMENT_LIVES);
        Some(it.prepare_statement(&approval, recipients, decision.now_ms, ends)?)
    };
    Ok(Prepared {
        approval,
        statement,
    })
}

/// The Secure Enclave gives either of the two signatures that fit. The computers take only the one with the lower `s`.
fn lower(signature: &[u8]) -> Option<String> {
    let signature = Signature::from_der(signature).ok()?;
    let signature = signature.normalize_s().unwrap_or(signature);
    Some(URL_SAFE_NO_PAD.encode(signature.to_der().as_bytes()))
}

page_handle!(
    RulesAddExchange,
    rules_add_exchange_new,
    rules_add_exchange_handle,
    rules_add_exchange_ask,
    rules_add_exchange_free,
    Live::ask
);

#[cfg(test)]
mod tests;
