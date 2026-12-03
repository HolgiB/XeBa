;++++++++++++++++++++++++++++++++++++++++++++++++++
; XeBa v1.2 - Xen / XCP-ng Backup Tool
; All modes export via disk snapshot + snapshot-export-to-template.
; XCP-ng 8.x takes disk-only snapshots of running AND halted VMs, so
; SHUTDOWN / EXPORTONLY (direct vm-export) are no longer needed.
; Modes: SNAPSHOT, NOPOWERON, MIGRATE
;++++++++++++++++++++++++++++++++++++++++++++++++++
#include "dsFileName.au3"
#include "dsLog.au3"
;++++++++++++++++++++++++++++++++++++++++++++++++++
$ScriptFullName = StringTrimRight(@ScriptFullPath,3)
;++++++++++++++++++++++++++++++++++++++++++++++++++
$IniFile  = $ScriptFullName & "ini"
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Globale Variablen initialisieren
Global $VM_UUID        = ""
Global $Snapshot_UUID  = ""
Global $ServerIP   	   = ""
Global $VMList     	   = ""
Global $root_PW        = ""
Global $OutputDir      = ""
Global $xe         	   = ""
Global $BackupMode     = ""
Global $TargetServerIP = ""
Global $ErrorCount     = 0
; v1.2: Versionskennung fuer Log
Global $XeBa_Version   = "1.2"
;++++++++++++++++++++++++++++++++++++++++++++++++++
Func ReadIni()
   ; v1.1: eine versionierte EXE (XeBa_v1.2.exe) sucht XeBa_v1.2.ini und faellt
   ; sonst auf die vorhandene XeBa.ini zurueck - keine zweite Konfiguration noetig.
   Local $ini = $IniFile
   If Not FileExists ($ini) Then
     Local $fallback = @ScriptDir & "\XeBa.ini"
     If FileExists ($fallback) Then
       AddLog ("INI " & $IniFile & " not found, using " & $fallback)
       $ini = $fallback
     Else
       AddLog ("WARNING: no INI file found (" & $IniFile & ")")
     EndIf
   EndIf

   $root_PW        = IniRead ($ini, "Common", "rootPW", "")
   $OutputDir      = IniRead ($ini, "Common", "OutputDir", "")
   $xe             = IniRead ($ini, "Common", "xe", "")
   $TargetServerIP = IniRead ($ini, "Common", "TargetServer", "")
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
Func RunCommandAsBatch ($Commandline)
  $MyBatchfile = @ScriptDir & "\RunBatch_" & @PID & ".cmd"
  If FileExists ($MyBatchfile) Then FileDelete ($MyBatchfile)
  EnvSet ("XeBaRootPW", $root_PW)
  If AddLine ($MyBatchfile, StringReplace ($Commandline, $root_PW, Chr(34) & "%XeBaRootPW%" & Chr(34))) = 0 Then
    AddLog ("Error: Unable to create batchfile " & $MyBatchfile)
    EnvSet ("XeBaRootPW", "")
    Return SetError(1, 0, -1)
  EndIf
  Local $Result = RunWait ($MyBatchfile, @ScriptDir, @SW_HIDE)
  FileDelete ($MyBatchfile)
  EnvSet ("XeBaRootPW", "")
  Return $Result
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
Func ReadTextFile ($FileName)
  Local $hFile = FileOpen ($FileName, 0)
  Local $sText = ""
  If $hFile = -1 Then Return ""
  $sText = FileRead ($hFile)
  FileClose ($hFile)
  Return $sText
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Herausfinden der UUID der zu sichernden VM:
; xe -s 172.25.10.128 -u root -pw <XenPW> vm-list name-label="centos7fctest" --minimal
; Rückgabewert UUID: 87081fd7-ac28-1197-06ed-41b8bdc84228
Func Get_VM_UUID ($root_PW, $Server_IP, $VM_Name)
   Local $VM_UUID = ""
   Local $InfoFile = @ScriptDir & "\VM_UUID.txt"
   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   AddLog ("Getting UUID for VM " & $VM_Name)

   $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " vm-list name-label=" & Chr(34) & $VM_Name & Chr(34) & " --minimal > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"
   AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))
   RunCommandAsBatch ($CommandLine)

   AddLog ("Output of XE command:")
   XEOutput2Log ($InfoFile)

   ; v1.1: mehrere Treffer sind ein Fehler, kein gueltiger Uuid
   $VM_UUID = StringStripWS (ReadTextFile ($InfoFile), 3)
   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   If StringInStr ($VM_UUID, @CRLF) > 0 Or StringInStr ($VM_UUID, @LF) > 0 Or StringInStr ($VM_UUID, @CR) > 0 Then
     AddLog ("FAIL  vm-list returned more than one UUID for name-label='" & $VM_Name & "': " & $VM_UUID)
     Return ""
   EndIf

   If StringLen ($VM_UUID) < 10 Then
     AddLog ("FAIL  no VM found for name-label='" & $VM_Name & "'")
     Return ""
   EndIf

   AddLog ("UUID for VM " & $VM_Name & " is " & $VM_UUID)

   Return ($VM_UUID)
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Einmalige Abfrage des power-state (Running / Halted / ...), leer bei Fehler:
Func Get_Power_State ($root_PW, $Server_IP, $VM_UUID)
  Local $InfoFile = @ScriptDir & "\power_state.txt"
  If FileExists ($InfoFile) Then FileDelete ($InfoFile)

  $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " vm-param-get uuid=" & Chr(34) & $VM_UUID & Chr(34) & " param-name=power-state --minimal > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"
  RunCommandAsBatch ($CommandLine)

  Local $State = StringStripWS (ReadTextFile ($InfoFile), 3)
  If FileExists ($InfoFile) Then FileDelete ($InfoFile)

  Return $State
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Warten bis power-state den Zielwert erreicht (Timeout in Sekunden) :
Func Wait_For_Power_State ($root_PW, $Server_IP, $VM_UUID, $WantedState, $TimeoutSec)
  Local $Timer = TimerInit()
  Local $State = ""
  Local $Info = @ScriptDir & "\power_state.txt"

  While TimerDiff ($Timer) / 1000 < $TimeoutSec
    If FileExists ($Info) Then FileDelete ($Info)
    $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " vm-param-get uuid=" & Chr(34) & $VM_UUID & Chr(34) & " param-name=power-state --minimal > " & Chr(34) & $Info & Chr(34) & " 2>&1"
    RunCommandAsBatch ($Commandline)
    $State = StringStripWS (ReadTextFile ($Info), 3)
    If FileExists ($Info) Then FileDelete ($Info)

    If StringCompare ($State, $WantedState) = 0 Then
      AddLog ("VM " & $VM_UUID & " is " & $WantedState & " after " & Round (TimerDiff ($Timer) / 1000) & " s")
      Return True
    EndIf
    Sleep (2000)
  WEnd

  AddLog ("Timeout waiting for power-state " & $WantedState & " of VM " & $VM_UUID & " (last seen: '" & $State & "')")
  Return False
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Shutdown einer VM basierend auf deren UUID :
; xe -s 172.25.10.128 -u root -pw <XenPW> vm-shutdown uuid="514b514a-bd0d-e557-4413-1f5df3daaa52"
Func Shutdown_VM_UUID ($root_PW, $Server_IP,  $VM_UUID, $VM_Name)
   Local $InfoFile = @ScriptDir & "\VM_UUID.txt"
   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   AddLog ("Shutting down VM " & $VM_Name & " with UUID " & $VM_UUID )

   $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " vm-shutdown uuid=" & Chr(34) & $VM_UUID & Chr(34) & " > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"
   AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))
   RunCommandAsBatch ($CommandLine)

   AddLog ("Output of XE command:")
   XEOutput2Log ($InfoFile)

   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   ; v1.1: vm-shutdown kehrt sofort zurueck - auf Halted warten
   If Not Wait_For_Power_State ($root_PW, $Server_IP, $VM_UUID, "Halted", 300) Then
     AddLog ("FAIL  VM " & $VM_Name & " did not reach power-state Halted within 300 s")
     $ErrorCount = $ErrorCount + 1
     Return False
   EndIf

   Return True
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Erstellen eines Disk-Snapshots der zu sichernden VM:
; xe -s 172.25.10.128 -u root -pw <XenPW> vm-snapshot new-name-label="backup-VM-20261203-2115" uuid="..."
; Rueckgabewert UUID: a572f08a-77de-5441-54fe-bd8551fda5f7
; v1.2: XCP-ng 8.x erlaubt Disk-Snapshots von laufenden UND gestoppten VMs.
; Der Name ist eindeutig (Datum/Zeit), damit behaltene Zwischenstand-Snapshots
; der naechsten Laeufe nicht kollidieren. Patchen (is-a-template=false) ist fuer
; snapshot-export-to-template nicht noetig und wurde entfernt - es setzte den
; name-label auf den VM-Namen selbst und machte spaeter die vm-list Abfrage
; mehrdeutig.
Func Make_VM_Snapshot ($root_PW, $Server_IP, $VM_UUID,  $VM_Name)
   Local $Snapshot_UUID = ""
   Local $SnapName = "backup-" & $VM_Name & "-" & @YEAR & @MON & @MDAY & "-" & @HOUR & @MIN
   Local $InfoFile = @ScriptDir & "\Snapshot_UUID.txt"
   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   AddLog ("Taking disk snapshot '" & $SnapName & "' for VM " & $VM_Name & " with UUID " & $VM_UUID)

   $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " vm-snapshot new-name-label=" & Chr(34) & $SnapName & Chr(34) & " uuid=" & Chr(34) & $VM_UUID & Chr(34) & " > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"

   AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))
   Local $CmdResult = RunCommandAsBatch ($CommandLine)
   AddLog ("Output of XE command:")
   XEOutput2Log ($InfoFile)
   AddLog ("xe exit code: " & $CmdResult)

   $Snapshot_UUID = StringStripWS (ReadTextFile ($InfoFile), 3)
   If FileExists ($InfoFile) Then FileDelete ($InfoFile)

   If StringInStr ($Snapshot_UUID, @CRLF) > 0 Then
     AddLog ("FAIL  unexpected snapshot output for VM " & $VM_Name)
     Return ""
   EndIf

   If StringLen ($Snapshot_UUID) < 10 Then
     AddLog ("FAIL  no snapshot UUID returned for VM " & $VM_Name)
     $ErrorCount = $ErrorCount + 1
     Return ""
   EndIf

   AddLog ("Snapshot UUID for VM " & $VM_Name & " is " & $Snapshot_UUID)

   Return ($Snapshot_UUID)
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Export des Snapshots in eine XVA Datei:
; xe -s 172.25.10.128 -u root -pw <XenPW> snapshot-export-to-template snapshot-uuid="a572f08a-77de-5441-54fe-bd8551fda5f7" filename="D:\centos7cftest_backup.xva"
; Export succeeded
Func Export_VM_Snapshot ($root_PW, $Server_IP, $Snapshot_UUID, $VM_Name, $ExportFile)
  Local $MyTimer = 0
  Local $CmdResult = 0
  Local $OutText = ""
  Local $ExportOk = False

  $InfoFile = @ScriptDir & "\xe_result.txt"
  If FileExists ($InfoFile) Then FileDelete ($InfoFile)

  $ExportFile = _FileIncrementFileName ($ExportFile)

  AddLog ("Exporting snapshot of VM " & $VM_Name & " (snapshot UUID " & $Snapshot_UUID & ") to file " & $ExportFile)

  $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " snapshot-export-to-template snapshot-uuid=" & Chr(34) & $Snapshot_UUID & Chr(34) & " filename="  & Chr(34) &$ExportFile & Chr(34) & " > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"

  AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))

  $MyTimer = TimerInit()
  $CmdResult = RunCommandAsBatch ($CommandLine)
  Local $TimeDiff = TimerDiff ($MyTimer) / 1000

  $OutText = ReadTextFile ($InfoFile)
  AddLog ("Output of XE command:")
  XEOutput2Log ($InfoFile)
  AddLog ("xe exit code: " & $CmdResult)

  Local $ExportFilesize = FileSizeMB ($ExportFile)

  ; v1.1: Erfolg pruefen, statt ihn anzunehmen
  If StringInStr ($OutText, "Export succeeded") > 0 And $ExportFilesize > 0 Then
    $ExportOk = True
  ElseIf $CmdResult = 0 And $ExportFilesize > 0 Then
    $ExportOk = True
  EndIf

  If Not $ExportOk Then
    AddLog ("FAIL  Export of snapshot of VM " & $VM_Name & " (UUID " & $Snapshot_UUID & ") did not succeed")
    AddLog ("FAIL  Filesize of Exportfile " & $ExportFile & " is " & $ExportFilesize & " MB")
    If FileExists ($ExportFile) Then
      FileMove ($ExportFile, $ExportFile & ".failed", 1)
      AddLog ("Moved incomplete export to " & $ExportFile & ".failed")
    EndIf
    $ErrorCount = $ErrorCount + 1
    If FileExists ($InfoFile) Then FileDelete ($InfoFile)
    Return False
  EndIf

  AddLog ("Exporting snapshot for VM " & $VM_Name & " finished !")
  AddLog ("Filesize of Exportfile " & $ExportFile & " is " &  $ExportFilesize  & " MB")
  AddLog ("Duration for Export " & Round ($TimeDiff) & " Seconds")

  If $TimeDiff > 0 Then
    $Throughput = $ExportFilesize / $TimeDiff
  Else
    $Throughput = 0
  EndIf

  AddLog ("Export performance " & Round ($Throughput, 2) & " MB / Seconds")

  If FileExists ($InfoFile) Then FileDelete ($InfoFile)
  Return True
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Loeschen des Backup-Snapshots:
; xe -s 172.25.10.128 -u root -pw <XenPW> template-uninstall template-uuid="a572f08a-77de-5441-54fe-bd8551fda5f7" --force
; v1.2: Der Snapshot wird NIE gepatcht (v1.1), deshalb ist template-uninstall
; korrekt. Loeschen haelt die VDI-Kette kurz; Coalescing laeuft asynchron.
Func Del_VM_Snapshot ($root_PW, $Server_IP, $Snapshot_UUID, $VM_Name)
  Local $DelOk = False
  $InfoFile = @ScriptDir & "\xe_result.txt"
  If FileExists ($InfoFile) Then FileDelete ($InfoFile)

  AddLog ("Deleting backup snapshot for VM " & $VM_Name & " with Snapshot UUID " & $Snapshot_UUID )

  $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $Server_IP & " -u root -pw " & $root_PW & " template-uninstall template-uuid=" & Chr(34) & $Snapshot_UUID & Chr(34) & " --force > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"

  AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))

  Local $CmdResult = RunCommandAsBatch ($CommandLine)

  Local $OutText = ReadTextFile ($InfoFile)
  AddLog ("Output of XE command:")
  XEOutput2Log ($InfoFile)
  AddLog ("xe exit code: " & $CmdResult)

  If StringInStr ($OutText, "destroyed") > 0 Or $CmdResult = 0 Then
    $DelOk = True
  EndIf

  If Not $DelOk Then
    AddLog ("WARNING: backup snapshot " & $Snapshot_UUID & " of VM " & $VM_Name & " was not deleted - VDI chain keeps growing")
    $ErrorCount = $ErrorCount + 1
  EndIf

  If FileExists ($InfoFile) Then FileDelete ($InfoFile)
  Return $DelOk
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Import einer XVA Datei auf einem Xen-Server:
; xe -s 172.25.10.128 -u root -pw <XenPW> vm-import name-label="VM" filename="D:\centos7cftest_backup.xva"
Func Import_VM ($root_PW, $TargetServerIP, $VM_Name, $ImportFile)
  Local $MyTimer = 0
  Local $CmdResult = 0
  Local $OutText = ""
  Local $ImportOk = False

  $InfoFile = @ScriptDir & "\xe_result.txt"
  If FileExists ($InfoFile) Then FileDelete ($InfoFile)

  AddLog ("Importing VM Image from " & $ImportFile & " to XenServer " & $TargetServerIP )

  $CommandLine = Chr(34) & $xe & Chr(34) & " -s " & $TargetServerIP & " -u root -pw " & $root_PW & " vm-import name-label=" & Chr(34) & $VM_Name & Chr(34) & " filename="  & Chr(34) &$ImportFile & Chr(34) & " > " & Chr(34) & $InfoFile & Chr(34) & " 2>&1"

  AddLog ("Running xe with following commandline: " & StringReplace($CommandLine, $root_PW, "<Root-Passwort>" ))

  $MyTimer = TimerInit()
  $CmdResult = RunCommandAsBatch ($CommandLine)
  Local $TimeDiff = TimerDiff ($MyTimer) / 1000

  $OutText = ReadTextFile ($InfoFile)
  AddLog ("Output of XE command:")
  XEOutput2Log ($InfoFile)
  AddLog ("xe exit code: " & $CmdResult)

  Local $ImportFilesize = FileSizeMB ($ImportFile)

  If StringInStr ($OutText, "Import succeeded") > 0 And $ImportFilesize > 0 Then
    $ImportOk = True
  ElseIf $CmdResult = 0 And $ImportFilesize > 0 Then
    $ImportOk = True
  EndIf

  If Not $ImportOk Then
    AddLog ("FAIL  Import of VM " & $VM_Name & " to " & $TargetServerIP & " did not succeed")
    $ErrorCount = $ErrorCount + 1
    If FileExists ($InfoFile) Then FileDelete ($InfoFile)
    Return False
  EndIf

  AddLog ("Importing VM " & $VM_Name & " finished !")
  AddLog ("Filesize of Importfile " & $ImportFile & " is " &  $ImportFilesize  & " MB")
  AddLog ("Duration for Import " & Round ($TimeDiff) & " Seconds")

  If $TimeDiff > 0 Then
    $Throughput = $ImportFilesize / $TimeDiff
  Else
    $Throughput = 0
  EndIf

  AddLog ("Import performance " & Round ($Throughput, 2) & " MB / Seconds")

  If FileExists ($InfoFile) Then FileDelete ($InfoFile)
  Return True
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Returns filesize of given file in MB
Func FileSizeMB ($FileName)
  $FSize = FileGetSize($FileName) / 1048576
  Return (Round($FSize,2))
EndFunc
;++++++++++++++++++++++++++++++++++++++++++++++++++
; Initialize log filename
$LogFile  = $ScriptFullName & "log"

LogLine ("=")
AddLog ("XeBa v" & $XeBa_Version & " - The Xen Backup Tool -  Beginning new VM export")
LogLine ("=")

$ParamCount = $CmdLine[0]

; Get Filelist from Commandline if available
If ($ParamCount > 2) Then
	AddLog ("Called via CLI with the following commandline: " & $CmdLineRaw )
	$ServerIP   = $CmdLine[1]
	$VMList     = $CmdLine[2]
	$BackupMode = $CmdLine[3]
Else
  MsgBox (64, "Use the Commandline",  "The Xen-Server VM Backup-Tool" & @CRLF  & @CRLF & "Syntax:" & @CRLF & "XeBa.exe <IP-Adress XenServer> <Serverlist.txt> <Backupmode>" &  @CRLF & @CRLF & "Backupmode = SNAPSHOT  : disk snapshot, XVA export, snapshot delete. Power state untouched (XCP-ng 8.x snapshots running AND halted VMs)" & @CRLF & "Backupmode = NOPOWERON : like SNAPSHOT, plus the VM is shut down after export if it was running" & @CRLF & "Backupmode = MIGRATE   : like NOPOWERON, plus the XVA is imported on the target server; source VM stays powered off after successful import")
  Exit
EndIf

ReadIni()

AddLog ("OutputDir from Ini file is " & $OutputDir)
AddLog ("XE from Ini file is " & $xe)
AddLog ("XenServer IP from CLI is " & $ServerIP)
AddLog ("Xen VM List from CLI is " & $VMList)
AddLog ("Backup Mode from CLI is " & $BackupMode)

; v1.2: SHUTDOWN und EXPORTONLY sind ueberfluessig - vm-export war der fragile
; Weg auf XCP-ng. Nur noch die drei Snapshot-Modi.
If $BackupMode <> "SNAPSHOT" And $BackupMode <> "NOPOWERON" And $BackupMode <> "MIGRATE" Then
  AddLog ("FAIL  unknown Backupmode '" & $BackupMode & "' - use SNAPSHOT, NOPOWERON or MIGRATE")
  MsgBox (16, "Invalid Backupmode", "Backupmode '" & $BackupMode & "' is not supported in v1.2." & @CRLF & "Use SNAPSHOT, NOPOWERON or MIGRATE.")
  Exit 1
EndIf

If $BackupMode = "MIGRATE" And StringLen ($TargetServerIP) = 0 Then
  AddLog ("FAIL  MIGRATE needs TargetServer entry in the INI file")
  Exit 1
EndIf

If ProcessExists("xe.exe") Then
   AddLog ("!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!")
   AddLog ("!!! Found another running instance of XE !!!")
   AddLog ("!!!            Exiting now               !!!")
   AddLog ("!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!")
   Exit
EndIf

$VM_file = FileOpen ($VMList, 0)

If $VM_file = -1 Then
   AddLog ("Error: Unable to open VM list file " & $VMList)
   MsgBox(0, "Error", "Unable to open VM list file " & $VMList & ".")
   Exit
EndIf

While 1
  $line = FileReadLine($VM_file)

  If @error = -1 Then ExitLoop

  $VM_Name = StringStripWS($line, 3)

  if StringLen($VM_Name) > 0 And StringLeft($VM_Name, 1) <> "#" Then
    LogLine ("=")
    AddLog ("Processing VM " &$VM_Name)

    $VM_UUID = Get_VM_UUID ($root_PW, $ServerIP, $VM_Name)

    ; v1.1: ohne eindeutige UUID nicht weiterarbeiten
    If $VM_UUID = "" Then
      AddLog ("Skipping VM " & $VM_Name & " because no unique UUID could be determined")
      $ErrorCount = $ErrorCount + 1
      LogLine ("=")
      ContinueLoop
    EndIf

    ; v1.2: Power-State vor dem Backup merken, um ihn danach gezielt zu ändern
    $OrigState = Get_Power_State ($root_PW, $ServerIP, $VM_UUID)
    AddLog ("Power state of VM " & $VM_Name & " before backup: " & $OrigState)

    ; v1.2: alle Modi exportieren über Disk-Snapshot (XCP-ng 8: Running und Halted)
    $Snapshot_UUID = Make_VM_Snapshot ($root_PW, $ServerIP, $VM_UUID, $VM_Name)

    If $Snapshot_UUID = "" Then
      AddLog ("Skipping VM " & $VM_Name & " because no snapshot could be created")
      LogLine ("=")
      ContinueLoop
    EndIf

    $ExportFile = $OutputDir & "\" & $VM_Name & "_" & @YEAR&@MON&@MDAY & ".xva"

    $ExportOk = Export_VM_Snapshot ($root_PW, $ServerIP, $Snapshot_UUID, $VM_Name, $ExportFile)

    ; v1.2: Backup-Snapshot immer loeschen (auch nach fehlgeschlagenem Export),
    ; damit die VDI-Kette kurz bleibt. Behaltene Zwischenstand-Snapshots werden
    ; nicht angefasst.
    Del_VM_Snapshot ($root_PW, $ServerIP, $Snapshot_UUID, $VM_Name)

    If Not $ExportOk Then
      AddLog ("Skipping post-export actions for VM " & $VM_Name)
      LogLine ("=")
      ContinueLoop
    EndIf

    # NOPOWERON: VM herunterfahren, wenn sie vor dem Backup lief
    If $BackupMode = "NOPOWERON" Then
      If $OrigState = "Running" Then
        Shutdown_VM_UUID ($root_PW, $ServerIP, $VM_UUID, $VM_Name)
      Else
        AddLog ("VM " & $VM_Name & " was not running before backup - nothing to shut down")
      EndIf
    EndIf

    # MIGRATE: Import auf Zielserver; nach erfolgreichem Import bleibt die
    # Quelle aus, wenn sie vor dem Backup lief (echte Migration, kein Doppelbetrieb)
    If $BackupMode = "MIGRATE" Then
      $ImportOk = Import_VM ($root_PW, $TargetServerIP, $VM_Name, $ExportFile)
      If $ImportOk Then
        If $OrigState = "Running" Then
          AddLog ("Import succeeded - powering off source VM " & $VM_Name & " to complete the migration")
          Shutdown_VM_UUID ($root_PW, $ServerIP, $VM_UUID, $VM_Name)
        Else
          AddLog ("Import succeeded - source VM " & $VM_Name & " was already powered off")
        EndIf
      Else
        AddLog ("Source VM " & $VM_Name & " left in original state because the import failed")
      EndIf
    EndIf

    LogLine ("=")
  EndIf
WEnd

FileClose($VM_file)

; v1.1: Exitcode spiegelt die Fehlerzahl (fuer Cron/Taskplaner auswertbar)
If $ErrorCount > 0 Then
  AddLog ("Finished with " & $ErrorCount & " error(s)")
  Exit 1
EndIf

AddLog ("All VMs processed successfully")
Exit 0
