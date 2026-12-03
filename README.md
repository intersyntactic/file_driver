# is_file_driver

intersyntactic's file driver. It takes one suit's file grants from the
logbook, reads and writes the files the airlock has decided under that
suit's root, and records each outcome itself. The design is
[docs/file-grants-through-the-logbook.md](docs/file-grants-through-the-logbook.md).

- `read` returns the file's exact text, line endings and byte order mark
  included. A file that isn't UTF-8 is `NothingRan`, never decoded loosely.
- `readBytes` returns the file's exact bytes.
- `write` writes the text as UTF-8, creating the folders it is in, and says
  whether it replaced a file. It writes a new file beside the old one and
  renames it over, so a reader sees the whole old file or the whole new
  one. The new file keeps the old one's permissions, a link inside the root
  is written through and kept, and a file the driver cannot write is
  `NothingRan`.
- A write that fails removes the folders it made, so it answers
  `NothingRan`. If one of them can't be removed (something else has been
  put in it since), it answers `StoppedPartway`, naming the folders it left.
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
2. carries the request out under the root;
3. writes `outcome-of-proposed-action`, extending its `taken`, with the body
   agent_loop matches to its proposal: `{"proposed", "result"}`.

A write it can't be sure of stops the driver rather than guess. When its
unit stops, `ExecStopPost=` runs `stopped`, which writes
`file-driver-stopped` with the same run and systemd's `$SERVICE_RESULT`. The
airlock then answers whatever the run left: `NothingRan` for a grant it
never took, `StoppedPartway` for one it took.

## What contains it

It runs as a user of its own per suit, `file-driver-suit-N`, in the suit's
group. That group is the wall: a read or write reaches what the group can
and no more. The loop's programs run as `suit-N`, which can neither read
grants nor write answers, since the logbook refuses them both.

The airlock refuses a path whose text leaves the root. This driver refuses
one that leaves it through a symlink, at the moment it reads or writes, by
resolving the path to a real one with `isInsideTree` from
[is_path_confinement](https://pub.dev/packages/is_path_confinement). That
check guards against mistakes; it is not the wall. A link can be swapped
between the check and the open, which is why one driver runs per suit, and
not one privileged driver for every suit.

## Running it

systemd starts `file-driver@suit-N` with its suit's program unit (infra's),
as `file-driver-suit-N`, with:

- `FILE_DRIVER_SUIT`: `suit-N`;
- `FILE_DRIVER_ROOT`: the suit's root, `/srv/<root>/suit-N`;
- `FILE_DRIVER_LOGBOOK_WRITE_SOCKET` and `FILE_DRIVER_LOGBOOK_READ_SOCKET`:
  the logbook's sockets;
- `FILE_DRIVER_MAX_BYTES`: optional, the cap above;
- `UMask=0007`: the driver and the loop's programs are different users in
  the suit's group, so what one makes must stay readable and writable by
  the group. Under the usual `0022`, a file the driver writes would be one
  the loop's programs can't change;
- `WatchdogSec=` (at least a second), `NotifyAccess=all` and
  `WatchdogSignal=SIGKILL`: it tells systemd it is alive at half that
  interval, through `systemd-notify`, and stops telling it once starting,
  or one grant, has taken the whole interval, so a hung driver is stopped
  without a core dump of what it held;
- `ExecStopPost=` running `stopped` with the same `FILE_DRIVER_SUIT` and
  write socket.

The service is `dart run is_file_driver:service`; `stopped` is
`dart run is_file_driver:stopped`.
