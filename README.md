# is_file_driver

intersyntactic's file driver. It takes the file actions the flight director
allows one suit's file driver from the logbook, reads and writes those files
under that suit's root, and records each outcome itself.

- `read` returns the file's text, line endings and byte order mark
  included. A file that isn't UTF-8 is `NothingRan`, never decoded loosely.
  A noncharacter (U+FDD0 to U+FDEF, or the last two code points of a plane)
  can't be recorded, so each is read as U+FFFD and the result says
  `charactersReplaced`; writing that text back would change the file.
- `readBytes` returns the file's exact bytes, and is the way to read a file
  exactly.
- A write through a link to a file whose name holds a noncharacter is
  `NothingRan`: the name could not be recorded.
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

## How it serves

The unit serves the suit's file driver (`<agency>-file-driver-suit-N`) through
is_driver_unit_take_loop. `DRIVER_NAME` must name the suit's own file
driver, or neither the service nor `stopped` starts, so a unit never takes
another suit's actions with this suit's files. The run:

1. writes `driver-process-serving` naming the driver and its run (systemd's
   `$INVOCATION_ID`), then reads the flight director's decisions, takes
   and outcomes. A decision addressed to another driver is skipped from its
   head alone, without reading the rest;
2. for each allow to its driver (a read, a read of bytes, or a write), writes
   a `take` naming its user and a nonce made when the process started, and
   carries out exactly what the decision holds, one action at a time, each
   on an isolate of its own, so a slow disk never holds up its watchdog
   ping;
3. writes `outcome-of-proposed-action` after its take, in the bytes the
   flight director's own codec writes, retried until the logbook answers.
   An outcome that can't be written as an entry is recorded as the take
   loop's fallback in its place, so no action is left without one.

A take an earlier run of the unit left without an outcome is finished by the
next run: a read is read again, a write is recorded as `StoppedPartway` with
nothing known done, and never written again. On SIGTERM the action in hand
finishes and its outcome is written before the process exits. When its unit
stops, `ExecStopPost=` runs `stopped`, which writes `driver-process-stopped`
with the same run and systemd's `$SERVICE_RESULT`.

## What contains it

It runs as a user of its own per suit, `<agency>-file-driver-suit-N`, in the suit's
group. That group is the wall: a read or write reaches what the group can
and no more. The loop's programs run as `<agency>-suit-N`, which must be able to
write neither a `take` nor an outcome: the logbook's senders table, which
infra keeps, gives those kinds to the driver's user and must never give them
to a suit's.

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

The flight director refuses a path whose text leaves the root. Within the group's
reach, this driver opens every path from a handle on the root, through
[is_folder_held_open](https://pub.dev/packages/is_folder_held_open), and lets
the kernel resolve it: `openat2` with `RESOLVE_BENEATH` on Linux (5.6 or later),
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
rather than answer every action `NothingRan` or serve unconfined.

## Running it

systemd starts `<agency>-file-driver@N` with its suit's program unit
(infra's): the template carries the agency and the instance is the suit's
number, or `root` on a one-user box (`<agency>-file-driver@root`). It runs
as `<agency>-file-driver-suit-N`, with:

- `<agency>-file-driver-suit-N`'s own group as its primary group, and `<agency>-suit-N`,
  `readers` and `senders` as supplementary groups, so nothing it makes
  outside the root is the suit's group's;
- the driver's program (Dart, the package cache it runs from) and its
  unit's files not writable by `<agency>-suit-N`;
- `fs.protected_hardlinks` and `fs.protected_symlinks` at 1, so the loop's
  programs can't hard-link a file of the driver's, or plant a link it
  follows in a shared folder such as `/tmp`;
- `LimitCORE=0`, so a crash leaves no dump of what the driver held;
- `FILE_DRIVER_SUIT`: `<agency>-suit-N`;
- `FILE_DRIVER_ROOT`: the suit's root, its home `/home/<agency>-suit-N`;
- `DRIVER_NAME`: `<agency>-file-driver-suit-N`, or `<agency>-file-driver-root`
  when `FILE_DRIVER_SUIT` is `root` on a one-user box;
- `LOGBOOK_WRITE_SOCKET` and `LOGBOOK_READ_SOCKET`: the logbook's sockets;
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
  or one action, has taken the whole interval, so a hung driver is stopped
  without a core dump of what it held. `NotifyAccess=all` lets any process
  in the driver's own unit tell systemd it is alive, which is why the
  loop's programs must run in a unit of their own;
- `ExecStopPost=` running `stopped` with the same `FILE_DRIVER_SUIT`,
  `DRIVER_NAME` and write socket.

The service is `dart run is_file_driver:service`; `stopped` is
`dart run is_file_driver:stopped`.
