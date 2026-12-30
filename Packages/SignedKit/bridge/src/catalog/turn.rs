use phone_catalog as catalog;
use phone_install as install;
use serde::Serialize;
use serde_json::{Value, json};

use crate::{bytes::Bytes, rules_handle::BadRequest, say::Say};

use super::{Live, kept_name, wire};

const STATUS: &str = "catalog.review_status";
const SWITCH: &str = "catalog.auto_updates_set";

// The computer may verify that the person is there before answering either mutation.
const LONGEST_CHECK: i64 = 5 * 60 * 1_000;

#[derive(Clone, PartialEq, Eq)]
pub(super) enum Work {
    Fetch(catalog::FetchId),
    Read(catalog::AskId, catalog::ComputerKey),
    Watch(catalog::WatchId, catalog::ComputerKey),
    Switch {
        call: catalog::CallId,
        computer: catalog::ComputerKey,
        late: bool,
    },
    Question {
        ask: install::AskId,
        computer: String,
        issued: i64,
        status: bool,
    },
    Apply(install::ApplyId, String),
}

#[derive(Default, Serialize)]
pub(super) struct Turn {
    fetches: Vec<Value>,
    asks: Vec<Value>,
    calls: Vec<Value>,
    open: Vec<Value>,
    close: Vec<u64>,
    forget: Vec<u64>,
    sign: Option<Value>,
    pub signing: Option<u64>,
    store: Vec<Value>,
    records: Vec<Value>,
    unseal: Vec<String>,
    #[serde(rename = "drop")]
    drops: Vec<String>,
    pub changed: Vec<&'static str>,
    packages: Vec<catalog::PackageId>,
    pub wake_at: Option<i64>,
    unexpected: Vec<Value>,
}

impl Turn {
    pub fn say(self) -> Value {
        serde_json::to_value(self).expect("catalog turn contains only JSON values")
    }

    pub fn package_changed(&mut self, key: &catalog::PackageId) {
        if self.packages.is_empty() {
            self.changed.push("package");
        }
        if !self.packages.contains(key) {
            self.packages.push(key.clone());
        }
    }

    pub fn store(&mut self, what: &catalog::Kept) {
        let item = json!({"name": kept_name(what)});
        if !self.store.contains(&item) {
            self.store.push(item);
        }
    }

    fn cancels(&mut self, id: u64, kind: Cancel) {
        // If a later order in this same turn superseded new work, Swift has not started it.
        let had = match kind {
            Cancel::Fetch => remove_work(&mut self.fetches, id),
            Cancel::Ask => remove_work(&mut self.asks, id),
            Cancel::Watch => remove_work(&mut self.open, id),
        };
        if !had {
            match kind {
                Cancel::Fetch | Cancel::Ask => self.forget.push(id),
                Cancel::Watch => self.close.push(id),
            }
        }
    }
}

fn remove_work(orders: &mut Vec<Value>, id: u64) -> bool {
    let before = orders.len();
    orders.retain(|one| one["id"].as_u64() != Some(id));
    orders.len() != before
}

enum Cancel {
    Fetch,
    Ask,
    Watch,
}

#[derive(Serialize)]
struct Call<'a> {
    id: u64,
    computer: &'a str,
    service: &'static str,
    operation: &'static str,
    params: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    longest_ms: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    begin_within_ms: Option<i64>,
}

impl Call<'_> {
    fn say(&self) -> Value {
        json!(self)
    }
}

impl Live {
    fn issue(&mut self, work: Work) -> u64 {
        let id = self.numbers.next();
        self.work.insert(id, work);
        id
    }

    fn retire(&mut self, matches: impl Fn(&Work) -> bool, kind: Cancel, turn: &mut Turn) {
        if let Some(id) = self
            .work
            .iter()
            .find_map(|(id, work)| matches(work).then_some(*id))
        {
            self.work.remove(&id);
            turn.cancels(id, kind);
        }
    }

    pub fn tells(&mut self, event: catalog::Event, now: wire::Now, turn: &mut Turn) {
        let orders = self.catalog.handle(event, now.into());
        self.catalog_orders(orders, None, turn);
    }

    pub fn catalog_orders(
        &mut self,
        orders: Vec<catalog::Order>,
        request_key: Option<&str>,
        turn: &mut Turn,
    ) {
        use catalog::Order;
        for order in orders {
            match order {
                Order::Fetch { fetch, path, time } => {
                    let id = self.issue(Work::Fetch(fetch));
                    turn.fetches.push(json!({"id": id, "path": path, "longest_ms": time}));
                }
                Order::ForgetFetch(fetch) => self.retire(|work| *work == Work::Fetch(fetch), Cancel::Fetch, turn),
                Order::Read { ask, computer, call, time } => {
                    let id = self.issue(Work::Read(ask, computer.clone()));
                    turn.asks.push(Call { id, computer: computer.as_str(), service: call.service,
                        operation: call.operation, params: call.params, longest_ms: Some(time), begin_within_ms: None }.say());
                }
                Order::ForgetRead(ask) => self.retire(|work| matches!(work, Work::Read(id, _) if *id == ask), Cancel::Ask, turn),
                Order::OpenWatch { watch, computer, call } => {
                    let id = self.issue(Work::Watch(watch, computer.clone()));
                    turn.open.push(Call { id, computer: computer.as_str(), service: call.service,
                        operation: call.operation, params: call.params, longest_ms: None, begin_within_ms: None }.say());
                }
                Order::CloseWatch(watch) => self.retire(|work| matches!(work, Work::Watch(id, _) if *id == watch), Cancel::Watch, turn),
                Order::Switch { call, computer, change } => {
                    let key = request_key.expect("the switch order follows a tap");
                    let mut params = json!({"on": change.on, "expect_log_position": change.position, "request_key": key});
                    if let Some(fleet) = change.fleet { params["expect_fleet"] = json!(fleet); }
                    self.work.retain(|_, work| !matches!(work, Work::Switch { late: true, .. }));
                    let id = self.issue(Work::Switch { call, computer: computer.clone(), late: false });
                    turn.calls.push(Call { id, computer: computer.as_str(), service: catalog::SERVICE,
                        operation: SWITCH, params: &params.to_string(), longest_ms: Some(LONGEST_CHECK), begin_within_ms: None }.say());
                }
                Order::Keep(what) => turn.store(&what),
                Order::Note(computer, part) => turn.unexpected.push(json!({"code": "unexpected", "computer": computer.as_ref().map(catalog::ComputerKey::as_str), "part": part.reason()})),
            }
        }
    }

    pub fn heard(
        &mut self,
        id: u64,
        end: wire::ReadEnd,
        age: install::Age,
        now: wire::Now,
        turn: &mut Turn,
    ) -> Result<(), BadRequest> {
        match self.work.get(&id).cloned() {
            Some(Work::Read(ask, computer)) => {
                self.work.remove(&id);
                let answered = matches!(&end, wire::ReadEnd::Answer { .. });
                self.tells(catalog::Event::Heard(ask, end.into()), now, turn);
                if answered {
                    self.installed(&computer, age.asked, now, turn);
                }
            }
            Some(Work::Question { ask, .. }) => {
                self.work.remove(&id);
                self.installs(install::Event::Answered(ask, end.into(), age), now, turn);
            }
            _ => return Err(BadRequest("id")),
        }
        Ok(())
    }

    pub fn ended(
        &mut self,
        id: u64,
        end: wire::CallEnd,
        now: wire::Now,
        turn: &mut Turn,
    ) -> Result<(), BadRequest> {
        use wire::CallEnd;
        match self.work.get(&id).cloned() {
            Some(Work::Switch {
                call,
                computer,
                late,
            }) => {
                let end = match end {
                    CallEnd::Answer { body } => catalog::SwitchEnd::Answer(catalog::Body(body.0)),
                    CallEnd::Refused { code, .. } => catalog::SwitchEnd::Refused(code),
                    CallEnd::NotSent {} if !late => catalog::SwitchEnd::NotSent,
                    CallEnd::NotKnown {} if !late => catalog::SwitchEnd::NotKnown,
                    _ => return Err(BadRequest("end")),
                };
                // A missing switch reply can be followed by one conclusive answer, using the same number.
                if end == catalog::SwitchEnd::NotKnown {
                    self.work.insert(
                        id,
                        Work::Switch {
                            call,
                            computer,
                            late: true,
                        },
                    );
                } else {
                    self.work.remove(&id);
                }
                self.tells(catalog::Event::SwitchEnded(call, end), now, turn);
            }
            Some(Work::Apply(apply, _)) => {
                self.work.remove(&id);
                self.installs(install::Event::Ended(apply, end.into()), now, turn);
            }
            _ => return Err(BadRequest("id")),
        }
        Ok(())
    }

    pub fn record_end(
        &mut self,
        key: String,
        kept: bool,
        now: wire::Now,
        turn: &mut Turn,
    ) -> Result<(), BadRequest> {
        if !self.keeping.remove(&key) {
            return Err(BadRequest("key"));
        }
        let event = if kept {
            install::Event::Kept(key)
        } else {
            install::Event::NotKept(key)
        };
        self.installs(event, now, turn);
        Ok(())
    }

    pub fn replace_sheet(&mut self, event: install::Event, now: wire::Now, turn: &mut Turn) {
        let mut abandoned = Vec::new();
        self.work.retain(|id, work| {
            if let Work::Question {
                status: false,
                ask,
                issued,
                ..
            } = work
            {
                turn.cancels(*id, Cancel::Ask);
                abandoned.push((*ask, *issued));
                false
            } else {
                true
            }
        });
        self.installs(event, now, turn);
        // The old visit is gone. Complete its questions here instead of waiting for a cancelled read.
        for (ask, issued) in abandoned {
            let age = install::Age {
                asked: issued,
                clock_ahead: None,
            };
            self.installs(
                install::Event::Answered(ask, install::Reply::NoAnswer, age),
                now,
                turn,
            );
        }
    }

    pub fn session_down(&mut self, key: &catalog::ComputerKey, now: wire::Now, turn: &mut Turn) {
        self.sessions.remove(key);
        let mut lost = Vec::new();
        // The catalog clears its own ids on session loss without emitting cancellation orders.
        self.work.retain(|id, work| match work {
            Work::Read(_, computer) if computer == key => {
                turn.cancels(*id, Cancel::Ask);
                false
            }
            Work::Watch(_, computer) if computer == key => {
                turn.cancels(*id, Cancel::Watch);
                false
            }
            Work::Question {
                ask,
                computer,
                issued,
                ..
            } if computer == key.as_str() => {
                turn.cancels(*id, Cancel::Ask);
                lost.push((*ask, *issued));
                false
            }
            _ => true,
        });
        // The last questions end before a new session can ask again.
        for (ask, issued) in lost {
            self.installs(
                install::Event::Answered(
                    ask,
                    install::Reply::NoAnswer,
                    install::Age {
                        asked: issued,
                        clock_ahead: None,
                    },
                ),
                now,
                turn,
            );
        }
        self.tells(catalog::Event::SessionDown(key.clone()), now, turn);
        self.installs(
            install::Event::Connected(key.as_str().to_owned(), false),
            now,
            turn,
        );
    }

    pub fn pair(&mut self, computers: Vec<wire::Computer>, now: wire::Now, turn: &mut Turn) {
        let computers: Vec<catalog::Computer> = computers.into_iter().map(Into::into).collect();
        let gone: Vec<_> = (self.computers.iter())
            .filter(|old| !computers.iter().any(|new| old.key == new.key))
            .map(|computer| computer.key.clone())
            .collect();
        for key in &gone {
            self.clear_installed(key, now, turn);
            self.session_down(key, now, turn);
            turn.store(&catalog::Kept::Computer(key.clone()));
        }
        self.computers = computers;
        self.tells(catalog::Event::Computers(self.computers.clone()), now, turn);
        let names = self
            .computers
            .iter()
            .map(|one| install::ComputerName {
                id: one.key.as_str().to_owned(),
                name: one.name.to_string(),
            })
            .collect();
        self.installs(install::Event::Computers(names), now, turn);

        let mut switches = Vec::new();
        self.work.retain(|_, work| match work {
            Work::Switch {
                call,
                computer,
                late,
            } if gone.contains(computer) => {
                if !*late {
                    switches.push(*call);
                }
                false
            }
            Work::Apply(_, computer) => !gone.iter().any(|key| key.as_str() == computer),
            _ => true,
        });
        for call in switches {
            // Unpairing cannot prove that a change already sent did not arrive.
            self.tells(
                catalog::Event::SwitchEnded(call, catalog::SwitchEnd::NotKnown),
                now,
                turn,
            );
        }
    }

    fn clear_installed(&mut self, key: &catalog::ComputerKey, now: wire::Now, turn: &mut Turn) {
        // Install currently retains installed lists when a computer is unpaired. Replace its old facts
        // before removing the computer so a new pairing under the same key cannot inherit them.
        self.installs(
            install::Event::Installed(install::Installed {
                computer: key.as_str().to_owned(),
                asked: now.steady,
                packages: Vec::new(),
            }),
            now,
            turn,
        );
    }

    fn installed(
        &mut self,
        computer: &catalog::ComputerKey,
        asked: i64,
        now: wire::Now,
        turn: &mut Turn,
    ) {
        // Only the open sheet and outstanding requests use these facts. A page that cannot
        // attest to its versions must not be used to replace a known reading.
        let keys: std::collections::BTreeSet<_> = self
            .install
            .under_way()
            .map(|its| its.asked)
            .chain(self.install.page().map(|page| page.asked))
            .map(|one| catalog::PackageId {
                kind: one.kind.word().into(),
                name: one.name.into(),
            })
            .collect();
        let mut packages = Vec::new();
        let mut has_reading = false;
        for key in keys {
            let Some(page) = self.catalog.package(&key) else {
                continue;
            };
            let Some(known) = install::catalog::installed_on(&page, computer) else {
                return;
            };
            has_reading = true;
            packages.extend(known);
        }
        if has_reading {
            self.installs(
                install::Event::Installed(install::Installed {
                    computer: computer.as_str().to_owned(),
                    asked,
                    packages,
                }),
                now,
                turn,
            );
        }
    }

    pub fn installs(&mut self, event: install::Event, now: wire::Now, turn: &mut Turn) {
        let is_end = matches!(
            event,
            install::Event::Answered(..) | install::Event::Ended(..)
        );
        let pending: Vec<_> = self
            .install
            .under_way()
            .filter(|its| its.is_installing)
            .map(|its| its.asked)
            .collect();
        let actions = self.install.handle(event, now.into());
        self.install_actions(actions, now, turn);
        let mut computers = Vec::new();
        let after: Vec<_> = self.install.under_way().collect();
        for asked in pending {
            let request = after.iter().find(|one| one.asked == asked);
            match request.map(|one| &one.state) {
                Some(install::State::Saved(saved)) => {
                    for (computer, _) in &saved.computers {
                        let key = catalog::ComputerKey::from(computer.id.as_str());
                        if !computers.contains(&key) {
                            computers.push(key);
                        }
                    }
                }
                // Without a sheet the crate may discard a finished request without saying how it ended.
                // Read back the paired computers, but don't claim anything was installed.
                None if is_end => {
                    for computer in &self.computers {
                        if !computers.contains(&computer.key) {
                            computers.push(computer.key.clone());
                        }
                    }
                }
                _ => {}
            }
        }
        for key in computers {
            self.tells(catalog::Event::MustRead(key), now, turn);
        }
    }

    pub fn install_actions(
        &mut self,
        actions: Vec<install::Action>,
        now: wire::Now,
        turn: &mut Turn,
    ) {
        use install::Action;
        let mut actions = std::collections::VecDeque::from(actions);
        while let Some(action) = actions.pop_front() {
            let answer = match action {
                Action::Ask {
                    id: ask,
                    call,
                    time,
                } => {
                    if self.sessions.contains(&call.computer.as_str().into()) {
                        let id = self.issue(Work::Question {
                            ask,
                            computer: call.computer.clone(),
                            issued: now.steady,
                            status: call.operation == STATUS,
                        });
                        turn.asks.push(
                            Call {
                                id,
                                computer: &call.computer,
                                service: call.service,
                                operation: call.operation,
                                params: &call.params,
                                longest_ms: Some(time),
                                begin_within_ms: None,
                            }
                            .say(),
                        );
                        None
                    } else {
                        Some(install::Event::Answered(
                            ask,
                            install::Reply::NoAnswer,
                            install::Age {
                                asked: now.steady,
                                clock_ahead: None,
                            },
                        ))
                    }
                }
                Action::Keep {
                    key,
                    record,
                    signed,
                } => {
                    self.keeping.insert(key.clone());
                    let mut item = json!({"key": key, "record": record.0});
                    if let Some(signed) = signed {
                        item["sealed"] = json!(signed.0);
                    }
                    turn.records.push(item);
                    None
                }
                Action::FindSigned(key) => {
                    self.unseal.insert(key.clone());
                    turn.unseal.push(key);
                    None
                }
                Action::Forget(key) => {
                    self.unseal.remove(&key);
                    self.keeping.remove(&key);
                    turn.unseal.retain(|one| *one != key);
                    turn.records.retain(|one| one["key"].as_str() != Some(&key));
                    turn.drops.push(key);
                    None
                }
                Action::Apply {
                    id: apply,
                    call,
                    until,
                } => {
                    if until <= now.steady
                        || !self
                            .computers
                            .iter()
                            .any(|one| one.key.as_str() == call.computer)
                    {
                        Some(install::Event::Ended(apply, install::Ended::NotSent))
                    } else {
                        let id = self.issue(Work::Apply(apply, call.computer.clone()));
                        turn.calls.push(
                            Call {
                                id,
                                computer: &call.computer,
                                service: call.service,
                                operation: call.operation,
                                params: &call.params,
                                longest_ms: Some(LONGEST_CHECK),
                                begin_within_ms: Some(until.saturating_sub(now.steady)),
                            }
                            .say(),
                        );
                        None
                    }
                }
                Action::ShowText(text) => {
                    self.pages.text_slot.show(text);
                    None
                }
                Action::Sign { id: sign, bytes } => {
                    let id = self.numbers.next();
                    self.signing = Some((id, sign));
                    turn.sign = Some(json!({"id": id, "bytes": Bytes(bytes.0).say()}));
                    None
                }
                Action::EndSign(sign) => {
                    if let Some((id, _)) = self.signing.filter(|(_, active)| *active == sign) {
                        self.signing = None;
                        if turn.sign.as_ref().and_then(|one| one["id"].as_u64()) == Some(id) {
                            turn.sign = None;
                        }
                    }
                    None
                }
            };
            if let Some(answer) = answer {
                actions.extend(self.install.handle(answer, now.into()));
            }
        }
    }
}
