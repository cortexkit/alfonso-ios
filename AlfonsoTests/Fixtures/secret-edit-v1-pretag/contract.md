<a id="adminsecret_edit-edit-a-saved-secret"></a>**`admin.secret_edit`: edit a saved secret.**
A vault advertising `secret-edit/v1` accepts this operation at `v: 1`. Send the row's `incarnation` and
`revision` from `secret.list`, a new ULID as `edit_id`, and at least one of
`scope` or `material_b64url`. The revision starts at 1. The rules object is the
whole new list: `host` with optional `path_prefix` and `port`, or `rules`, for
an API key; `origin` or `origins` for a login. A programs-only API key may get its
first website; `scope.location` is required then and follows the same rules as
`admin.secret_put`. The wire format provides no default for `scope.location`.
`location` is refused for all other edits, and `scope` has no other members.
The kind and this-computer-only mark do not change. A local-program password
here can take a new value only; signing keys and other computers' local-program
passwords are not editable. Use the same material encoding and scope limits
as for `admin.secret_put`. For a login, an empty user name, password or `otpauth`
stays as it is, because no app can read the saved ones back; all three empty is
`invalid_params`. Taking the codes away needs a new login. Include `items` for a synced name as for
`admin.secret_delete`; the edit does not choose between conflicting values.

After route admission and request decoding, the vault performs these checks in
order; the first refusal wins. Codes in the table are `permanent` except where
otherwise indicated.

| Step | Check | Result or refusal |
|---|---|---|
| 1 | This caller has a completed `edit_id`. | `already_edited` with the recorded incarnation and revision, regardless of the current row. A different request with the same id is `invalid_params`. No question, write or audit row. |
| 2 | Read and open the live row, and compare the incarnation and revision. | `not_found` for a missing, corrupt or unopenable row; `row_changed` for another incarnation or revision. |
| 3 | Is the row waiting for a replacement? | `sync_replacement_pending/transient`; `error.computer` is the same object as `awaits` in `secret.list`. |
| 4 | Compare the reviewed sync item set as for deletion. | In order: `sync_update_needed` for an unreadable candidate, `statement_outdated` for a needed but missing set, `row_changed` with the current row for a stale set, then `sync_conflict_unresolved` for different live values. |
| 5 | May this vault change secrets? | `secret_home_elsewhere` or `secret_remote_setup_incomplete` for the home role. |
| 6 | Read the new website list and the new value. | `last_website` when a key or login with websites would keep none (empty `rules` or `origins`): a computer with an older vault couldn't read such a key and would go on using the old one. Otherwise `invalid_params` or `limit_exceeded`, also for a missing `location` with a first website and for an empty list on a key without a website. |
| 7 | Run the creation gates that apply to this edit. | `secret_multi_host_disabled`, `secret_basic_auth_disabled`, `secret_port_unsupported` for an added rule that needs the setting or reader support; `secret_key_unusable` for a refused replacement key. An unreadable home role or other store failure is `store_error/transient`. |
| 8 | Only `scope` was sent and is canonically unchanged. | `edited` with the present numbers. Only the edit id is recorded; no question, audit row or new revision. |

The home role applies to every edit. The multi-host and Basic sign-in settings
apply only if a rule is added and the new list needs them; reader support for a
port or IP address applies only to added rules that name one. A new value
is checked for service-key usability, and so is the present one when a key gets its
first website. The local-program setting never gates an
edit. The caller is the authenticated phone route identity, this computer's
desktop app, or the terminal, not the current connection. The stored receipt
binds all the request members besides the id to that caller with a vault-keyed
digest.

All other edits ask Verify it's you (`operator.confirm`) even at the lowest
safety level. The check is first done in a read; the question isn't held inside
a transaction. The 1–200 character summary names the key and changes, never the
value. Each added website is shown whole, including port and path. Only the key
name and removed websites can be shortened or counted; if the additions cannot
fit, the vault refuses `limit_exceeded/permanent` with `reason: "question_too_long"` without asking. A synced key
adds `Fonsos on other computers may have to ask again.` An unproven row also
adds `Fonsos have to ask again here too.` There are no counts for other computers.

After a yes, the write transaction checks again, including admission, role,
gates and the reviewed items. Changed local-only or unproven state, changes to
the additions or removals shown, or a now-missing or corrupt row give
`row_changed/permanent`. `error.row` is the current row in the `secret.list`
shape when available; the member is omitted if there is no readable row to
show. Other failed checks use their original refusal codes. An unavailable or
declined confirmation writes nothing, and a lost route may have no reply.

Success is `{"status":"edited","incarnation":…, "revision":…}`. A committed
change reseals the row and raises its revision without changing the incarnation,
record version, creation time or local-only mark. An unproven row instead gets
a new incarnation and fresh lineage and ends its permissions. The edit clears
stored forwarded-release replies for the old value; a retry then refuses as for
a swept reply. A local change records the receipt and one `secret_edit` audit row
without the value or its digest. An owned item, replacement notes and the held
version are written with the local change if it syncs. A secret marked this
computer only publishes nothing until the mark is cleared.

For websites, permissions and open approvals keep the local rule ids they were
reviewed for. An unchanged rule keeps its id; an added or re-added rule has a
fresh id. Removing a rule subtracts its id from every affected set. For a use,
both a surviving reviewed rule and the signed destination must allow it and the
holder, pin, kind, location and machine checks still apply. A permission that
doesn't cover a use is skipped, including Once: it is neither consumed nor
held merely because a different use was attempted. An uncovered agent at an
allowed website gets a card; an uncovered automation gets `not_found`.

An empty set after removal ends the permission in the same transaction, with
one whole-grant revoke for a shared permission or deletion for an unsigned one.
A missing or unreadable set refuses use without holding, ending or revoking the
permission. Reaccepting a shared record uses its retained, reduced set. A
local-program grant has no website set and stays valid for its original program,
use, target and computer when only the password changes.

A value change or a new website doesn't change the scope of any open approval.
A removed reviewed rule takes back the card, pending requests and preparations;
a late answer has no effect. An affected switch or join keep is prepared again
with the remaining coverage, dropping empty entries and preserving the original
deadline and any restrictions that applied while its card was open. A new
request reuses an open card only when the reviewed set covers that request.

Use the desktop's `operator.op`, the phone's [`manage.secret_edit`](#phone-changes-manage)
for scope, or [`secret.deposit` with `replaces`](#replacing-a-value-from-a-phone)
for a phone value edit. The terminal uses authenticated `admin.op` and needs
the running vault. `ck auth secret edit --name N` accepts repeated `--add-host`
and `--remove-host` rules, or `--add-origin` and `--remove-origin` origins, and
optionally `--new-value`. A host rule is `<host>[:<port>][<path_prefix>]`, with
IPv6 in brackets and no prefix meaning all paths. A removal must exactly name
one listed rule; otherwise nothing changes and the command prints the current
rules. The command reads the list and revision itself, takes the new value as
`secret put` does (never as an argument), and prints the new list, never a value.

Changing only the websites leaves open and approved [program requests](#program-input) on
this computer in place. Changing the value ends those requests.

For `admin.op`, an edit refusal is the typed result body (`{"error":{…}}`),
including `error.row` or `error.computer` when applicable. A failed terminal
confirmation stays an `admin_refused` Error frame, with `approval_declined/permanent`
or `approval_unavailable/transient` and the usual detail in its message.
The [recorded samples](../crates/credentials-module/tests/fixtures/secret-edit-v1/README.md)
include both app routes, the questions, refusals, lists, and the sync and deposit bytes.

