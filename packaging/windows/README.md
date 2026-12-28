# Windows helper scripts

## Fork updates

Use the merge procedure in [AGENTS.md](../../AGENTS.md#gbmdev-fork-updates).
The `gbmDev customizations` workflow runs for pull requests into
`gbm/custom` and pushes to that branch. Before switching an installation:

1. Review new sweep passes, the status capability, the confirmation digest,
   protection for pinned and replaced pages, and the backup archive layout.
   Reject reviewed eviction when a new pass cannot bind exact targets.
2. Rehearse migrations on an isolated copy. Test the offline history adapter
   with the exact candidate executable. Only approve a version and SHA-256
   pair after validation. Keep previous pairs available for rollback.
3. Check the external history scripts, daily policy hashes and scheduled
   entry points. Run the policy check without applying retention. Keep
   installed paths, provider settings, tokens and local schedules private.
4. Verify a consistent backup and preserve the previous executable. After
   restart compare source IDs and content, run SQLite checks, verify the
   listener identity and issue scoped dry runs. Monitor queued hooks.
   A schema rollback requires matching data and binary versions.

Helper scripts for a native Windows install (docs/windows.md, Scenarios C and
D). They sit beside the logon entry `ai-memory setup` installs, which already
keeps the server running and restarts it on failure. They don't replace it.

| File | What it does |
| --- | --- |
| `ai-memory-ensure.ps1` | Starts the server when it is down. It picks the first LLM provider tier that answers from `providers.json`. It has `-Status` and `-Doctor` reports and never fails loudly, so session hooks can call it. |
| `ai-memory-ensure.cmd` | Thin wrapper for hooks. When the server already answers on `/mcp`, it exits in about 40 ms without starting PowerShell. |
| `providers.example.json` | Template for `providers.json`: tiers are probed in order with `GET <base_url>/models`. |
| `ai-memory-maintenance.ps1` | Weekly upkeep requires Python 3 on PATH and `verify-ai-memory-backup.py` beside the script. It verifies one SQLite database in the archive, its core tables, quick check and foreign keys before rotation. Reserve temporary space for an uncompressed database alongside the archive. The script also runs wiki `git gc`, cleans logs and prunes context-mode stores when `CONTEXT_MODE_CLI` is set. |
| `fix-port-reservation.ps1` | Reserves the server port so WinNAT / Hyper-V can't take it (see below). It asks for elevation. |
| `run-hidden.vbs` | Runs a `.cmd` from Task Scheduler without flashing a console window. |

All scripts read the same optional environment variables:
`AI_MEMORY_EXE`, `AI_MEMORY_INSTALL_DIR` (default
`%LOCALAPPDATA%\Programs\ai-memory`, the `install.ps1` default; a versioned
`<dir>\<version>\ai-memory.exe` layout also works), `AI_MEMORY_DATA_DIR`
(default `%LOCALAPPDATA%\ai-memory`), `AI_MEMORY_PORT` (default `49374`) and
`AI_MEMORY_BACKUP_DIR`. While `<data dir>\.maintenance` exists, the ensure
scripts exit at once. Create that file before you restore a backup or swap
the binary.

## Scheduling

Don't point a Task Scheduler action at `ai-memory-ensure.*` to keep the
server alive. The task's job object kills the server the moment the script
exits (docs/windows.md, "Do not launch the server from a Scheduled Task with
`Start-Process`"). Leave that job to the `setup` logon entry. A weekly task
for the maintenance script is fine, because the task waits for it to finish:

```powershell
$a = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$PWD\run-hidden.vbs`" `"powershell -NoProfile -ExecutionPolicy Bypass -File $PWD\ai-memory-maintenance.ps1`""
$t = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 3am
Register-ScheduledTask -TaskName 'ai-memory-maintenance' -Action $a -Trigger $t
```

## Troubleshooting

### `os error 10013` when binding the port

The default port is inside the Windows dynamic range (49152-65535). WinNAT
(used by Hyper-V, WSL2 and Docker Desktop) reserves blocks of that range at
boot. When a block covers the port, the bind fails with
`An attempt was made to access a socket in a way forbidden by its access
permissions (os error 10013)`. Check it with
`netsh interface ipv4 show excludedportrange protocol=tcp`. Then run
`fix-port-reservation.ps1` once: it stops WinNAT, adds a persistent
administrative exclusion for the port, and starts WinNAT again. The
exclusion shows a trailing `*` in the list.

A hidden server loses that error line. The ensure script therefore writes
the server's stderr to `<data dir>\logs\serve-stderr.log`.

### The first start after an upgrade takes minutes

An upgrade that adds schema migrations rewrites tables on the first start.
On a store with about 1 million observations, 2.6 → 3.2.2 (12 migrations,
including the CJK search indexes) took about 50 minutes. The port stays closed the whole time. With `-StartServices`, the
ensure script waits 3 minutes and then logs `STARTING`, not `FAIL`, while the
process is still alive. Wait for it. Don't kill the process and start
another one.

### CLI-based providers fail with a long `PATH`

`cmd.exe` ignores a `PATH` longer than 8191 characters. npm `.cmd` shims
(`codex.cmd`, `claude.cmd`) then can't find `node.exe` and exit with an error
before they do anything. When a provider tier runs a CLI through a local
bridge, compact the child's `PATH`: drop duplicates and put the Node.js
directory first.

### `git gc` on the wiki fails with `bad tree object`

A crash before 3.x could leave a commit pointing at a tree that was never
written (3.x fsyncs git objects and refs). `git gc` and `git repack` then
fail, and loose objects pile up. Keep the history and route around the
broken commits:

1. Back up `<data dir>\wiki\.git`.
2. For each broken commit, `git replace <bad> <good>`, where `<good>` is a
   commit with the same parent whose tree exists (for example
   `git commit-tree <parent-tree> -p <parent>`).
3. Pack everything that is still reachable. Unlike `gc`, plain
   `pack-objects` honors replace refs:
   `git rev-list --objects --all | git pack-objects .git/objects/pack/pack`
4. Run `git verify-pack -v` on the new pack, then `git prune-packed`.

On one store this took the wiki from 3.3 GB of loose objects to a 165 MB pack.
