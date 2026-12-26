//! What the ticks in the review of an installation allow for good.
//!
//! A section can promise permissions for its ticks. [`Review`] holds these promises from one reading of the review, and the computer's
//! reply for some ticks is read against them. `signed_kit_review` says `{"review_id", "review_digest", "sections": [{"key", "options":
//! [id, …]}]}` with the sections that promise something, and the options that can need a signature. `signed_kit_review_grants` says
//! `{"grants": [behind, …], "takes_a_list": bool, "containers_size": bytes}`, each of the first as behind the ticks of a card.
//!
//! **The review has to come in the bytes in which the computer has sent it.** The words in a promise are never passed on: what the
//! person reads comes from the reply, whose permissions are the bytes that get signed.

use std::{cell::Cell, collections::BTreeMap, ptr};

use phone_signed::{
    ChoiceGrant, OnlyNo, Promise, ReviewTicks, SectionGrant, containers_size, review_grants,
};
use serde::{Deserialize, Deserializer};
use serde_json::{Value, json, value::RawValue};

#[cfg(test)]
use crate::tests;
use crate::{
    Behind, Grants, Refused, Reply, Ticked, TickedIn, free, grants, guarded, input,
    records::{SignAt, Signing, signing},
    request, selections, served,
};

/// What one review promises for its ticks.
pub struct Review {
    id: String,
    digest: String,
    promises: BTreeMap<String, Promise>,
    #[cfg(test)]
    _alive: tests::Alive,
}

/// As for the handles of a card.
const _: () = {
    const fn shared<T: Send + Sync>() {}
    shared::<Review>();
};

/// The members of a review that belong to its promises. The app reads the others. One that is there twice is an error.
#[derive(Deserialize)]
struct ReviewSays<'a> {
    review_id: String,
    review_digest: String,
    #[serde(borrow)]
    picks: Option<PicksSays<'a>>,
}

#[derive(Deserialize)]
struct PicksSays<'a> {
    #[serde(borrow)]
    sections: Vec<SectionSays<'a>>,
}

#[derive(Deserialize)]
struct SectionSays<'a> {
    key: String,
    #[serde(borrow, default, deserialize_with = "is_there")]
    grant: Option<&'a RawValue>,
}

/// A `null` is a promise that can't be read. It doesn't count as a missing one.
fn is_there<'de, D: Deserializer<'de>>(from: D) -> Result<Option<&'de RawValue>, D::Error> {
    <&RawValue>::deserialize(from).map(Some)
}

/// What is ticked, without a place.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OnlyTicked {
    sections: Vec<TickedIn>,
}

fn read(review: &[u8]) -> Result<(Review, Value), Refused> {
    let read: ReviewSays = serde_json::from_str(served(review)?.get())
        .map_err(|_| Refused::OnlyNo(OnlyNo::Unreadable("review")))?;
    let mut promises = BTreeMap::new();
    let mut sections = Vec::new();
    for SectionSays { key, grant } in read.picks.into_iter().flat_map(|picks| picks.sections) {
        let Some(grant) = grant else { continue };
        let promise = Promise::read(grant).map_err(Refused::OnlyNo)?;
        let options: Vec<&str> = promise.options().collect();
        sections.push(json!({"key": key, "options": options}));
        if promises.insert(key, promise).is_some() {
            return Err(Refused::OnlyNo(OnlyNo::Contradiction("sections")));
        }
    }
    let says = json!({
        "review_id": read.review_id, "review_digest": read.review_digest, "sections": sections,
    });
    let review = Review {
        id: read.review_id,
        digest: read.review_digest,
        promises,
        #[cfg(test)]
        _alive: tests::Alive::new(),
    };
    Ok((review, says))
}

fn permissions(review: &Review, ticked: &[u8]) -> Result<Value, Refused> {
    let OnlyTicked { sections } = request(ticked, "request")?;
    let ticked = selections(sections)?;
    let counts = (review.promises.iter())
        .filter_map(|(key, promise)| Some(promise.permissions(ticked.get(key)?)));
    Ok(counts.sum::<usize>().into())
}

fn behind_ticks(review: &Review, picked: &[u8], ticked: &[u8]) -> Result<(Grants, Value), Refused> {
    let Ticked { sections, place } = request(ticked, "request")?;
    let selections = selections(sections)?;
    let picked = served(picked)?;
    let takes_a_list = Cell::new(false);
    let (grants, says) = grants(place, |place| {
        let asked = ReviewTicks {
            review_id: &review.id,
            review_digest: &review.digest,
            selections: &selections,
            promises: &review.promises,
        };
        let read = review_grants(picked, asked, place).map_err(Refused::OnlyNo)?;
        takes_a_list.set(read.takes_a_list);
        let behind = |its: SectionGrant| Behind {
            of: its.section,
            grant: Ok(its.grant),
        };
        Ok(read.grants.into_iter().map(behind).collect())
    })?;
    let says = json!({
        "grants": says,
        "takes_a_list": takes_a_list.get(),
        "containers_size": containers_size(&all(&grants)?),
    });
    Ok((grants, says))
}

fn all(grants: &Grants) -> Result<Vec<ChoiceGrant>, Refused> {
    let each = grants.all.iter().map(|behind| behind.grant.clone());
    each.collect::<Result<_, _>>().map_err(Refused::OnlyNo)
}

fn sign(grants: &Grants, at: &[u8]) -> Result<(Signing, Value), Refused> {
    let at: SignAt = request(at, "request")?;
    signing(&all(grants)?, None, &at)
}

/// Reads what the ticks in a review can allow.
///
/// # Safety
/// As in [`signed_kit_read`](crate::signed_kit_read), for its one input. The result is freed with [`signed_kit_free_review`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_review(
    review: *const u8,
    review_len: usize,
    reply: *mut Reply,
) -> *mut Review {
    // SAFETY: the caller promises it.
    let review = unsafe { input(review, review_len) };
    let (review, says) = guarded(|| read(review));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    review.map_or(ptr::null_mut(), |review| Box::into_raw(Box::new(review)))
}

/// Says to how many permissions these ticks lead. With none they need no signature.
///
/// # Safety
/// `review` is NULL or comes from [`signed_kit_review`] and isn't freed before this call is over. The rest is as there.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_review_permissions(
    review: *const Review,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) {
    // SAFETY: the caller promises both.
    let (review, request) = unsafe { (review.as_ref(), input(request, request_len)) };
    let review = review.ok_or(Refused::BadRequest("review"));
    let (_, says) = guarded(|| Ok(((), permissions(review?, request)?)));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
}

/// Reads the permissions behind the ticks in a review from the computer's reply for exactly these ticks.
///
/// # Safety
/// As in [`signed_kit_review_permissions`], for both inputs. The result is freed with
/// [`signed_kit_free_grants`](crate::signed_kit_free_grants).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_review_grants(
    review: *const Review,
    picked: *const u8,
    picked_len: usize,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Grants {
    // SAFETY: the caller promises all three.
    let (review, picked, request) = unsafe {
        (
            review.as_ref(),
            input(picked, picked_len),
            input(request, request_len),
        )
    };
    let review = review.ok_or(Refused::BadRequest("review"));
    let (grants, says) = guarded(|| behind_ticks(review?, picked, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    grants.map_or(ptr::null_mut(), |grants| Box::into_raw(Box::new(grants)))
}

/// Makes the bytes for one signature over all of these permissions, whose signed containers go back in the same order.
///
/// # Safety
/// `grants` is NULL or comes from [`signed_kit_review_grants`] and isn't freed before this call is over. The rest is as there. The
/// result is freed with [`signed_kit_free_signing`](crate::records::signed_kit_free_signing).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_sign_grants(
    grants: *const Grants,
    request: *const u8,
    request_len: usize,
    reply: *mut Reply,
) -> *mut Signing {
    // SAFETY: the caller promises both.
    let (grants, request) = unsafe { (grants.as_ref(), input(request, request_len)) };
    let grants = grants.ok_or(Refused::BadRequest("grants"));
    let (signing, says) = guarded(|| sign(grants?, request));
    // SAFETY: the caller promises that `reply` can be written.
    unsafe { reply.write(says) };
    signing.map_or(ptr::null_mut(), |signing| Box::into_raw(Box::new(signing)))
}

/// Frees what a review promises. NULL does nothing.
///
/// # Safety
/// `review` is NULL or comes from [`signed_kit_review`], wasn't freed yet, and nobody uses it any more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn signed_kit_free_review(review: *mut Review) {
    // SAFETY: the caller promises what `free` needs.
    unsafe { free(review) };
}
