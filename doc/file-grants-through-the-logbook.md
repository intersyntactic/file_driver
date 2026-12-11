# File grants through the logbook

How the airlock gets a granted file action to the file driver without a
socket into it, while the logbook stays true about what the driver did.
It spans the airlock, the file driver and infra, each built in its own
repo. The driver's part is is_file_driver from 0.8.0 and the airlock's is
https://github.com/intersyntactic/airlock/pull/76; neither is deployed
until infra's part (below) is.

## What was true before it

- Only the `readers` group can reach the logbook's read socket, which sends
  every entry. Only users the sender table lists for a kind may write it.
  A logbook `Entry` does not record who wrote it.
- `subscribe <kinds> from <id>|start` sends every entry of those kinds after
  that point, then `CaughtUp`, then each new one as it is written.
- The file driver ran as `suit-N`, in `file-driver@suit-N`, listened on a
  socket and answered only the airlock's user (is_file_driver 0.7). The
  loop's programs run as `suit-N`, in `program-contained@suit-N` or
  `program-open@suit-N`.
- On airlock main before
  https://github.com/intersyntactic/airlock/pull/76, an allowed file action
  got a `file-request-granted` entry extending the decision, and no
  outcome. Nothing took the grant, so the loop waited for an outcome that
  never came (https://github.com/intersyntactic/airlock/issues/65).

## The rule this design keeps

The logbook is true about what the driver did, not only about what the
airlock granted. Only the file driver for a grant's suit answers that grant,
and only once. The loop's programs cannot answer it.

## The shape

    loop ──proposal──▶ logbook ◀──grant── airlock
                        │   ▲               ▲
              (readers) │   │ (senders)     │ answers a grant whose
                        ▼   │ taken,        │ driver is not serving
              file-driver-suit-N  outcome   │
              (own user, in group suit-N) ──┘ serving, stopped

The driver is a user of its own, `file-driver-suit-N`, in `readers`,
`senders` and group `suit-N`. It subscribes to the logbook itself and writes
its own outcomes. There is no program between it and the logbook, and no
socket into it.

The loop's programs stay `suit-N`, in neither `readers` nor `senders`. They
can't read a grant or write an answer, because the logbook refuses them.
Nothing has to tell the driver apart from the loop's programs by unit: they
are different users.

On a box one person owns and trusts the agent with entirely, there are no
pools: the suit is `root` (`OneUser.root` in is_pool_user_vocabulary), and
the driver and the loop's programs both run as it. There the rule above
does not hold, since root can write any entry it is granted, and nothing
in this design claims otherwise for that box.

## The entries

Every kind below gets a sender-table line. The airlock alone may write
`file-request-granted`; each `file-driver-suit-N` may write the other four.
The first four bodies are types in is_file_request_vocabulary
(`FileRequestGranted`, `FileDriverServing`, `FileRequestTaken`,
`FileDriverStopped`, named by `FileGrantEntryKind`), which the airlock and
the driver both read and write.

1. **`file-request-granted`**, by the airlock, extending its decision.
   Body: `{"proposed", "suit", "request"}`. `request` is a
   `FileRequest`'s JSON. `suit` is the suit
   of the proposal's trajectory, so a driver filters on one field and never
   follows a grant back to its trajectory. The grant has no trajectory
   stamp: the decision starts a fresh chain, which no trajectory owns.
2. **`file-driver-serving`**, by the driver as it starts, before it
   subscribes. Body: `{"suit", "run"}`, where `run` is systemd's
   `$INVOCATION_ID`: a random 128-bit id for this run of the unit.
3. **`file-request-taken`**, by the driver, extending a grant, before it
   carries the grant out. Body: `{"proposed"}`, copied from the grant.
4. **`outcome-of-proposed-action`**, by the driver, extending its `taken`.
   Its body is exactly `outcomeOfProposedActionToJson(proposed, result)`,
   as today, so trajectory_runner routes it to the loop by `proposed` alone.
5. **`file-driver-stopped`**, by `ExecStopPost=` in `file-driver@`, which
   runs as the driver's user. Body: `{"suit", "run", "result"}`: the same
   `run` as the `serving` it ends, and systemd's `$SERVICE_RESULT`
   (`success`, `exit-code`, `signal`, `watchdog`, …).

The logbook's tip check makes each grant answered once. An entry names its
`previous`, and the logbook refuses one whose `previous` is no longer the
tip of its chain. A grant's chain grows grant, then `taken`, then outcome.
Whoever extends the tip first wins, and the other's entry is refused.

`serving` and `stopped` each start a chain of their own, and the logbook
knows an entry only by its bytes: two chain starts of one kind with one
body are one entry. `run` is what makes every run's `serving` and
`stopped` new bytes. Without it a restarted driver's `serving` would be
the old one, and a second crash with the same result would record nothing.

The logbook writes nothing of its own. The driver writes its two edges
(serving, stopped) and the grants it takes. systemd holds the pulse in
between, so renewals never reach the log.

## The driver

On start it writes `file-driver-serving` and subscribes to
`file-request-granted` from that entry's id. It takes only grants written
after its own `serving`: the airlock has already answered every earlier one
(below). For each grant naming its suit, in order:

1. write `file-request-taken` extending the grant; if the logbook refuses
   it, someone else answered first, so skip the grant;
2. carry out the request as it does today;
3. write the outcome extending its `taken`.

It tells systemd it is alive with `systemd-notify WATCHDOG=1`. Dart can't
bind a Unix datagram socket to send it directly, and `systemd-notify` is a
child process, so the unit needs `NotifyAccess=all`. `WatchdogSec=`
restarts a driver that stops pinging, and `WatchdogSignal=SIGKILL` keeps that from
writing a core dump with the process's memory to `/var/crash`.

## The airlock

It follows `file-driver-serving` and `file-driver-stopped` for each suit. A
run is **serving** from its `serving` until the `stopped` with the same
`run`. A `serving` with a new `run` ends any earlier run of that suit that
has no `stopped`, as after a power loss. A `stopped` only ever ends its own
run, so one that arrives late cannot end the run after it.

- **No driver serving when it decides**: it writes the outcome `NothingRan`
  ("no file driver is serving suit-N") in place of a grant.
- **A driver's serving ends**: for each of that suit's grants with no
  outcome yet, it writes one. A grant still at its tip gets `NothingRan`,
  extending the grant. A grant whose tip is a `taken` gets `StoppedPartway`
  ("the file driver stopped before answering"), extending the `taken`: the
  write may have run. If the driver's own outcome lands first, the tip check
  refuses the airlock's.
- **On restart**: it counts a grant as answered (the `answered` set in
  `runAirlockService`, `airlock.dart`), so it never grants a proposal
  twice. It rebuilds each suit's serving state from the same entries before
  it decides anything.

The first rule alone fixes the stall in
https://github.com/intersyntactic/airlock/issues/65. Until a driver writes
`serving`, every file grant is answered `NothingRan`.

## The suit's root

The folder the driver and the loop's programs share is the suit's home,
`/home/suit-N`: owner and group `suit-N`, mode `0770`, so the driver reaches
it through the suit's group. It needs no setgid bit. What the loop's
programs make takes their group, `suit-N`, and the driver gives what it
makes its folder's group itself.

- The program units and `file-driver@` get `UMask=0007`, so a file either
  user makes stays readable and writable by the other. An editor's save
  writes a temp file and renames it over; under `UMask=0077` that locked the
  driver out.
- The program units get `NoExecPaths=` on the root, so the loop's programs
  can't run a file they wrote there (`./x.sh` is refused). `sh x.sh` still
  runs: that is a listed program reading a file. A chmod syscall filter
  would stop `chmod +x` itself, but it broke git, so it is out.
- A file the driver writes is owned by `file-driver-suit-N`. It keeps the
  old file's group, and its group gets what the owner had, so the loop's
  programs can still do with it what they could before. They can't `chmod`
  it.
  They can still replace it, because they can write the folder.

## What can still go wrong

- **A write's result can be lost, but never its uncertainty.** If the
  driver dies after its write and before its outcome, the airlock records
  `StoppedPartway`, not what the write did. No write runs twice: a grant is
  taken once, and a restarted driver takes only grants after its own
  `serving`.
- **A grant can outlive its trajectory.** A trajectory may close while its
  suit's driver is still behind on grants, and the suit is then wiped and
  worn by the next one. Every new wearer gets a fresh driver: trajectory_runner
  stops both program units and wipes the suit before handing it out, and
  `file-driver@` is `PartOf=` those units with `Restart=no`. The new
  driver's `serving` then cuts off every older grant, and the airlock
  answers those. A driver left running after its trajectory ends can only
  write into the old wearer's root, which the wipe then clears.
- **`serving` and `stopped` name their suit in the body.** The logbook does
  not record who wrote an entry, so `file-driver-suit-16` could write
  `serving` for suit-17. Every driver user runs the same trusted code, and
  none is reachable by the loop's programs, so the design trusts them all
  alike.
- **A driver reads every entry.** `readers` gets the whole log, so a driver
  sees other suits' grants, file text included. It acts only on its own.

## What each repo builds

- **airlock**: `suit` in the grant body; the serving state per suit; the
  three answers above; and the sender-table rule that only the airlock
  writes `file-request-granted`.
- **file_driver**: no socket and no caller check. It writes `serving`,
  subscribes, takes, carries out and answers; pings the watchdog; and has a
  `stopped` command for `ExecStopPost=` that reads `$SERVICE_RESULT`; both
  take `run` from `$INVOCATION_ID`. The
  request and outcome encodings don't change. `FILE_DRIVER_SOCKET` and
  `FILE_DRIVER_CALLER` go; `FILE_DRIVER_SUIT` and the logbook's sockets
  come in.
- **infra**: users `file-driver-suit-N` in `readers`, `senders` and
  `suit-N` (on a one-user box, `root` alone, with the same lines for
  `root`); their sender-table lines, built from is_file_driver's
  `kindsTheFileDriverWrites`, and from logbook 0.7.0 a `reads:` line built
  from `kindsTheFileDriverReads` (`file-request-granted`, and
  `file-driver-serving`, since the subscription starts after the driver's
  own `serving` and the logbook refuses a start the reader may not see),
  without which every read is refused; `/home/suit-N` at `0770`;
  `UMask=0007`, `NoExecPaths=`, `WatchdogSec=`, `NotifyAccess=all`,
  `WatchdogSignal=SIGKILL` and `ExecStopPost=` on the units above; `file-driver@` stays `PartOf=`
  the program units with `Restart=no`, so a new wearer gets a new driver. The proof step "the file is suit-16's" becomes
  owner `file-driver-suit-16`, group `suit-16`.
- **logbook**: nothing.
- **trajectory_runner, agent_loop**: nothing. The outcome is the one they
  already route and wait for.

## Checked on the box

infra tested these on enspyr-syd:

- With a group-writable root (the check used a `2770` folder under
  `/srv`), `UMask=0007` and `NoExecPaths=`, git works,
  `./x.sh` is refused and `sh x.sh` runs.
- `ExecStopPost=` runs as the unit's user after a normal stop, a `kill -9`
  and a watchdog kill, and `$SERVICE_RESULT` tells them apart.
- `WatchdogSec=` with `systemd-notify` and `NotifyAccess=all` works. Dart
  can't bind a Unix datagram socket on Linux or macOS.
- A chmod syscall filter breaks git.
- `ExecStopPost=` sees the same `$INVOCATION_ID` as `ExecStart=` of its
  run, after a normal stop, a `kill -9` and a watchdog kill, and every
  start, automatic restart or `systemctl restart` gets a new one (systemd
  255). The unit file writes it `$$INVOCATION_ID`, so the shell expands
  it rather than systemd. A normal stop reports `code=killed status=TERM`
  with `result=success`, so "stopped on purpose" is told from "died" by
  `$SERVICE_RESULT`, not by the exit code.
