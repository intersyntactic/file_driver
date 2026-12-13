# is_file_driver

intersyntactic's file driver. It takes one suit's file grants from the
logbook, reads and writes the files the airlock has decided under that
suit's root, and records each outcome itself. The design is
[doc/file-grants-through-the-logbook.md](doc/file-grants-through-the-logbook.md).

- `read` returns the file's exact text, line endings and byte order mark
  included. A file that isn't UTF-8 is `NothingRan`, never decoded loosely.
- `readBytes` returns the file's exact bytes.
- `write` writes the text as UTF-8, creating the folders it is in, and says
  whether it replaced a file. It writes a new file beside the old one and
  renames it over, so a reader sees the whole old file or the whole new
  one. The new file is the driver's, so the suit reaches it through its
  group: it keeps the old one's group and permissions, the group also gets
  what the owner had (`0760` becomes `0770`), and it is never setuid, setgid
  or sticky. A file or folder it makes takes its folder's group, even where
  setgid was cleared; a file with no old one is `0660` and a folder it
  makes is `2770`, whatever the umask, as long as the umask leaves the
  owner's own bits (any of `0007`, `0022`, `0077`). A relative link inside the root is written
  through and kept, and a write through it is refused if, by the time the
  driver looks, the file the link led to was removed or swapped. A swap
  after that, before the rename, is the same as one after the write: the
  rename replaces whatever has the name, as any write by name does. A link to nothing, a file the driver cannot write, and anything that
  isn't a regular file (a named pipe, a device) are `NothingRan`.
- The folders a write has to make are built, with the file, under a
  `.file-driver-*` name, and appear in a single rename that never replaces
  anything. If the driver dies before that rename, what it built is the
  suit's group's to remove. A write that fails leaves no folder behind and never
  touches one anyone else made, so it answers `NothingRan`; if it can't
  remove what it built, it answers `StoppedPartway`, naming what it left.
- A file holding more than the cap (`FILE_DRIVER_MAX_BYTES`, 8 MiB unless
  set) is `NothingRan`, and so is a text that large: every byte is recorded.
- A grant whose request doesn't decode strictly (an unknown key, a path not
  in normal form, a NUL or a lone surrogate) is `NothingRan`, naming the
  field.

## How it serves

Each run writes `file-driver-serving` naming its suit and its run (systemd's
`$INVOCATION_ID`), then reads `file-request-granted` from that entry on. For
each grant naming its suit, one at a time, it:

1. writes `file-request-taken`, extending the grant. If the logbook refuses
   it as not the tip, the airlock answered first, and the grant is left
   alone;
2. carries the request out under the root, on an isolate of its own, so a
   slow disk holds up only that grant and never its watchdog ping;
3. writes `outcome-of-proposed-action`, extending its `taken`, with the body
   agent_loop matches to its proposal: `{"proposed", "result"}`.

A write it can't be sure of stops the driver rather than guess. When its
unit stops, `ExecStopPost=` runs `stopped`, which writes
`file-driver-stopped` with the same run and systemd's `$SERVICE_RESULT`. The
airlock then answers whatever the run left: `NothingRan` for a grant it
never took, `StoppedPartway` for one it took.

## From the cutover: taking allowed actions

With `DRIVER_NAME` set, the unit serves the suit's file driver
(`file-driver-suit-N`) through is_driver_unit_take_loop instead, and the
grant kinds above go unused. `DRIVER_NAME` must name the suit's own file
driver, or neither the service nor `stopped` starts, so a unit never takes
another suit's actions with this suit's files. The run:

1. writes `driver-process-serving` naming the driver and its run, then reads
   the airlock's decisions, takes and outcomes;
2. for each allow to its driver (a read, a read of bytes, or a write), writes
   a `take` naming its user and a nonce made when the process started, and
   carries out exactly what the decision holds, one action at a time, each
   on an isolate of its own;
3. writes `outcome-of-proposed-action` after its take, in the bytes the
   airlock's own codec writes, retried until the logbook answers.

A take an earlier run of the unit left without an outcome is finished: a
read is read again, a write is recorded as `StoppedPartway` with nothing
known done, and never written again. On SIGTERM the action in hand finishes
and its outcome is written before the process exits. `stopped` writes
`driver-process-stopped`.

The logbook accepts a driver's take onto a decision only from is_logbook
step B part 3. Until then a take is refused as not the owner, so this mode
can be tested but not run end to end.

## What contains it

It runs as a user of its own per suit, `file-driver-suit-N`, in the suit's
group. That group is the wall: a read or write reaches what the group can
and no more. The loop's programs run as `suit-N`, which can neither read
grants nor write answers, since the logbook refuses them both.

The wall runs one way. Being in the suit's group lets the driver reach the
suit's files; it gives the loop's programs nothing over the driver, since
stopping, tracing or reading the memory of a process takes being its user.
That holds while the box keeps the driver's own things out of the group's
reach, as [Running it](#running-it) lists.

An outcome says what the driver did, not what the root holds afterwards.
The loop's programs can write any file in the root the driver can, at any
moment, including between the driver's write and its outcome. They can
swap the `.file-driver-*` file it staged before the rename puts it in
place, and the outcome still says the driver wrote it. That gives them no
reach they lacked, since they could write that name themselves; it only
makes the record wrong about their own file. Staging in a folder only the
driver can write would close it, but a driver that died mid-write would
then leave a folder the suit couldn't remove.

The airlock refuses a path whose text leaves the root. Within the group's
reach, this driver opens every path from a handle on the root and lets the
kernel resolve it: `openat2` with `RESOLVE_BENEATH` on Linux (5.6 or later),
`openat` with `O_RESOLVE_BENEATH` on macOS. The kernel follows each link but
refuses any step above the root, by `..` or through a link, in the same call
that opens the file, so a link swapped in between can't lead out. It
refuses every absolute link too, even one naming a place inside the root:
that text names where the root happens to be mounted. What the kernel checks
is where a path leads when it is opened: a folder the loop's programs move
out of the root after the driver opened it takes that write with it. It is
still a folder their group can write, so the write reaches nothing they
couldn't. When it starts, the service checks that the kernel opens and
stats beneath the root and refuses a step above it, and exits 78 if not,
rather than answer every grant `NothingRan` or serve unconfined.

## Running it

systemd starts `file-driver@suit-N` with its suit's program unit (infra's),
as `file-driver-suit-N`, with:

- `file-driver-suit-N`'s own group as its primary group, and `suit-N`,
  `readers` and `senders` as supplementary groups, so nothing it makes
  outside the root is the suit's group's;
- the driver's program (Dart, the package cache it runs from) and its
  unit's files not writable by `suit-N`;
- `fs.protected_hardlinks` and `fs.protected_symlinks` at 1, so the loop's
  programs can't hard-link a file of the driver's, or plant a link it
  follows in a shared folder such as `/tmp`;
- `LimitCORE=0`, so a crash leaves no dump of what the driver held;
- `FILE_DRIVER_SUIT`: `suit-N`;
- `FILE_DRIVER_ROOT`: the suit's root, its home `/home/suit-N`;
- `FILE_DRIVER_LOGBOOK_WRITE_SOCKET` and `FILE_DRIVER_LOGBOOK_READ_SOCKET`:
  the logbook's sockets; or, from the cutover, `DRIVER_NAME`
  (`file-driver-suit-N`) with `LOGBOOK_WRITE_SOCKET` and
  `LOGBOOK_READ_SOCKET` instead, never both;
- `FILE_DRIVER_MAX_BYTES`: optional, the cap above;
- `UMask=0007` on the program units: the driver and the loop's programs are
  different users in the suit's group, so what one makes must stay readable
  and writable by the group. The driver sets its own files' and folders'
  permissions, so its umask matters only if it takes the owner's bits;
- a system call filter, if the unit has one, that allows `openat2`;
- no `RestrictSUIDSGID=true`. systemd enforces it with a seccomp filter
  that can't read `openat2`'s flags, which sit behind a pointer, so it
  refuses every `openat2` with `ENOSYS` and the driver exits 78 at start
  ("cannot open files beneath the root: … Function not implemented"). It
  would also refuse the setgid folders (2770) the driver makes. A setuid or
  setgid bit is made harmless instead by `NoNewPrivileges=` on every unit
  that reaches the root, and `NoExecPaths=` on the root for the suit;
- `WatchdogSec=` (at least a second), `NotifyAccess=all` and
  `WatchdogSignal=SIGKILL`: it tells systemd it is alive at half that
  interval, through `systemd-notify`, and stops telling it once starting,
  or one grant, has taken the whole interval, so a hung driver is stopped
  without a core dump of what it held. `NotifyAccess=all` lets any process
  in the driver's own unit tell systemd it is alive, which is why the
  loop's programs must run in a unit of their own;
- `ExecStopPost=` running `stopped` with the same `FILE_DRIVER_SUIT` and
  write socket.

The service is `dart run is_file_driver:service`; `stopped` is
`dart run is_file_driver:stopped`.
