# File grants through the logbook

A design for how the airlock gets a granted file action to the file driver
without a socket of its own into it, while the logbook stays true about what
the driver did. Not built yet. It spans the airlock, a new program, the file
driver and infra; each part is built in its own repo.

## What is true today

- Only the `readers` group can reach the logbook's read socket, which sends
  every entry. That is the airlock, the docking station and loop-launcher.
  Neither a suit nor an agent loop is a member.
- A loop reads only its own feed: loop-launcher serves
  `/run/intersyntactic-loop-launcher/loop-N/feed.sock`, a folder owned by
  group `loop-N`, answering `subscribe` with that loop's trajectory alone.
  Its `TrajectoryRouter` follows an outcome's `proposed` back to the
  proposal's chain to find the trajectory an outcome belongs to.
- The file driver runs as `suit-N`, in `file-driver@suit-N`, listening on
  `/run/file/suit-N/driver.sock`, and answers only the airlock's user.
- The agent's programs also run as `suit-N`, in `program-contained@suit-N`
  or `program-open@suit-N`. `ProtectSystem=strict` makes `/run` read-only
  to them, so they cannot replace the driver's socket, and the driver
  refuses their requests. The kernel cannot tell suit-N's driver from
  suit-N's agent; the systemd unit is what tells them apart.
- The airlock's decision entry (`AirlockDecisionOnAction.kind`) is a line
  for a person to read; nothing parses it. Its outcome
  (`outcome-of-proposed-action`) extends the decision's chain.
- The airlock has no file client (main at b43c854), so no file action is
  carried out yet. Nothing has to migrate.

## The rule this design keeps

The logbook is true about what the driver did, not only about what the
airlock granted. Only the file driver for a grant's suit can answer that
grant, and only once.

## The shape

    loop ──proposal──▶ logbook ◀──grant── airlock
                         │  ▲
                (readers)│  │(senders) outcome
                         ▼  │
                   file grant feed  ── /run/file-grant-feed/suit-N/feed.sock
                         ▲  │            (hidden from program units;
                  answer │  │ grant       caller must be file-driver@suit-N)
                         │  ▼
                   file-driver@suit-N

1. **The airlock writes a grant.** After its decision, for a file action it
   allowed, it writes a new kind, `file-request-granted`, extending the
   decision's chain. Body: `{"proposed", "request"}`, where `request` is
   `encodeFileRequest` from is_file_request_vocabulary. It names neither
   trajectory nor suit: `proposed` already leads to both (step 2), so there
   is no second record of either to disagree with. The airlock writes no
   outcome for a grant.

   The grant carries no trajectory stamp of its own. The airlock's decision
   starts a fresh chain, and the logbook gives a fresh chain a trajectory
   only when it is a `users-assigned-to-trajectory` or a kind the sender
   table lists as attaching. The decision cannot attach: a trajectory's
   chain takes entries only from its loop user (`not-owner`), so the
   airlock's decision and the feed's outcome would both be refused. The
   grant and its outcome therefore have `Entry.trajectory` null.
2. **The file grant feed delivers it.** A new program, its own user
   `file-grant-feed`, in groups `readers` and `senders`. It subscribes to
   `users-assigned-to-trajectory`, `trajectory-closed`, `mission-ended`,
   `action-proposed-by-agent-loop`, `file-request-granted` and
   `outcome-of-proposed-action`. A proposal is on its loop's own chain, so
   the logbook stamps it with its trajectory. The feed keeps each
   proposal's trajectory, each open trajectory's suit, and for each grant,
   whether an outcome already extends it. It finds a grant's trajectory
   through its `proposed`, the same way loop-launcher's `TrajectoryRouter`
   routes an outcome, and an outcome's grant by its `previous`. It serves
   `/run/file-grant-feed/suit-N/feed.sock`, one per suit, and sends each
   unanswered grant for that suit's trajectories to whoever is connected
   there.
3. **The driver answers on the same connection.** `file-driver@suit-N`
   connects instead of listening. For each grant, it carries out the
   request as it does today and sends back the `Outcome`, encoded as today,
   naming the grant.
4. **The feed writes the outcome.** It writes `outcome-of-proposed-action`
   with `previous` set to the grant, so the outcome extends the grant's
   chain. The logbook's tip check makes this once only: a second outcome
   for the same grant names a `previous` that is no longer the tip, and is
   refused. Its body is exactly `outcomeOfProposedActionToJson(proposed,
   result)`, with `proposed` copied from the grant, so it names the loop's
   own proposal, never the grant. loop-launcher's `TrajectoryRouter` routes
   an outcome by that body alone (it never reads `previous`), and a body
   with any other key is one `readOutcomeOfProposedAction` refuses and no
   loop receives. agent_loop matches the outcome to its waiting proposal by
   the same id.

loop-launcher drops the grant: for an entry that is not an outcome,
`TrajectoryRouter.route` uses the logbook's trajectory stamp, and the
grant has none. Even routed, no loop would receive it: agent_loop
subscribes only to the kinds it names, which `file-request-granted` is not.

## In the airlock: a grant is its own path

Today `Trajectory._consider` decides, runs the action through
`carriedOutBy`, and always writes the result, in one call that the service
loop awaits, one entry at a time. A file grant cannot go through that path:

- `_consider` writes a result whatever `carriedOutBy` returns, so the
  decision's chain would also get an outcome the airlock made up, beside
  the feed's real one;
- waiting inside `_consider` for the feed's outcome would hold up every
  other trajectory's proposals until the file action finished, or forever
  if no driver is connected.

So an allowed file action is a case of its own, not a program behind
`CarriesOutEachProgram.carriedOutBy`. It writes the decision, then the
grant extending it, and returns. It writes no result. The loop learns the
outcome from the logbook, through loop-launcher, as it does today.

Two things that path owes:

- **A grant counts as answered.** On start, the airlock rebuilds which
  proposals are already answered from every `outcome-of-proposed-action`'s
  `proposed` (`runAirlockService` in `airlock.dart`, the `answered` set). It must read
  each `file-request-granted`'s `proposed` too. Otherwise a restart between
  the grant and the feed's outcome decides the proposal again and writes a
  second grant, and the write may run twice. If the airlock restarts
  between the decision and the grant, it decides again and writes a second
  decision. That costs one extra line for a person to read, and only one
  grant is ever written.
- **`_decisionHash` is cleared by the grant.** Only `writeResult` removes
  an entry from that map today. The grant path takes the decision's id from
  it and removes it, so a decision that never gets a result does not stay
  in memory.

## Who may answer: the unit is the identity

Two walls, both set up by systemd, so neither depends on the agent
behaving:

- **The agent cannot see the feed.** `program-contained@` and
  `program-open@` list `/run/file-grant-feed` under `InaccessiblePaths=`;
  `file-driver@` does not. The folder `suit-N` is group `suit-N`, `0750`.
- **The feed checks the caller's unit, not only its user.** On each
  connection it reads the caller's user and process from the kernel, then
  the process's cgroup, and serves only `file-driver@suit-N.service` on
  `suit-N`'s socket. No process can move itself into another unit's
  cgroup: systemd places it, and `ProtectControlGroups=true` keeps the
  cgroup tree read-only to every unit involved. Where the kernel offers it
  (`SO_PEERPIDFD`, Linux 6.5), the feed reads the cgroup through a handle
  to the process, so a process id reused between the check and the read
  cannot fool it; without it, the check reads `/proc/<pid>/cgroup` and
  checks the user again afterwards.

Without these two walls, putting grants on a feed suit-N can read would let
the agent's own code take a write grant and answer "Wrote" without writing,
and the logbook would record a write that never happened.

The driver does not get a user of its own. Files it writes would then be
owned by that user rather than the suit, breaking infra's proof step "the
file is suit-16's". Reads would also depend on group permissions in the
suit's root. The unit check already separates the driver from the agent.

## When a driver stops partway

The feed records that it delivered a grant only in memory. If the driver's
connection drops after delivery and before an answer, the feed writes
`StoppedPartway` ("the file driver stopped before answering") for that
grant, and does not deliver it again: it cannot know whether the write ran.
This is what the airlock's own caller answers today when no answer comes.
A grant the feed never delivered (no driver connected, or the feed itself
restarted) is delivered when a driver for its suit connects. A grant whose
trajectory closes first is answered `NothingRan`.

If the feed restarts after delivering but before writing the outcome, it
cannot tell that it delivered. It delivers again, so a write may run twice.
A write of the same text to the same path leaves the same file, except
`replaced`, which the second run reports as true. This is the one gap, and
it is the same gap the airlock has today when it restarts between running
an action and recording it.

## What each repo builds

- **airlock**: the grant path above: its own case beside `_consider`,
  grants counted as answered, `_decisionHash` cleared by the grant. The
  sender table gives `file-request-granted` to `airlock` only.
- **file grant feed** (new repo): the program above. Its routing needs each
  proposal's trajectory stamp, the lookup from a grant's `proposed` to that
  proposal (the same lookup `TrajectoryRouter` does for an outcome), the
  suit map from `users-assigned-to-trajectory`, and each outcome's
  `previous`. It does not need `TrajectoryRouter`'s per-trajectory
  history. Its socket talks both ways and checks the caller's unit, where
  `LoopFeeds` is subscribe-only, with access set by group. Whether any of
  loop_launcher's code is taken out into a package both use is Nick's
  call. Taking it out is a loop_launcher change. loop_launcher never holds
  the right to write outcomes.
- **the feed's wire to the driver**: how the feed marks which grant it
  sends, and how the driver's answer names that grant back. The request
  and the `Outcome` inside keep their encodings. Both programs depend on
  this format, so it is a package of its own, not part of either.
- **file_driver**: connects to `FILE_DRIVER_FEED` instead of listening on
  `FILE_DRIVER_SOCKET`; the caller check moves to the feed's side. The
  request and answer encodings do not change.
- **infra**: user `file-grant-feed` in `readers` and `senders`; the sender
  table gives it `outcome-of-proposed-action`; `InaccessiblePaths=` on both
  program units; tmpfiles for `/run/file-grant-feed/suit-N`; a proof that a
  process in `program-open@suit-16` can neither open the feed nor answer a
  grant.
- **logbook**: nothing.

## Checked on the box

- enspyr-syd runs Linux 6.17, so the feed can use `SO_PEERPIDFD`.
- A read-only `/run` does not stop `connect()` to a socket already there: a
  transient unit with program-open@'s sandbox connected to a listener
  under `/run`. A process running as suit-N passes the permission check on
  a `suit-N` `0660` socket, so the only thing stopping it is the listener
  checking who the caller is. That is why the feed must check the caller's
  unit, and why its folder must also be hidden.
- `InaccessiblePaths=` hides a folder from a program's own child processes.
  A transient unit as suit-16, with `NoNewPrivileges=true` and
  `ProtectControlGroups=true`, started `sh` → `sh` as the driver does. With
  the setting, the folder shows as `d---------`, `ls` and `cat` are
  refused, and `umount` from inside needs root. Without it, both work.
- `ProtectControlGroups=true` is set in `file-driver@`, `program-contained@`
  and `program-open@`, and reads `yes` on the box for suit-16's units.
