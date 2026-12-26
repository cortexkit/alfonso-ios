# Rooms

Rooms are the fleet's meeting and channel transcripts: posts by Fonsos and
the reader, signals such as Agree, and the room's own lifecycle beats. The
phone observes rooms rather than joining them. The home shell embeds
`RoomsListController` (`Alfonso/Rooms/RoomsListView.swift`) as its Rooms
section. It lists every paired computer's rooms. Opening a row sends a
typed `RoomRoute` to the root router, which builds `RoomScreenController`.
That UIKit controller owns the composer and embeds `RoomTranscriptController`.
`RoomsViewModel`
(`Alfonso/Rooms/RoomsViewModel.swift`) drives both, and
`Alfonso/Rooms/ManagementClient+Rooms.swift` holds the typed calls. The wire
shapes live in `Alfonso/Rooms/RoomModels.swift`.

## The list and its counts

Each row of `rooms.list_for_user` carries two counts the list shows: how
many posts are unread (`unreadCount`), and how many of them name the reader
(`mentionCount`), either with `@operator` or with the reader's room display
name. An `@all` post is unread but never a named mention, and the reader's
own posts never count. The phone never counts posts itself; it shows only
what the computer served.

A card shows the unread count as a quiet grey pill, and mentions as a separate
amber pill marked with `@` and its count. Amber is the app's colour for things
waiting on the reader, and a post that names them is; a post that's merely new
isn't. Either pill shows only when its count is above zero.

The list presents `NewRoomSheet` for creating a meeting or channel. The
sheet holds the draft, computer and invitee choices and reports the create
outcome through `RoomsViewModel`. After a successful create, it dismisses
before opening the room if the refreshed list includes it. `RoomsReferenceTests`
covers the UIKit list and creation states; `RoomLifecycleTests` covers
creation and retry.

## Reading a room and marking it read

A room opens on its newest page of posts and reads incrementally from there.
Once the room has been read, its screen follows it while the app is in the
foreground: it opens `rooms.posts_watch` on the room's computer after the
newest post held (`RoomsViewModel.followRoom`), and each notice starts one
read of the posts after that one. While the watch is not open, the screen
reads the room every few seconds. See [Watches](transport.md#watches) for
how the list's own watch (`rooms.watch_for_user`) works beside this one.

The transcript is a collection view. `RoomTranscriptLayout` groups posts
and beats; `RoomRenderWindow` bounds how many held posts are drawn, starting
with the newest. The controller measures rows before applying them and keeps
the first visible post at the same offset when older rows appear above it.
On a notification route with a post sequence, it loads earlier pages when
necessary and scrolls to the addressed row when available.

When the room's newest post is on screen, the phone reports it read with
`rooms.mark_read`, naming the room and that post (`throughSeq`). It sends
once per newer post: showing the same post again, or an older one, sends
nothing. Nothing is sent while the app is in the background, where an
on-screen post is not being read. A computer whose operation list does not
offer `rooms.mark_read` gets no call. A failed send is left for the next
time the newest post shows on screen rather than retried in a loop. An older
position sent to a computer that already moved past it succeeds without
moving anything. The reply carries the room's resulting position and its
current unread and mention counts, so the list updates at once; the next
list read confirms them. `rooms.ack` remains a separate delivery cursor and
is unchanged.

## Samples

The shapes above are pinned against samples the computer's room service
(prefrontal) produced, kept byte for byte in `AlfonsoTests/Fixtures`
and checked against the checksums file in their tag:

- `rooms-operator-read-v1.3`: the observer and member list rows with their
  unread and mention counts, the `mark_read` exchange and its older-position
  no-op, the row after the named post is read, and the two `room_mention`
  push plaintexts. The plaintexts are pinned so the copy stays exact, but
  the app builds no notifications from them.
- `rooms-operator-vectors-v1.6`: complete `rooms.read_for_user` replies, the
  `rooms.invite` and `rooms.remove` exchanges, and an urgent `rooms.post`
  exchange.
- `phone-watch-v1.5`: the prefrontal service's watch notices, including the room
  list rows with the counts above.

Each suite decodes its samples through the production decoders, checks the
files against their `SHA256SUMS`, and verifies the producer pin before building.
The watch tag's commit is pinned in `project.yml`; the other sets pin tag objects,
so a moved sample fails by name.
