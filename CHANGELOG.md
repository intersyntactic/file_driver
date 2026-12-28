# Changelog

## 0.16.0

- **Breaking:** `FileTakeEntries`, `AllowedFileAction.read` and
  `fileDriverServing` take or return is_driver_vocabulary's `FileDriver`,
  where is_driver_unit_take_loop had it. Moves to is_driver_unit_take_loop
  ^0.11.0, is_flight_director_entries ^0.6.0, is_file_request_vocabulary
  ^0.10.0, is_logbook_client ^0.17.0, is_logbook_vocabulary ^0.12.0 and
  is_outcome_vocabulary ^0.6.0.
- The service's stderr says when its logbook subscription ends and when it
  has caught up again, the first time at start included, so a logbook
  restart reads in the journal as `subscription ended; subscribing again
  after <hex>`, then `caught up after <hex>`.
- The kernel calls that keep every action beneath the root come from
  is_folder_held_open ^0.2.0, where this package had its own copy. A folder
  or file closed twice, or used once closed, is now a `StateError` rather
  than a call on another file's descriptor.
- A write through a link whose file can't be found again under the root,
  such as one moved or removed since it was opened, says so, where some said
  the path was outside the root. On macOS, that includes a file the driver
  may write but not read.

## 0.15.0

- For r4: every user name starts with its agency
  (is_trajectory_os_user_vocabulary ^0.4.0). `FILE_DRIVER_SUIT` is
  `<agency>-suit-N` (or `root`), and `DRIVER_NAME` the suit's file
  driver's user, `<agency>-file-driver-suit-N` (or
  `<agency>-file-driver-root`). A name with no agency is refused, and both
  the service and `stopped` exit 78 unless `DRIVER_NAME` names a file
  driver serving `FILE_DRIVER_SUIT`. Moves to is_driver_unit_take_loop
  ^0.9.0, is_file_request_vocabulary ^0.9.0 and is_flight_director_entries
  ^0.4.0 (a sign-in is an account, so the lock takes is_account_vocabulary
  0.2.0, is_web_request_vocabulary 0.13.0, is_conversation_vocabulary
  0.14.0 and is_model_vocabulary 0.10.0).

## 0.14.0

- For r4: decisions are the flight director's, kind
  `flight-director-decision-on-action`, read through
  is_flight_director_entries ^0.2.0 in place of is_airlock_api. A decision
  for another driver is skipped from its head alone. Moves to checked_json
  ^0.7.6, is_driver_unit_take_loop ^0.8.0, is_logbook_client ^0.16.0,
  is_logbook_vocabulary ^0.11.0 (in place of is_logbook_format),
  is_node_vocabulary ^0.1.0 (in place of is_shapes), is_outcome_vocabulary
  ^0.5.0, is_file_request_vocabulary ^0.8.0,
  is_relative_path_vocabulary ^0.2.2 and is_trajectory_os_user_vocabulary
  ^0.3.0 (in place of is_pool_user_vocabulary).
- A file read keeps its text with U+FFFD in place of each noncharacter, and
  the result says `charactersReplaced`; only `readBytes` is exact.
- A write through a link to a file whose name holds a noncharacter is
  refused as unrecordable, no longer as outside the root.
- An outcome that can't be written as an entry is recorded as the take
  loop's fallback.
- Grant mode is gone. The service and `stopped` need `DRIVER_NAME`, naming
  the suit's own file driver, and the logbook's `LOGBOOK_WRITE_SOCKET` and
  `LOGBOOK_READ_SOCKET`; without `DRIVER_NAME` both exit 78.
  `FILE_DRIVER_LOGBOOK_WRITE_SOCKET` and `FILE_DRIVER_LOGBOOK_READ_SOCKET`
  are no longer read. `FileDriver` (the grant server), `outcomeOfGrant`
  and the grant kinds are removed.
- `NothingRan` and `StoppedPartway` that the driver passes on keep
  `whatWouldFixIt`. The driver never sets it, so what it writes is what
  0.13.2 wrote.
- No longer depends on is_driver_version_check or
  is_unix_socket_user_check: `TakeBody`, `TakeNonce` and `UserId` come
  from is_logbook_vocabulary.

## 0.13.2

- Locked to the checked_json 0.6 window's amended list (r2, frozen 19:14
  11 Dec): `is_airlock_api: ^0.39.0`, locking is_airlock_api 0.39.0 and
  is_driver_unit_take_loop 0.3.3. Every package on the list that
  file_driver locks is at its listed version.
- is_airlock_api 0.39.0: a decision-kind entry may now be the airlock's
  refusal of an undecided entry, which `readForDriver` reads as
  `NotForThisDriver`, so the driver skips it as it skips a deny. The
  outcome codec is unchanged.
- is_driver_unit_take_loop 0.3.3: when the driver throws while carrying
  out an action, the outcome names only the exception's type, not its
  text, which may quote the action's input.
- A subscription to the logbook is timed for the watchdog from when
  `subscribe` returns, so a `subscribe` that throws can't leave the
  driver looking stuck.

## 0.13.1

- Locked to the checked_json 0.6 window's frozen list (r2):
  is_airlock_api ^0.38.0 and is_driver_version_check ^0.5.0, locking
  is_content_id 0.2.1, is_conversation_vocabulary 0.9.0 and
  is_driver_unit_take_loop 0.3.1 with them. No code of file_driver's
  changes; the two names it takes from is_driver_version_check,
  `TakeBody` and `TakeNonce`, are unchanged.

## 0.13.0

- The release after the dispatch cutover: checked_json ^0.6.0 and the
  packages that moved with it (is_shapes ^0.8.0, is_outcome_vocabulary
  ^0.3.0, is_file_request_vocabulary ^0.6.0, is_logbook_client ^0.12.0,
  is_airlock_api ^0.37.0, is_driver_unit_take_loop ^0.3.0), locked to the
  checked_json 0.6 window's list (is_logbook_format 0.5.2,
  is_web_request_vocabulary 0.7.0).
- `is_logbook_format: ^0.5.2`: a take sender must know 0.5.2's final
  refusals (`take-body`, `take-user-not-sender`,
  `driver-version-expected-body`), or it retries them forever.
- is_airlock_api 0.37.0's refusals of a decision name its path and what
  was wanted, never the input.
- A grant that can't be read answers `NothingRan` naming the path of what
  was wrong. An unknown key is refused by the object holding it, with a
  count, never by the key itself.
- An outcome's output is non-null: the take path carries its output as a
  `JsonValue`. A `StoppedPartway` whose `done` is unknown is written with
  no `done` key.

## 0.12.1

- Locked to the dispatch cutover's list: is_driver_unit_take_loop 0.2.1,
  is_model_vocabulary 0.6.0, is_web_address_vocabulary 0.2.0. No range
  and no code of file_driver's changes. Take loop 0.2.1 sends a take or an
  outcome again after a wait when the logbook refuses it as
  `taking-driver-process-alive`, rather than giving up, and its waits
  between retries no longer accumulate listeners.

## 0.12.0

- With `DRIVER_NAME` set, the unit takes the file actions the airlock
  allows its suit's file driver through is_driver_unit_take_loop
  (`FileTakeEntries`, `OneFileActionAtATime`), and `stopped` writes
  `driver-process-stopped`. `DRIVER_NAME` must be the suit's own
  `file-driver-suit-N`, or neither starts (exit 78). Unset, today's grant
  path runs unchanged. The logbook refuses a driver's take until its step
  B part 3, so the new way isn't yet run end to end.
- In that mode the watchdog times each logbook write until it is answered
  and each subscription until it first delivers, as well as the file
  action in hand. On SIGTERM the action in hand finishes; actions still
  waiting their turn answer `NothingRan`.
- `is_file_request_vocabulary: ^0.5.0` and `is_outcome_vocabulary: ^0.2.0`;
  an outcome's JSON is unchanged.
- New dependencies: is_airlock_api ^0.34.0, is_driver_unit_take_loop
  ^0.2.0, is_driver_version_check ^0.4.0, is_unix_socket_user_check ^0.2.1.

## 0.11.7

- `is_logbook_client: ^0.11.0` and `is_logbook_format: ^0.5.0`, the driver
  vocabulary rename. The wire and the write path are unchanged. The
  format's renamed and new refusals arrive as `WriteRefused`, which the
  driver already stops on.

## 0.11.6

- `is_logbook_client: ^0.10.0` and `is_logbook_format: ^0.3.0`. The wire
  and the write path are unchanged. The client's two new refusals
  (pool-body, not-pool-member) arrive as `WriteRefused`, which the driver
  already stops on.

## 0.11.5

- `is_logbook_client: ^0.9.0`, which reads the logbook's answer to a write
  with is_logbook_format's `WriteAnswer`. A refusal line it can't read is
  now `Unanswered` instead of `WriteRefused`; the driver stops on either,
  so nothing it does changes.

## 0.11.4

- Each grant is carried out on an isolate of its own. Every read and write
  is a kernel call that holds its isolate until it returns, so a slow disk
  used to stop the watchdog's ping too, and systemd stopped a driver that
  was only waiting on the disk. A grant that outlasts the watchdog's
  interval still stops the driver, as before.
- `FileDriver` takes `answerGrant`, which carries a grant out:
  `answerOnAnotherIsolate` unless given.

## 0.11.3

- `is_logbook_client: ^0.8.0`, so the driver reads an is_logbook 0.7.2 or
  later service, which can answer `tip` with `nochain`. The driver never
  asks for a tip, so nothing it does changes.

## 0.11.2

- A write no longer locks the loop's programs out of their own file. The
  new file is the driver's, so they reach it through the group: it keeps
  the old file's group, and the group gets what the owner had (`0760`
  becomes `0770`, `0600` becomes `0660`). Before, a `0760` file lost its
  execute bit for them, and in a folder with setgid cleared every file the
  driver wrote took the driver's own group and shut them out.
- A file or folder a write makes takes its folder's group, set by the
  driver rather than left to setgid.
- A change of group the driver may not make (a file whose group it is not
  in) is `NothingRan`, with nothing changed.

## 0.11.1

- Published to pub.dev. No change to what the driver does.
- The design note moves from `docs/` to `doc/`, pub's layout.

## 0.11.0

- Every read and write opens its path from a handle on the root, and the
  kernel resolves it beneath the root (`openat2` with `RESOLVE_BENEATH` on
  Linux 5.6 or later, `O_RESOLVE_BENEATH` on macOS), refusing any step
  above it in the same call as the open. A link swapped between a check and
  the open can no longer lead out. No longer depends on is_path_confinement.
- An absolute link is `NothingRan`, even one naming a place inside the
  root. A relative link inside is followed as before.
- A link to nothing is `NothingRan` for a write; it was replaced by a file.
- A named pipe or device is `NothingRan` at once, read or write; a read of
  a pipe waited for a writer.
- The folders a write makes are built, with its file, under a
  `.file-driver-*` name, and appear in one rename that never replaces
  anything. A failed write leaves none behind, and a folder the loop's
  programs make meanwhile is theirs: the write is `NothingRan` and their
  folder stays.
- Checking an existing file can be written no longer opens it to append,
  which could create one removed in between.
- Into a folder that exists, the new text goes to one file created beside
  the target, which the rename consumes: no `.file-driver-*` folder is left
  after a write that succeeds.
- A write through a link whose file is removed or swapped before the driver
  checks it is `NothingRan`: the file at the name must be the one the link
  led to. The rename that publishes is still by name.
- New files are `0660` and new folders `2770`, set by the driver, whatever
  its umask (as long as the umask leaves the owner's own bits).
- The service exits 78 at start unless the kernel opens and stats beneath
  the root and refuses a step above it (an old kernel, a system call filter
  without `openat2`, a system the driver doesn't know).
- `FilesUnderRoot`'s `writeFileBytes` is given the bytes and a function that
  writes them to the new file, in place of a `File`.

## 0.10.0

- Requires is_logbook_client `^0.7.0` and is_logbook_format `^0.2.0`.
  Deploy it before or with the is_logbook 0.7.0 service, whose read socket
  checks who reads: client 0.6.0 throws on a reader that isn't `*`. The
  driver's user then needs a `reads:` line in the sender table.
- Exports three unmodifiable sets, so infra builds the lines from the code:
  `kindsTheFileDriverSubscribesTo` (`file-request-granted`, what `serve`
  asks to be delivered); `kindsTheFileDriverReads`, what the `reads:` line
  lists, which adds `file-driver-serving`, since the subscription starts
  after the driver's own `serving` and the logbook refuses a start the
  reader may not see; and `kindsTheFileDriverWrites`, what its sender
  lines list.
- Requires is_file_request_vocabulary `^0.4.0` and is_pool_user_vocabulary
  `^0.2.0`, where a `Suit` is a pooled `suit-<n>` or `OneUser.root`. On a
  box with no pools, `FILE_DRIVER_SUIT=root` runs root's driver, which
  takes the grants naming `root`.

## 0.9.0

- The file grant entries are is_file_request_vocabulary `^0.3.0`'s types,
  the ones the airlock reads and writes, in place of this package's own
  copies. `Suit` comes from is_pool_user_vocabulary; `Run`, the four
  bodies and their kinds from is_file_request_vocabulary. This package no
  longer exports `Suit`, `Run`, `readGrant`, `readGrantAddress` or the
  body functions. Every entry it writes is the same bytes as before.
- `FilesUnderRoot.answer` takes a `FileRequest`. A grant is decoded whole
  by `outcomeOfGrant`, so a request that doesn't decode is answered
  `NothingRan` with `not a grant:` naming `request.<field>`, where 0.8
  said `not a file request:` naming `<field>`.
- A grant body that names a key twice, or holds an unsafe integer, is
  passed over, as in 0.8: only the airlock writes grants, through the
  vocabulary's `toJson`, so such a body comes from a broken writer, and
  neither value of a repeated `proposed` is safe to answer.
- `stopped` records the stop whatever `SERVICE_RESULT` holds: a value
  that isn't lowercase words joined by hyphens is recorded as `unknown`,
  and the value given goes to stderr.
- The package exports `entryBody` and `jsonObjectOfBody`, the byte
  helpers the bins share.

## 0.8.1

- Requires is_logbook_client `^0.6.0`, which no longer re-exports other
  packages' types. `Kind` now comes from is_logbook_format and `ObjectId`
  from is_content_id, each a direct dependency. No behaviour change.

## 0.8.0

- The driver takes its suit's grants from the logbook instead of listening on
  a socket for the airlock, as docs/file-grants-through-the-logbook.md
  designs. It writes `file-driver-serving` with its run's
  `$INVOCATION_ID`, then for each `file-request-granted` naming its suit
  writes `file-request-taken`, carries the request out, and writes
  `outcome-of-proposed-action` extending its `taken`. A new `stopped`
  command, for `ExecStopPost=`, writes `file-driver-stopped`.
- It runs as `file-driver-suit-N`, not `suit-N`. `FILE_DRIVER_SOCKET` and
  `FILE_DRIVER_CALLER` are gone, and so is the caller check;
  `FILE_DRIVER_SUIT`, `FILE_DRIVER_LOGBOOK_WRITE_SOCKET` and
  `FILE_DRIVER_LOGBOOK_READ_SOCKET` are new. With `WatchdogSec=` it tells
  systemd it is alive, and stops telling it once one grant has taken the
  whole interval.
- The reads and writes are unchanged, now in `FilesUnderRoot`, whose
  `answer` gives the outcome entry's `result` in the bytes 0.7.0 answered.
- Deploy only with an airlock that writes the suit on its grants and answers
  for a stopped driver (https://github.com/intersyntactic/airlock/pull/76),
  and with infra's users, sender-table lines and units for this design. A
  0.7.x airlock still calls the socket this version no longer has.
- A replaced file keeps only its read, write and execute bits, never
  setuid, setgid or sticky: the new file is the driver's own user's now.

## 0.7.1

- Requires is_file_request_vocabulary `^0.2.1`, which refuses a write whose
  text holds a lone surrogate, naming `file.text`. The driver wrote it as
  U+FFFD, so the logbook and the disk disagreed. 0.7.0 refused such a
  path already; this closes the text. Every request 0.7.1 still accepts
  gets the same answer, byte for byte.

## 0.7.0

- Requires is_file_request_vocabulary `^0.2.0` and is_relative_path_vocabulary
  `^0.2.1`, which decode strictly. A request with an unknown key, an unknown
  kind, a key from another kind, a path not in normal form (`./a.txt`,
  `gone/../kept.txt`), or a path holding a NUL or a lone surrogate (which
  the file system would store as a different name) is now `NothingRan`
  naming the field, where 0.6.2 accepted it. An airlock on 0.1.0 builds
  paths in normal form, so the two still interoperate; only a path with a
  NUL or a lone surrogate, which 0.1.0 passes through, is now refused.
  Answers are byte for byte the same as 0.6.2's.

## 0.6.2

- Depends on the vocabularies is_effects was split into, in place of
  is_effects: is_outcome_vocabulary, is_relative_path_vocabulary and
  is_file_request_vocabulary, each `^0.1.0`. Nothing on the wire changes:
  every key and kind the file and outcome codecs write is the same as in
  is_effects 0.17.0. The 0.6.0 rule still holds: deploy only where the
  airlock is on is_effects 0.15.0 or later, or on these vocabularies.

## 0.6.1

- Requires is_effects `^0.17.0`. Nothing on the wire changes from 0.6.0:
  0.16.0 stopped re-exporting other vocabularies (file_driver used none of
  them) and 0.17.0 removed two reply interfaces it never implemented. A
  0.6.0 or 0.6.1 driver and an airlock on 0.15.0 to 0.17.0 read each other
  the same. The 0.6.0 rule still holds: deploy only where the airlock is on
  is_effects 0.15.0 or later.

## 0.6.0

Breaking: the wire's `{"kind": "refused"}` is gone, so deploy this only
after the airlock is on is_effects 0.15.0. An older airlock can't read
`nothingRan`; a 0.15.0 airlock still reads an older driver's `refused`.

- Requires is_effects `^0.15.0`, where `Outcome` splits on whether the world
  changed. Every read failure, and every write refused before it touches the
  disk, is `NothingRan` (`{"kind": "nothingRan", "why": ...}`).
- A write that fails after making the folders it is in removes them again,
  deepest first and only while empty, so it can answer `NothingRan`. One it
  can't remove makes it `StoppedPartway` with `done` null, naming the
  folders left behind.
- A write's scratch folder that can't be removed no longer escapes as an
  error: after a write that landed it is logged to stderr and the write is
  still `Ran`; after one that failed, it is named in a `StoppedPartway`.
- `FileDriver.start` takes `writeFileBytes`, what puts a write's bytes in
  its new file, so a test can make the disk fail.

## 0.5.3

- Requires is_unix_socket_user_check `^0.2.1`. A caller the driver refuses
  is logged to stderr on one line with the reason (not the allowed user, or
  a user that couldn't be read); before, the socket closed without a word.
- A path that leaves the root is refused as "<path> is outside the root".
- `tool/corpus_check.dart` reads every file under some folders through a
  driver on its socket, checks the text or refusal against the bytes on
  disk, writes each text back and checks the bytes match and nothing is
  left beside them.

## 0.5.2

- Locks is_effects 0.14.3, so it matches the other builds deployed beside
  it. Nothing else changed.

## 0.5.1

- Requires is_effects `^0.14.2`, so its lock matches the other builds
  deployed beside it. Nothing else changed.

## 0.5.0

- `write` is atomic: the text goes to a new file in a fresh folder beside
  the target, which is renamed over it, so a reader or a crash sees the
  whole old file or the whole new one, never a part.
- The new file takes the replaced file's permission bits (through libc
  `chmod`, which dart:io lacks), so a private file stays private and a
  script stays executable.
- A link inside the tree is written through to its file and kept, not
  replaced by a file.
- A file the suit cannot write is still refused, though a rename alone
  would replace it.
- A hard link to the replaced file keeps the old text: the rename gives the
  path a new file.

## 0.4.0

- Requires is_effects `^0.14.1`, whose `FileRequest` and
  `encodeFileRequest` / `decodeFileRequest` replace this package's own
  request codec, so the airlock's caller and the driver share one. The wire
  is unchanged.

## 0.3.0

- `FileDriverSocket` and `OutcomeUnknown` are gone: the airlock holds its
  own caller of the socket. The wire is unchanged.

## 0.2.0

- Requires is_effects `^0.13.0`, so a package depending on is_file_driver
  moves with it. Nothing in `ReadsAndWritesFiles` changed.

## 0.1.0

- `FileDriver`: a service on a Unix socket, answering only its caller's
  user, that reads and writes files under one root. It refuses a path that
  leaves the root through a symlink at the moment of reading or writing, and
  a file or text over its size cap. A text read keeps a leading byte order
  mark.
- `FileDriverSocket`: the airlock's side of that socket, its
  `ReadsAndWritesFiles`.
- `FileDriver.start` takes its caller as a `UserId` from
  is_unix_socket_user_check, and a connection whose user the kernel can't
  name is turned away. The service exits 78 when `FILE_DRIVER_CALLER`
  resolves to a uid that names no one user (65534, 4294967294, 4294967295).
- Requires is_effects `^0.12.0`, the version the airlock depends on.
