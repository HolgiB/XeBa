# XeBa v1.1 — fixes for the direct VM export

`Sources/XeBa_v1.1.au3` is a drop-in replacement for `Sources/XeBa.au3`.
`XeBa_v1.1.exe` is **not** included: compile the `.au3` with Aut2Exe
(`Aut2Exe.exe /in XeBa_v1.1.au3 /out XeBa_v1.1.exe`) or with the SciTE "Build" command.
The `.ini` format and all command line modes are unchanged.

## What was broken

The SNAPSHOT mode worked, every mode that exports the VM itself
(`SHUTDOWN`, `NOPOWERON`, `EXPORTONLY`, `MIGRATE`) failed.

Two causes:

1. **`vm-export` was called with `name-label=`.** The `xe` client resolves that
   into a field filter; the match has to be unique. A patched snapshot from an
   earlier SNAPSHOT run keeps the VM's `name-label` (`Patch_VM_Snapshot` sets
   `is-a-template=false`), so a leftover object makes the lookup ambiguous and
   the export aborts.
2. **The export started before the VM was actually down.** `vm-shutdown` returns
   immediately, the VM is still `Running` for a while. `vm-export` of a running
   VM is not supported — XCP-ng expects a halted VM or a snapshot.
   SNAPSHOT mode never hit this, because a snapshot always has a clean state.

Both errors were invisible: the script never checked the `xe` exit code, an empty
UUID was passed on, and "finished !" was written to the log even when no file
had been created.

## What changed

- `Export_VM` exports by `uuid=` instead of `name-label=`.
- New `Wait_For_Power_State()`: after `vm-shutdown` the script waits (up to 300 s)
  until `power-state` is `Halted`; if it never is, the export is skipped and
  counted as an error.
- `Start_VM_UUID` waits up to 180 s for `Running` and warns otherwise.
- `EXPORTONLY` checks the power state first and logs a warning when the VM is
  still running.
- `Get_VM_UUID` trims the output and fails on an empty **or ambiguous**
  result (more than one UUID), instead of continuing with an empty UUID.
- `Export_VM` verifies the result: exit code, `Export succeeded` in the output,
  and a file size > 0. A broken `.xva` is renamed to `.xva.failed` so it cannot
  be mistaken for a backup.
- `ReadTextFile()` added as a helper (no more "open, read one line, close").
- The process exit code is `1` when anything failed, `0` on success — usable
  from a scheduled task.
- Log header now carries the version (`XeBa v1.1`).

## Behaviour that deliberately did not change

- Snapshot mode still patches the snapshot into a bootable VM
  (`is-a-template=false`) and uninstalls it afterwards.
- File naming, `.ini` keys and CLI arguments are identical.

## Known leftovers

- `MIGRATE` still imports into the target server's default SR, as documented in
  the README.
- The `#`-prefixed comment lines from the original file were kept as they were.
