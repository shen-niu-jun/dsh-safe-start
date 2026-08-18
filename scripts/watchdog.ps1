<#
.SYNOPSIS
  dsh-safe-start watchdog: poll the DSH web port and auto-relaunch the service when it is down.

.DESCRIPTION
  Polls the given TCP port (optionally with an HTTP check) every IntervalSeconds.
  When the service is detected DOWN, runs StartCommand to relaunch it, honoring a
  restart cooldown (RestartCooldownSeconds) and an optional restart cap
  (MaxRestarts) to debounce crash loops. Logs to the console and optionally to a
  file. With -Once it performs a single check and exits (0 = up, 1 = down).

  With -AutoRollback: if the service goes DOWN again within CrashWindowSeconds
  after a relaunch, CrashThreshold times in a row, the watchdog runs
  rollback.ps1 -Latest -Yes to restore the newest config snapshot, then relaunches.
  This turns the watchdog into a self-healing loop for config-induced crashes.

.PARAMETER Port
  TCP port to probe. Defaults to 3080.

.PARAMETER HostName
  Host to probe. Defaults to 127.0.0.1.

.PARAMETER IntervalSeconds
  Poll interval. Defaults to 10.

.PARAMETER CheckUrl
  Optional HTTP URL to probe instead of a bare TCP connect (e.g. http://127.0.0.1:3080/).

.PARAMETER RequireBootToken
  With -CheckUrl, also require the body to contain the DSH boot token
  ("__DSH_BOOT__") before reporting UP (ready-check instead of liveness).

.PARAMETER StartCommand
  Command used to relaunch the service: full path to a start .cmd/.ps1/exe, or
  "cmd.exe" with "/c <path>" in StartArgs. If empty, the watchdog only monitors
  and logs DOWN events (and -Once exits 1).

.PARAMETER StartArgs
  Arguments for StartCommand.

.PARAMETER StartWorkDir
  Working directory for StartCommand.

.PARAMETER RestartCooldownSeconds
  Minimum seconds between two restarts (debounce). Defaults to 60.

.PARAMETER MaxRestarts
  Restart cap; 0 = unlimited. Defaults to 0.

.PARAMETER AutoRollback
  When set, escalate to "restore newest snapshot + relaunch" after
  CrashThreshold consecutive crashes (see CrashWindowSeconds). Requires DshHome
  and a rollback.ps1 beside this script (or -RollbackScript).

.PARAMETER DshHome
  DSH home used by auto rollback. Defaults to $env:DSH_HOME.

.PARAMETER BackupRoot
  Optional backup root passed to rollback.ps1. Defaults to $DshHome/backups/dsh-safe-start.

.PARAMETER RollbackScript
  Path to rollback.ps1. Defaults to the rollback.ps1 next to this script.

.PARAMETER CrashWindowSeconds
  A DOWN within this many seconds after a relaunch counts toward the crash
  streak. Defaults to 90.

.PARAMETER CrashThreshold
  Consecutive crashes before auto rollback fires. Defaults to 2.

.PARAMETER LogFile
  Optional log file (UTF-8, appended).

.PARAMETER Once
  Single check then exit: 0 when UP, 1 when DOWN.

.PARAMETER Quiet
  Do not log routine UP lines.

.EXAMPLE
  .\watchdog.ps1 -Port 3080 -IntervalSeconds 10 -StartCommand "F:\DSH\start-web.cmd" -LogFile F:\DSH\watchdog.log
  .\watchdog.ps1 -Once -CheckUrl http://127.0.0.1:3080/ -RequireBootToken
#>
[CmdletBinding()]
param(
    [int]$Port = 3080,
    [string]$HostName = "127.0.0.1",
    [int]$IntervalSeconds = 10,
    [string]$CheckUrl = "",
    [switch]$RequireBootToken,
    [string]$StartCommand = "",
    [string]$StartArgs = "",
    [string]$StartWorkDir = "",
    [int]$RestartCooldownSeconds = 60,
    [int]$MaxRestarts = 0,
    # --- auto-rollback escalation (self-healing) ---
    [string]$DshHome = $env:DSH_HOME,
    [string]$BackupRoot = "",
    [string]$RollbackScript = "",
    [switch]$AutoRollback,
    [int]$CrashWindowSeconds = 90,
    [int]$CrashThreshold = 2,
    [string]$LogFile = "",
    [switch]$Once,
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"
$BootToken = "__DSH_BOOT__"

# ---- logging -------------------------------------------------------------------
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
function Write-Log([string]$level, [string]$msg) {
    $line = "{0} [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $level, $msg
    Write-Host $line
    if ($LogFile) {
        [System.IO.File]::AppendAllText($LogFile, $line + [Environment]::NewLine, $utf8NoBom)
    }
}

# ---- service probe ---------------------------------------------------------------
function Test-Service {
    if ($CheckUrl) {
        try {
            $resp = Invoke-WebRequest -UseBasicParsing -Uri $CheckUrl -TimeoutSec 5
            if ($resp.StatusCode -ne 200) { return $false }
            if ($RequireBootToken) {
                return ($resp.Content -like "*$BootToken*")
            }
            return $true
        } catch {
            return $false
        }
    }
    # Plain TCP probe with a bounded timeout (no external dependencies).
    try {
        $client = [System.Net.Sockets.TcpClient]::new()
        try {
            $task = $client.ConnectAsync($HostName, $Port)
            if ($task.Wait(3000) -and $client.Connected) { return $true }
            return $false
        } finally {
            $client.Dispose()
        }
    } catch {
        return $false
    }
}

# ---- relaunch ----------------------------------------------------------------------
function Start-DshService {
    if ([string]::IsNullOrWhiteSpace($StartCommand)) {
        Write-Log "WARN" "service DOWN but no StartCommand configured; not restarting"
        return $false
    }
    try {
        $spArgs = @{
            FilePath     = $StartCommand
            ArgumentList = $StartArgs
            WindowStyle  = "Hidden"
            PassThru     = $true
        }
        # only pass -WorkingDirectory when set: an empty string makes
        # Start-Process throw "Cannot validate argument on parameter 'WorkingDirectory'"
        if (-not [string]::IsNullOrWhiteSpace($StartWorkDir)) {
            $spArgs.WorkingDirectory = $StartWorkDir
        }
        $p = Start-Process @spArgs
        Write-Log "INFO" "launched $StartCommand (pid $($p.Id))"
        return $true
    } catch {
        Write-Log "ERROR" "failed to launch $StartCommand : $($_.Exception.Message)"
        return $false
    }
}

# ---- auto rollback (self-healing escalation) ---------------------------------------------
function Invoke-Rollback {
    if ([string]::IsNullOrWhiteSpace($DshHome)) {
        Write-Log "ERROR" "auto rollback needs -DshHome (env DSH_HOME is empty)"
        return $false
    }
    $script = $RollbackScript
    if ([string]::IsNullOrWhiteSpace($script)) {
        $script = Join-Path $PSScriptRoot "rollback.ps1"
    }
    if (-not (Test-Path $script)) {
        Write-Log "ERROR" "rollback script not found: $script"
        return $false
    }
    try {
        # hashtable splat binds BY NAME; an array splat would bind positionally
        # and hand "-DshHome" to the first positional param (a classic PS trap).
        $rbArgs = @{
            DshHome = $DshHome
            Latest  = $true
            Yes     = $true
        }
        if (-not [string]::IsNullOrWhiteSpace($BackupRoot)) { $rbArgs.BackupRoot = $BackupRoot }
        & $script @rbArgs 2>&1 | ForEach-Object { Write-Log "ROLLBACK" (($_ | Out-String).Trim()) }
        if ($LASTEXITCODE -eq 0) { return $true }
        Write-Log "ERROR" "rollback exited with code $LASTEXITCODE"
        return $false
    } catch {
        Write-Log "ERROR" "rollback threw: $($_.Exception.Message)"
        return $false
    }
}

# ---- main loop -----------------------------------------------------------------------
$rbMode = if ($AutoRollback) { "autoRollback=on(threshold=$CrashThreshold, window=${CrashWindowSeconds}s)" } else { "autoRollback=off" }
Write-Log "INFO" "watchdog started (port $HostName`:$Port, interval ${IntervalSeconds}s, cooldown ${RestartCooldownSeconds}s, maxRestarts=$MaxRestarts, $rbMode)"
$restartCount = 0
$lastRestart = [DateTime]::MinValue
$crashStreak = 0

while ($true) {
    $up = Test-Service
    if ($up) {
        if (-not $Quiet) { Write-Log "INFO" "service UP" }
    } else {
        Write-Log "WARN" "service DOWN"
        # -Once mode: report DOWN and exit WITHOUT relaunching (no side effects)
        if ($Once) {
            Write-Log "INFO" "once-check: DOWN (no relaunch in -Once mode)"
            exit 1
        }
        $now = [DateTime]::Now
        $elapsed = ($now - $lastRestart).TotalSeconds

        # crash streak: DOWN again shortly after a relaunch
        if ($lastRestart -ne [DateTime]::MinValue -and $elapsed -lt $CrashWindowSeconds) {
            $crashStreak++
        } else {
            $crashStreak = 1
        }
        Write-Log "INFO" "crash streak: $crashStreak/$CrashThreshold (window ${CrashWindowSeconds}s)"

        if ($AutoRollback -and $crashStreak -ge $CrashThreshold) {
            Write-Log "WARN" "crash threshold reached; attempting auto rollback to newest snapshot"
            if (Invoke-Rollback) {
                $crashStreak = 0
                if (Start-DshService) {
                    $restartCount++
                    $lastRestart = [DateTime]::Now
                    Write-Log "INFO" "restarted after auto rollback (attempt #$restartCount)"
                }
            } else {
                Write-Log "ERROR" "auto rollback failed; service remains DOWN"
            }
        } else {
            $cooldownOk = $elapsed -ge $RestartCooldownSeconds
            $capOk = ($MaxRestarts -le 0) -or ($restartCount -lt $MaxRestarts)
            if ($cooldownOk -and $capOk) {
                if (Start-DshService) {
                    $restartCount++
                    $lastRestart = [DateTime]::Now
                    Write-Log "INFO" "restart triggered (attempt #$restartCount)"
                }
            } else {
                Write-Log "WARN" ("restart suppressed (cooldown {0:N0}s/{1}s, capOk={2}, count={3})" -f `
                    $elapsed, $RestartCooldownSeconds, $capOk, $restartCount)
            }
        }
    }

    if ($Once) {
        if ($up) { Write-Log "INFO" "once-check: UP"; exit 0 }
        Write-Log "INFO" "once-check: DOWN"; exit 1
    }
    Start-Sleep -Seconds $IntervalSeconds
}
