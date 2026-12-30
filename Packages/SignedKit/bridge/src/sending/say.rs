use chat_files as file;
use chat_outbox as out;
use serde_json::{Value, json};

use super::{Ids, name};
use crate::{bytes::Bytes, say::Say};

fn record(bytes: &[u8]) -> Value {
    Bytes(bytes.to_vec()).say()
}

pub(super) fn outbox(action: out::Action, ids: &mut Ids) -> Value {
    match action {
        out::Action::Write(out::Write { number, changes }) => {
            let number = name(&mut ids.last, &mut ids.messages, number);
            let changes: Vec<_> = changes.into_iter().map(message_change).collect();
            json!({"write": {"of": "messages", "number": number, "changes": changes}})
        }
        out::Action::Send(request) => {
            let number = name(&mut ids.last, &mut ids.sends, request.clone());
            json!({"send": {"number": number, "computer": request.computer, "door": request.door, "service": request.service,
                            "operation": request.operation, "params": request.params, "first_try": request.first_try}})
        }
        out::Action::Reply {
            id,
            command,
            answer,
        } => {
            let command = command_word(command);
            let answer = match answer {
                out::Answer::Done(id) => json!({"done": {"id": id}}),
                out::Answer::NotStored => json!({"not_stored": {}}),
                out::Answer::NotNow => json!({"not_now": {}}),
                out::Answer::Gone => json!({"gone": {}}),
                out::Answer::HasArrived => json!({"has_arrived": {}}),
                out::Answer::NotTakenBack => json!({"not_taken_back": {}}),
                out::Answer::BadId => json!({"bad_id": {}}),
                out::Answer::IdInUse => json!({"id_in_use": {}}),
                out::Answer::NoFilesHere => json!({"no_files_here": {}}),
                out::Answer::RetryIncomplete => json!({"retry_incomplete": {}}),
            };
            json!({"reply": {"id": id, "command": command, "answer": answer}})
        }
        out::Action::PlaceIsOld(fonso) => json!({"place_is_old": {"fonso": fonso}}),
        out::Action::Unreadable(id) => json!({"unreadable": {"id": id}}),
        out::Action::UnknownCode {
            id,
            service,
            operation,
            code,
        } => {
            json!({"log": {"kind": "unknown_code", "id": id, "service": service, "operation": operation, "code": code}})
        }
        out::Action::OurMistake {
            id,
            service,
            operation,
            code,
        } => {
            json!({"log": {"kind": "our_mistake", "id": id, "service": service, "operation": operation, "code": code}})
        }
        out::Action::Changed(_) | out::Action::Files(_) | out::Action::ReadRetry { .. } => {
            unreachable!("internal outbox action")
        }
    }
}

fn message_change(change: out::Change) -> Value {
    match change {
        out::Change::Begin {
            id,
            record: bytes,
            files,
            from,
        } => {
            json!({"begin": {"id": id, "record": record(bytes.bytes()), "files": files, "from": from}})
        }
        out::Change::TakeIn {
            id,
            brought,
            record: bytes,
            files,
        } => {
            json!({"take_in": {"id": id, "brought": brought, "record": record(bytes.bytes()), "files": files}})
        }
        out::Change::Keep { id, record: bytes } => {
            json!({"keep": {"id": id, "record": record(bytes.bytes())}})
        }
        out::Change::Bare { id, record: bytes } => {
            json!({"bare": {"id": id, "record": record(bytes.bytes())}})
        }
        out::Change::HandBack {
            id,
            record: bytes,
            to,
            text,
        } => {
            json!({"hand_back": {"id": id, "record": record(bytes.bytes()), "to": to, "text": &*text}})
        }
        out::Change::Forget { id } => json!({"forget": {"id": id}}),
    }
}

pub(super) fn files(action: file::Action, ids: &mut Ids) -> Value {
    match action {
        file::Action::Write(file::Write { number, changes }) => {
            let number = name(&mut ids.last, &mut ids.files, number);
            let changes: Vec<_> = changes.into_iter().map(|change| match change {
                file::Change::Upload { file, record: bytes } => json!({"upload": {"file": file, "record": record(bytes.bytes())}}),
                file::Change::Replaced { file, record: bytes } => json!({"replaced": {"file": say_file(&file), "record": record(bytes.bytes())}}),
            }).collect();
            json!({"write": {"of": "files", "number": number, "changes": changes}})
        }
        file::Action::Call(file::Call {
            number,
            computer,
            service,
            operation,
            params,
            piece,
        }) => {
            let number = name(&mut ids.last, &mut ids.calls, number);
            let piece = piece.map(|piece| json!({"stored_as": piece.stored_as, "offset": piece.offset, "length": piece.length}));
            json!({"call": {"number": number, "computer": computer, "service": service, "operation": operation,
                            "params": params, "piece": piece}})
        }
        file::Action::MakeSmaller {
            file,
            max_bytes,
            max_side,
        } => {
            json!({"make_smaller": {"file": say_file(&file), "max_bytes": max_bytes, "max_side": max_side}})
        }
        file::Action::Say { .. } | file::Action::PhotosSay { .. } | file::Action::Progress(_) => {
            unreachable!("internal files action")
        }
    }
}

fn say_file(file: &file::File) -> Value {
    let file::File {
        id,
        stored_as,
        name,
        mime,
        size,
        sha256,
        long_side,
    } = file;
    json!({"id": id, "stored_as": stored_as, "name": name, "mime": mime, "size": size, "sha256": sha256, "long_side": long_side})
}

pub(super) fn command_word(command: out::Command) -> &'static str {
    match command {
        out::Command::Send => "send",
        out::Command::TakeIn => "take_in",
        out::Command::TryNow => "try_now",
        out::Command::SendAgain => "send_again",
        out::Command::Edit => "edit",
        out::Command::Delete => "delete",
        out::Command::Agree => "agree",
    }
}

pub(super) fn message(message: &out::Message, says: Value) -> Value {
    let out::Message {
        id,
        first_id,
        to,
        went_to,
        refused_by,
        text,
        files,
        written,
        state,
        has_left_unanswered,
        taking_back,
        offers,
    } = message;
    let state = match state {
        out::State::OnItsWay => json!({"on_its_way": {}}),
        out::State::Waiting {
            what,
            since,
            may_have_arrived,
            // What the message says has them in words.
            causes: _,
            account_reset_at_ms: _,
        } => json!({"waiting": {
            "what": waits_for(what), "since": since, "may_have_arrived": may_have_arrived,
        }}),
        out::State::Taken { awaits } => {
            json!({"taken": {"awaits": awaits.as_ref().map(say_awaits)}})
        }
        out::State::Stopped {
            why,
            code,
            since,
            causes: _,
            account_reset_at_ms: _,
        } => {
            let why = match why {
                out::Why::RequestTooLong(out::RequestTooLong { bytes, max_bytes }) => {
                    json!({"request_too_long": {"bytes": bytes, "max_bytes": max_bytes}})
                }
                other => json!(other),
            };
            json!({"stopped": {"why": why, "code": code, "since": since}})
        }
    };
    let out::Offers {
        try_now,
        send_again,
        edit,
        delete,
        agree,
    } = offers;
    let offers = json!({"try_now": try_now, "send_again": send_again, "edit": edit, "delete": delete, "agree": agree});
    json!({"id": id, "first_id": first_id, "to": to, "went_to": went_to, "refused_by": refused_by, "text": &**text,
           "files": files, "written": written, "state": state, "has_left_unanswered": has_left_unanswered,
           "taking_back": taking_back, "offers": offers, "says": says})
}

fn waits_for(what: &out::WaitsFor) -> Value {
    match what {
        out::WaitsFor::Computer(computer) => json!({"computer": {"computer": computer}}),
        out::WaitsFor::Service(computer) => json!({"service": {"computer": computer}}),
        out::WaitsFor::Restore(computer) => json!({"restore": {"computer": computer}}),
        out::WaitsFor::Answer(computer) => json!({"answer": {"computer": computer}}),
        out::WaitsFor::Place => json!({"place": {}}),
        out::WaitsFor::Move => json!({"move": {}}),
        out::WaitsFor::Agreement(computer) => json!({"agreement": {"computer": computer}}),
        out::WaitsFor::Refusal { by, next, until } => {
            json!({"refusal": {"by": by, "next": next, "until": until}})
        }
        out::WaitsFor::Files => json!({"files": {}}),
        out::WaitsFor::Storage => json!({"storage": {}}),
    }
}

fn say_awaits(awaits: &out::Awaits) -> Value {
    let out::Awaits {
        party,
        reason,
        since,
        deadline,
        next,
        without_end,
        account_reset_at_ms: _,
    } = awaits;
    let without_end = without_end.as_ref().map(|why| match why {
        out::WithoutEnd::Asleep => json!({"asleep": {}}),
        out::WithoutEnd::Refusal(by) => json!({"refusal": {"by": by}}),
    });
    json!({"party": party, "reason": reason, "since": since, "deadline": deadline, "next": next, "without_end": without_end})
}
