#ifndef SIGNED_CORE_H
#define SIGNED_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Reads approval cards that are answered with a signature. It has no state, clock, connection or key.
//
// Everything goes in and comes out as UTF-8 JSON, bytes inside of it as standard base64. A reply is always one object
// with one member: "ok" with what was asked for, or "refused" with an object whose only member is named after the reason.
// bridge/src/lib.rs has the forms, and Sources/SignedKit reads them.
//
// SignedKit handles never change, so several threads may use one at the same time. Free only when none does.
// No input pointer is kept after a call.

// One reading of one card. What it says and what is signed come from it, never from a second reading.
typedef struct SignedKitCard SignedKitCard;
// One choice made ready to sign. It doesn't need its card any more.
typedef struct SignedKitPrepared SignedKitPrepared;

// The permissions behind the options of one ordinary card, behind the ticks in its sections, or behind the ticks in the
// review of an installation.
typedef struct SignedKitGrants SignedKitGrants;

// What the ticks in the review of an installation can allow. It never changes either.
typedef struct SignedKitReview SignedKitReview;

// Permissions to confirm or refusals to lift, as a computer has prepared them for the list of its permissions, and those
// for plugins that are turned on for a Fonso.
typedef struct SignedKitRecords SignedKitRecords;
// The same made ready to sign. It doesn't need what it was made from any more.
typedef struct SignedKitSigning SignedKitSigning;

typedef struct {
    uint8_t *bytes;
    size_t len;
} SignedKitReply;

// One state machine, owned by a single actor. Calls on the same handle must not overlap.
typedef struct RulesApproval RulesApproval;

// NULL means the initial clock could not be read or the library failed to start.
RulesApproval *rules_approval_new(const uint8_t *now, size_t len);
// Overwrites reply. Free it with signed_kit_free_reply, including on refusal.
void rules_approval_handle(RulesApproval *approval, const uint8_t *request, size_t len, SignedKitReply *reply);
// What the app knows (the device and the names of what the person has). The reply has the words of the open page, put anew with it.
void rules_approval_know(RulesApproval *approval, const uint8_t *app, size_t len, SignedKitReply *reply);
// Reads one bell row without opening an approval page. The card is a raw JSON value; facts contain names and app.
void rules_glance(const uint8_t *card, size_t card_len, const uint8_t *facts, size_t facts_len, SignedKitReply *reply);
void rules_approval_may_leave(const RulesApproval *approval, const uint8_t *request, size_t len, SignedKitReply *reply);
// The features for every call about approvals, including the list and its watch, in the shared crate's order.
void rules_approval_client_features(SignedKitReply *reply);
void rules_approval_free(RulesApproval *approval);

/* One handle for signed answers. Serialize all access to it. Use signed_kit_free_reply on every reply. */
typedef struct RulesAnswers RulesAnswers;
/* Returns NULL on refusal. Even then, reply describes the result. */
RulesAnswers *answers_start(const uint8_t *request, size_t len, SignedKitReply *reply);
void answers_handle(RulesAnswers *answers, const uint8_t *request, size_t len, SignedKitReply *reply);
void answers_free(RulesAnswers *answers);

// Whether a link's words name another site than the one it leads to. `request` is {words, address}.
void rules_link_misled(const uint8_t *request, size_t len, SignedKitReply *reply);

// The spellings for a recording, those on the screen first. `request` is {languages, visible, terms}, and the reply {terms}.
void rules_speech_hints(const uint8_t *request, size_t len, SignedKitReply *reply);

// What went wrong in a part of CortexKit, in the person's language. The module `causes` has the forms.
void rules_causes(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_next_try(const uint8_t *request, size_t len, SignedKitReply *reply);

// A notice of the bell in the app's language, naming the computer that sent it. The module `notices` has the forms.
void rules_notice(const uint8_t *request, size_t len, SignedKitReply *reply);

// What is new on a question's documents: a Fonso's answers to the person's notes, and replaced documents. The module `news` has the forms.
void rules_review_news(const uint8_t *request, size_t len, SignedKitReply *reply);

// The rows of the lists in which a person picks where a new Fonso works.
void rules_new_fonso_rows(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_new_fonso_words(const uint8_t *request, size_t len, SignedKitReply *reply);

// The phone's side of the exchange with a new computer that shows a code. The module `add_exchange` has the steps.
typedef struct RulesAddExchange RulesAddExchange;
RulesAddExchange *rules_add_exchange_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_exchange_handle(RulesAddExchange *exchange, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_exchange_ask(RulesAddExchange *exchange, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_exchange_free(RulesAddExchange *exchange);

// The page on which a person adds a computer, and the card about one that another device added. The module `add_page` has the requests.
typedef struct RulesAddPage RulesAddPage;
RulesAddPage *rules_add_page_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_page_handle(RulesAddPage *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_page_ask(RulesAddPage *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_add_page_free(RulesAddPage *rules);
void rules_add_page_info(const uint8_t *request, size_t len, SignedKitReply *reply);

typedef struct RulesMailPage RulesMailPage;
RulesMailPage *rules_mail_page_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_mail_page_handle(RulesMailPage *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_mail_page_free(RulesMailPage *rules);
void rules_mail_page_help(const uint8_t *request, size_t len, SignedKitReply *reply);

// One Fonso's Bot links. Calls on a handle must not overlap.
typedef struct RulesBotLinks RulesBotLinks;
RulesBotLinks *rules_bot_links_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_bot_links_handle(RulesBotLinks *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_bot_links_free(RulesBotLinks *rules);
void rules_bot_links_words(const uint8_t *request, size_t len, SignedKitReply *reply);
// Optional continuation of a vault deletion. The removal belongs to its own computer, not to an open page.
typedef struct RulesBotRemoval RulesBotRemoval;
RulesBotRemoval *rules_bot_links_deleting_token(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_bot_removal_answered(RulesBotRemoval *removal, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_bot_removal_free(RulesBotRemoval *removal);

// The phone's computer and updates pages. Keeps parsed answers, notes and at most one update round. Calls must not overlap.
typedef struct RulesAllComputers RulesAllComputers;
RulesAllComputers *rules_all_computers_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_all_computers_handle(RulesAllComputers *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_all_computers_free(RulesAllComputers *rules);

// What stands where on the page of automations. The module `automations` has the forms.
typedef struct RulesAutomations RulesAutomations;
RulesAutomations *rules_automations_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automations_handle(RulesAutomations *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automations_ask(RulesAutomations *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automations_free(RulesAutomations *rules);

// Display texts of a permission row, an answer history entry or a question. See `permission_words` for the request and reply format.
void rules_permission_words(const uint8_t *request, size_t len, SignedKitReply *reply);

// How the rows of a list to tick stand, after a tap on one of them if there was one. The module `ticks` has the forms.
void rules_ticks(const uint8_t *request, size_t len, SignedKitReply *reply);

// What can be done with a Fonso's worker, for one open card. A state machine like RulesApproval: one owner, no calls at the same time.
typedef struct RulesWorker RulesWorker;

// NULL means that the library failed to start.
RulesWorker *rules_worker_new(void);
// Takes one event and overwrites reply with the orders, the view and the time to come back. The module `worker` has the forms.
void rules_worker_handle(RulesWorker *worker, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_worker_free(RulesWorker *worker);

// Another model in the middle of a turn, for one chat. A state machine like RulesApproval: one owner, no calls at the same time.
typedef struct RulesModelChange RulesModelChange;

// Milliseconds after a pick until the event `slow`.
uint64_t rules_model_change_opens_after(void);
// NULL means that the library failed to start.
RulesModelChange *rules_model_change_new(void);
// Takes one event and overwrites reply with what to do and the open sheet. The module `model_change` has the forms.
void rules_model_change_handle(RulesModelChange *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_model_change_free(RulesModelChange *rules);
// The row of a change that waits or that didn't happen. `request` is {change, facts}.
void rules_model_change_row(const uint8_t *request, size_t len, SignedKitReply *reply);

// Messages and their files. Serialize all access to a handle and free every reply with signed_kit_free_reply.
typedef struct RulesSending RulesSending;
// Returns NULL on refusal. Even then, reply describes the result. The module `sending` has the forms.
RulesSending *rules_sending_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_sending_handle(RulesSending *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_sending_ask(RulesSending *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_sending_limits(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_sending_free(RulesSending *rules);

// One list from all paired computers. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesOneList RulesOneList;
// Returns NULL on refusal. See the `one_list` module for the request and reply formats.
RulesOneList *rules_one_list_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_one_list_begins(RulesOneList *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_one_list_hears(RulesOneList *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_one_list_dock(RulesOneList *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_one_list_free(RulesOneList *rules);

// Permissions on paired computers. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesPermissions RulesPermissions;
// Returns NULL on refusal. See the `permissions` module for the request and reply formats.
RulesPermissions *rules_permissions_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_permissions_handle(RulesPermissions *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_permissions_ask(RulesPermissions *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_permissions_free(RulesPermissions *rules);

// Answer history on paired computers. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesHistory RulesHistory;
// Returns NULL on refusal. See the `history` module for the request and reply formats.
RulesHistory *rules_history_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_history_handle(RulesHistory *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_history_ask(RulesHistory *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_history_free(RulesHistory *rules);

// Folders on a paired computer. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesFolders RulesFolders;
// Returns NULL on refusal. See the `folders` module for the request and reply formats.
RulesFolders *rules_folders_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_folders_handle(RulesFolders *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_folders_ask(RulesFolders *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_folders_free(RulesFolders *rules);

// Catalog and installation rules. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesCatalog RulesCatalog;
// Returns NULL on refusal. See the `catalog` module for the request and reply formats.
RulesCatalog *rules_catalog_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_catalog_handle(RulesCatalog *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_catalog_ask(RulesCatalog *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_catalog_to_store(RulesCatalog *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_catalog_free(RulesCatalog *rules);

// One restore page. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesReturn RulesReturn;
RulesReturn *rules_return_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_return_handle(RulesReturn *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_return_ask(RulesReturn *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_return_free(RulesReturn *rules);

// One removal question. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesRemoval RulesRemoval;
typedef struct RulesDevices RulesDevices;
RulesDevices *rules_devices_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_devices_handle(RulesDevices *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_devices_ask(RulesDevices *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_devices_free(RulesDevices *rules);
RulesRemoval *rules_removal_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_removal_handle(RulesRemoval *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_removal_ask(RulesRemoval *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_removal_free(RulesRemoval *rules);
void rules_removal_info(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_removal_key_list(const uint8_t *request, size_t len, SignedKitReply *reply);

// One saved key edit. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesKeyEdit RulesKeyEdit;
RulesKeyEdit *rules_key_edit_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_key_edit_handle(RulesKeyEdit *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_key_edit_ask(RulesKeyEdit *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_key_edit_free(RulesKeyEdit *rules);
void rules_key_edit_card(const uint8_t *request, size_t len, SignedKitReply *reply);
// This call only borrows the replacement input and returns a judgment, never the input itself.
uint8_t rules_key_edit_look(const uint8_t *bytes, size_t len, uint8_t kind);

// Approval key standing at one paired computer. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesApprovalStanding RulesApprovalStanding;
RulesApprovalStanding *rules_approval_standing_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_approval_standing_handle(RulesApprovalStanding *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_approval_standing_ask(RulesApprovalStanding *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_approval_standing_free(RulesApprovalStanding *rules);
void rules_approval_standing_info(const uint8_t *request, size_t len, SignedKitReply *reply);

// One automation review per paired computer. Serialize access and free each reply with signed_kit_free_reply.
typedef struct RulesAutomationReview RulesAutomationReview;
RulesAutomationReview *rules_automation_review_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automation_review_handle(RulesAutomationReview *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automation_review_ask(RulesAutomationReview *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_automation_review_free(RulesAutomationReview *rules);

// What one computer says about the answers to "Verify it's you" of one pairing. Serialize access and free each reply with
// signed_kit_free_reply.
typedef struct RulesPresence RulesPresence;
RulesPresence *rules_presence_new(const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_presence_handle(RulesPresence *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_presence_ask(RulesPresence *rules, const uint8_t *request, size_t len, SignedKitReply *reply);
void rules_presence_free(RulesPresence *rules);

// One of several inputs of a call.
typedef struct {
    const uint8_t *bytes;
    size_t len;
} SignedKitInput;

// The most permissions of one signature when the person has put them together, by ticks or for "Confirm…".
size_t signed_kit_max_picked(void);

// Each call writes `reply`, which has to be freed with signed_kit_free_reply. The first two return NULL exactly when the
// reply is a refusal.
SignedKitCard *signed_kit_read(const uint8_t *card, size_t card_len, const uint8_t *place, size_t place_len,
                               SignedKitReply *reply);
SignedKitPrepared *signed_kit_prepare(const SignedKitCard *card, const uint8_t *request, size_t request_len,
                                      SignedKitReply *reply);
void signed_kit_answer(const SignedKitPrepared *prepared, const uint8_t *request, size_t request_len,
                       SignedKitReply *reply);
void signed_kit_decline(const SignedKitCard *card, SignedKitReply *reply);
void signed_kit_timing(const SignedKitCard *card, const uint8_t *request, size_t request_len, SignedKitReply *reply);
void signed_kit_switched(const SignedKitCard *card, const uint8_t *request, size_t request_len, SignedKitReply *reply);
void signed_kit_is_same(const SignedKitCard *card, const SignedKitCard *other, SignedKitReply *reply);

// An ordinary card isn't signed, but an option on it or a tick can have a permission behind it that is. `picked` is the
// computer's reply for the ticks in `request`. NULL stands for no options or no ticks with a permission. The first three
// return NULL exactly when the reply is a refusal, and signed_kit_answer takes the third one's result.
SignedKitGrants *signed_kit_choice_grants(const uint8_t *card, size_t card_len, const uint8_t *place, size_t place_len,
                                          SignedKitReply *reply);
SignedKitGrants *signed_kit_section_grants(const uint8_t *picked, size_t picked_len, const uint8_t *card, size_t card_len,
                                           const uint8_t *request, size_t request_len, SignedKitReply *reply);
SignedKitPrepared *signed_kit_sign_choice(const SignedKitGrants *options, const SignedKitGrants *ticks,
                                          const uint8_t *request, size_t request_len, SignedKitReply *reply);
void signed_kit_choice_timing(const SignedKitGrants *options, const SignedKitGrants *ticks, const uint8_t *request,
                              size_t request_len, SignedKitReply *reply);
void signed_kit_is_same_grants(const SignedKitGrants *grants, const SignedKitGrants *other, SignedKitReply *reply);

// `prepared` is the computer's reply to permissions.prepare, and `request` says what was asked for. The first two return
// NULL exactly when the reply is a refusal. signed_kit_publish makes the call that brings the signed records there.
SignedKitRecords *signed_kit_records(const uint8_t *prepared, size_t prepared_len, const uint8_t *request,
                                     size_t request_len, SignedKitReply *reply);
SignedKitSigning *signed_kit_sign_records(const SignedKitRecords *records, const uint8_t *request, size_t request_len,
                                          SignedKitReply *reply);
void signed_kit_records_timing(const SignedKitRecords *records, const uint8_t *request, size_t request_len,
                               SignedKitReply *reply);
void signed_kit_is_same_records(const SignedKitRecords *records, const SignedKitRecords *other, SignedKitReply *reply);
void signed_kit_publish(const SignedKitSigning *signing, const uint8_t *request, size_t request_len,
                        SignedKitReply *reply);

// Plugins that are turned on for a Fonso: `replies` are the computer's replies to plugin_access.prepare, one for each package
// in `request`, in its order. NULL exactly when the reply is a refusal. The calls above take the result.
SignedKitRecords *signed_kit_plugin_access(const SignedKitInput *replies, size_t count, const uint8_t *request,
                                           size_t request_len, SignedKitReply *reply);

// The reply of rules.prepare and the exact rule that was asked for. The records calls above take the result.
SignedKitRecords *signed_kit_rule_access(const uint8_t *prepared, size_t prepared_len, const uint8_t *request,
                                        size_t request_len, SignedKitReply *reply);

// `served` is the review of an installation as it came, and `picked` the computer's reply to catalog.review_picked_grants
// for the ticks in `request`. Those that return a handle return NULL exactly when the reply is a refusal. signed_kit_publish
// takes what signed_kit_sign_grants makes, and signed_kit_choice_timing and signed_kit_is_same_grants the permissions.
SignedKitReview *signed_kit_review(const uint8_t *served, size_t served_len, SignedKitReply *reply);
void signed_kit_review_permissions(const SignedKitReview *review, const uint8_t *request, size_t request_len,
                                   SignedKitReply *reply);
SignedKitGrants *signed_kit_review_grants(const SignedKitReview *review, const uint8_t *picked, size_t picked_len,
                                          const uint8_t *request, size_t request_len, SignedKitReply *reply);
SignedKitSigning *signed_kit_sign_grants(const SignedKitGrants *grants, const uint8_t *request, size_t request_len,
                                         SignedKitReply *reply);

// Each frees what it's given once. NULL and a reply that is already free do nothing.
void signed_kit_free_card(SignedKitCard *card);
void signed_kit_free_prepared(SignedKitPrepared *prepared);
void signed_kit_free_grants(SignedKitGrants *grants);
void signed_kit_free_review(SignedKitReview *review);
void signed_kit_free_records(SignedKitRecords *records);
void signed_kit_free_signing(SignedKitSigning *signing);
void signed_kit_free_reply(SignedKitReply *reply);

#ifdef __cplusplus
}
#endif

#endif
