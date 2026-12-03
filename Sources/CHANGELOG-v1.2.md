# XeBa v1.2 — snapshot-only export modes

`Sources/XeBa_v1.2.au3` is a new drop-in variant.
`XeBa_v1.2.exe` is **not** included: compile the `.au3` with Aut2Exe
(`Aut2Exe.exe /in XeBa_v1.2.au3 /out XeBa_v1.2.exe`).
The `.ini` format is unchanged; the mode set is reduced to three modes.

## Why this change

On XCP-ng 8.x the modes that export the VM directly (`SHUTDOWN`, `NOPOWERON`,
`EXPORTONLY`, `MIGRATE` via `xe vm-export`) failed, while the snapshot path
(`vm-snapshot` + `snapshot-export-to-template`) worked cleanly. XCP-ng 8.x
takes disk-only snapshots of **running and halted** VMs, so the snapshot path
covers every power state — `vm-export` of the VM itself is the fragile path
and became a dead end. Therefore all modes now use the snapshot export.
`SHUTDOWN` and `EXPORTONLY` were removed: a VM that should be exported in a
consistent state is shut down beforehand (by the operator or by NOPOWERON),
then exported as a snapshot.

## Modes in v1.2

- `SNAPSHOT`: disk snapshot → XVA export → snapshot delete. Power state untouched.
- `NOPOWERON`: same, plus the VM is shut down after the export **if it was running**
  before the backup.
- `MIGRATE`: same as NOPOWERON, plus the XVA is imported on the target server.
  After a successful import the source VM stays powered off (true migration, no
  double-running). If the import fails, the source VM keeps its original state.

Unknown modes and `MIGRATE` without a `TargetServer` in the INI are rejected
with exit code 1.

## Code changes

- `Make_VM_Snapshot`: snapshot name is unique — `backup-<VM>-<YYYYMMDD-HHMM>`
  (v1.0/v1.1 used the fixed name `backup-<VM>`, which collides as soon as
  snapshots are kept between runs).
- `Patch_VM_Snapshot` was **removed** entirely. `snapshot-export-to-template`
  does not need the `is-a-template=false` patch, and the patch set the
  snapshot's `name-label` to the VM's own name — a kept snapshot made
  `vm-list name-label=… --minimal` ambiguous, and the v1.1 uniqueness check
  then skipped every later backup of that VM.
- The backup snapshot is deleted **after every run, including failed exports**
  (`Del_VM_Snapshot`), so the VDI chain stays short. A failed delete is
  logged as a warning (chain grows) and counted as an error. Your own
  intermediate-state snapshots are never touched.
- `Export_VM_Snapshot` and `Import_VM` now verify their result (exit code,
  `Export succeeded` / `Import succeeded` in the output, file size > 0).
  A broken `.xva` is renamed to `.xva.failed`.
- `Del_VM_Snapshot` takes the VM name as a parameter (no global lookup) and
  checks the delete output.
- Every `xe` redirect is now `> file 2>&1` — xe writes progress and many
  errors to stderr, which was invisible in v1.0/v1.1 (hidden console,
  log showed only stdout).
- New `Get_Power_State()` records the power state before the backup; the
  power actions (NOPOWERON/MIGRATE) act on it explicitly. `Start_VM_UUID`
  was removed together with the SHUTDOWN mode.
- Exit code: 1 if any VM failed (`ErrorCount`), 0 on success — unchanged
  from v1.1.
- Log header carries `XeBa v1.2`; v1.1 INI fallback behaviour kept
  (`XeBa_v1.2.ini` → `XeBa.ini`).

## Behaviour notes

- Snapshot of a running VM is crash-consistent; snapshot of a halted VM is
  consistent. Shutting down before the backup is the recommended procedure
  for database hosts and domain controllers.
- Coalescing is asynchronous: deleting the backup snapshot frees space in
  the background; long chains slow I/O and the VDI chain protection blocks
  new snapshots when the chain grows too far. Keep kept-snapshots limited.
- `MIGRATE` still imports into the target server's default SR, as documented
  in the README.
- Target platform is XCP-ng 8.x. On classic Citrix XenServer `vm-snapshot`
  requires a running VM, so halted-VM backups are XCP-ng-only.
