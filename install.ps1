<#
.SYNOPSIS
  dsh-safe-start installer: probe $DSH_HOME, install skills, idempotently merge
  AGENTS.md, copy scripts/templates, optionally register the watchdog.

.DESCRIPTION
  Steps:
    1. Probe the DSH home (-DshHome > $env:DSH_HOME > common defaults).
    2. Copy skills/<name>/SKILL.md into $DshHome/skills/<name>/ (existing copies
       are backed up first).
    3. Merge templates/AGENTS.md into $AgentTarget inside a managed block
       (re-running REPLACES the block instead of duplicating it).
    4. Copy scripts/ and templates/ into $DshHome/scripts/dsh-safe-start/
       (existing differing files are skipped unless -Force).
    5. With -RegisterWatchdog: create a logon scheduled task
       "dsh-safe-start-watchdog" running watchdog.ps1.

.PARAMETER DshHome
  DSH home directory. Defaults to $env:DSH_HOME, then $HOME/.dsh.

.PARAMETER SourceDir
  Project root containing skills/, scripts/, templates/. Defaults to this script's
  parent directory.

.PARAMETER ProfileName
  Profile name used for placeholder replacement in the AGENTS.md template.

.PARAMETER WebPort
  Web port used for placeholder replacement and the watchdog task. Default 3080.

.PARAMETER AgentTarget
  Target AGENTS.md file. Defaults to $DshHome/AGENTS.md.

.PARAMETER NoAgentMerge
  Skip the AGENTS.md merge step.

.PARAMETER RegisterWatchdog
  Register the logon scheduled task that runs scripts/watchdog.ps1.

.PARAMETER WatchdogStartCommand
  Command the watchdog uses to relaunch DSH (e.g. the full path of the desktop
  start .cmd). Only meaningful with -RegisterWatchdog; leave empty for monitor-only.

.PARAMETER WatchdogInterval
  Watchdog poll interval in seconds. Default 10.

.PARAMETER Force
  Overwrite existing differing copies of scripts/templates.

.PARAMETER DryRun
  Print every action that would be taken (probe, copy, merge, register) without
  writing anything. Useful for a pre-flight check before a real install.

.EXAMPLE
  .\install.ps1
  .\install.ps1 -DryRun
  .\install.ps1 -DshHome F:\DSH\.dsh -RegisterWatchdog -WatchdogStartCommand "F:\DSH\start-web.cmd"
#>
[CmdletBinding()]
param(
    [string]$DshHome = $env:DSH_HOME,
    [string]$SourceDir = "",
    [string]$ProfileName = "web",
    [int]$WebPort = 3080,
    [string]$AgentTarget = "",
    [switch]$NoAgentMerge,
    [switch]$RegisterWatchdog,
    [string]$WatchdogStartCommand = "",
    [int]$WatchdogInterval = 10,
    [switch]$Force,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$ts = Get-Date -Format "yyyyMMdd-HHmmssfff"

function Write-Step([string]$msg) { Write-Host "[install] $msg" }
function Write-Warn([string]$msg) { Write-Host "[install] WARNING: $msg" -ForegroundColor Yellow }
function Write-Err([string]$msg) { Write-Host "[install] ERROR: $msg" -ForegroundColor Red }

# ---- 1. probe DSH home ---------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($DshHome)) {
    foreach ($candidate in @((Join-Path $HOME ".dsh"), (Join-Path $env:USERPROFILE ".dsh"))) {
        if (Test-Path (Join-Path $candidate "profiles")) { $DshHome = $candidate; break }
    }
}
if ([string]::IsNullOrWhiteSpace($DshHome)) {
    Write-Err "Could not detect DSH home. Pass -DshHome explicitly (e.g. -DshHome F:\DSH\.dsh)."
    exit 1
}
$DshHome = [System.IO.Path]::GetFullPath($DshHome)
if (-not (Test-Path (Join-Path $DshHome "profiles"))) {
    Write-Err "Not a DSH home (no profiles dir): $DshHome"
    exit 1
}
Write-Step "DSH home: $DshHome"

# ---- disk space guard (install is small, but warn before writing) -----------------
try {
    $drive = [System.IO.DriveInfo]::new(([System.IO.Path]::GetPathRoot($DshHome)))
    if ($drive.AvailableFreeSpace -lt 500MB) {
        Write-Warn "low disk space on $($drive.Name): only $([math]::Round($drive.AvailableFreeSpace / 1MB, 0)) MB free"
    }
} catch {
    # best-effort only
}

# ---- 2. source layout -----------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($SourceDir)) {
    $SourceDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
}
foreach ($sub in @("skills", "scripts", "templates")) {
    if (-not (Test-Path (Join-Path $SourceDir $sub))) {
        Write-Err "Source layout incomplete: missing $SourceDir\$sub"
        exit 1
    }
}
Write-Step "source: $SourceDir"

# ---- 3. install skills -------------------------------------------------------------
foreach ($dir in (Get-ChildItem (Join-Path $SourceDir "skills") -Directory)) {
    $src = Join-Path $dir.FullName "SKILL.md"
    if (-not (Test-Path $src)) { continue }
    $destDir = Join-Path $DshHome "skills\$($dir.Name)"
    $dest = Join-Path $destDir "SKILL.md"
    $same = (Test-Path $dest) -and ((Get-FileHash $src).Hash -eq (Get-FileHash $dest).Hash)
    if ($same) {
        Write-Step "skill up to date: $($dir.Name)"
        continue
    }
    if ($DryRun) {
        Write-Step "DRY-RUN: would install skill $($dir.Name) -> $destDir"
        continue
    }
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    if (Test-Path $dest) {
        Copy-Item $dest "$dest.bak-$ts"
        Write-Step "backed up existing skill: skills\$($dir.Name)\SKILL.md.bak-$ts"
    }
    Copy-Item $src $dest -Force
    Write-Step "installed skill: $($dir.Name)"
}

# ---- 4. idempotent AGENTS.md merge ---------------------------------------------------
if (-not $NoAgentMerge) {
    if ([string]::IsNullOrWhiteSpace($AgentTarget)) { $AgentTarget = Join-Path $DshHome "AGENTS.md" }
    $tplPath = Join-Path $SourceDir "templates\AGENTS.md"
    $content = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
    $content = $content.Replace("{{DSH_HOME}}", $DshHome).
        Replace("{{PROFILE}}", $ProfileName).
        Replace("{{WEB_PORT}}", "$WebPort")
    $BEGIN = "<!-- dsh-safe-start:begin -->"
    $END = "<!-- dsh-safe-start:end -->"
    $block = "$BEGIN`n$content`n$END`n"

    $existing = ""
    $exists = Test-Path $AgentTarget
    if ($exists) { $existing = [System.IO.File]::ReadAllText($AgentTarget, [System.Text.Encoding]::UTF8) }

    $new = ""
    if ($exists) {
        $bIdx = $existing.IndexOf($BEGIN)
        if ($bIdx -ge 0) {
            $eIdx = $existing.IndexOf($END, $bIdx)
            if ($eIdx -lt 0) {
                $new = $existing.Substring(0, $bIdx) + $block       # repair broken block
            } else {
                $eIdx += $END.Length
                # strip newlines right after the old end marker so repeated
                # installs converge to byte-identical content (no drift)
                $tail = $existing.Substring($eIdx).TrimStart("`r", "`n")
                $new = $existing.Substring(0, $bIdx) + $block + $tail
            }
        } else {
            $new = $existing.TrimEnd("`r", "`n") + "`n`n" + $block # append managed block
        }
    } else {
        $new = $block
    }

    if (-not $exists -or $new -ne $existing) {
        if ($DryRun) {
            Write-Step "DRY-RUN: would $(if ($exists) { 'update' } else { 'create' }) AGENTS.md -> $AgentTarget"
        } else {
            if ($exists) { Copy-Item $AgentTarget "$AgentTarget.bak-$ts"; Write-Step "backed up: $AgentTarget.bak-$ts" }
            [System.IO.File]::WriteAllText($AgentTarget, $new, $utf8NoBom)
            Write-Step "AGENTS.md updated: $AgentTarget"
        }
    } else {
        Write-Step "AGENTS.md already current (no change): $AgentTarget"
    }
}

# ---- 5. copy scripts + templates -----------------------------------------------------
$toolDir = Join-Path $DshHome "scripts\dsh-safe-start"
foreach ($pair in @(@("scripts", $toolDir), @("templates", (Join-Path $toolDir "templates")))) {
    $sub, $destDir = $pair
    if ($DryRun) {
        Write-Step "DRY-RUN: would sync $sub\* -> $destDir"
        continue
    }
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    foreach ($f in (Get-ChildItem (Join-Path $SourceDir $sub) -File)) {
        $dest = Join-Path $destDir $f.Name
        if ((Test-Path $dest) -and -not $Force) {
            if ((Get-FileHash $f.FullName).Hash -eq (Get-FileHash $dest).Hash) {
                continue                                   # identical, skip
            }
            Write-Warn "skip existing differing file (use -Force to overwrite): $dest"
            continue
        }
        Copy-Item $f.FullName $dest -Force
        Write-Step "installed $sub\$($f.Name) -> $dest"
    }
}

# ---- 6. optional watchdog scheduled task ----------------------------------------------
if ($RegisterWatchdog) {
    $watchdogPath = Join-Path $toolDir "watchdog.ps1"
    $logPath = Join-Path $toolDir "watchdog.log"
    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $actionArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$watchdogPath`" -Port $WebPort -IntervalSeconds $WatchdogInterval -LogFile `"$logPath`""
    if (-not [string]::IsNullOrWhiteSpace($WatchdogStartCommand)) {
        $actionArgs += " -StartCommand `"$WatchdogStartCommand`""
    }
    if ($DryRun) {
        Write-Step "DRY-RUN: would register scheduled task dsh-safe-start-watchdog (port $WebPort, ${WatchdogInterval}s): $actionArgs"
    } else {
        try {
            $action = New-ScheduledTaskAction -Execute $psExe -Argument $actionArgs
            # -User 限制触发用户：否则多用户机器上任何用户登录都会拉起 watchdog
            $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
            $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
            Register-ScheduledTask -TaskName "dsh-safe-start-watchdog" -Action $action -Trigger $trigger `
                -Principal $principal -Description "dsh-safe-start: poll DSH web port and relaunch when down" -Force | Out-Null
            # PS 5.1 脚本文件上下文中 cmdlet 的某些错误不会被 -ErrorAction Stop 捕获
            # （try/catch 会漏），因此注册后必须显式验证，查不到任务就按失败处理。
            $verify = Get-ScheduledTask -TaskName "dsh-safe-start-watchdog" -ErrorAction SilentlyContinue
            if (-not $verify) {
                throw "registration verification failed (task not found after Register-ScheduledTask)"
            }
            Write-Step "registered scheduled task: dsh-safe-start-watchdog (logon trigger)"
        } catch {
            Write-Warn "could not register scheduled task: $($_.Exception.Message)"
            Write-Warn "fallback: run this script as Administrator, or put a shortcut to"
            Write-Warn "  $watchdogPath"
            Write-Warn "into the Startup folder (Win+R -> shell:startup)."
        }
    }
} else {
    Write-Step "watchdog registration skipped (pass -RegisterWatchdog to enable)"
}

# ---- 7. summary ------------------------------------------------------------------------
Write-Host ""
Write-Host "== dsh-safe-start install summary =="
Write-Host "  skills    : $DshHome\skills\dsh-beginner-self-config, dsh-safe-config, dsh-crash-recovery, dsh-plugin-install, dsh-plugin-dev"
if (-not $NoAgentMerge) { Write-Host "  AGENTS.md : $AgentTarget (managed block)" }
Write-Host "  toolkit   : $toolDir (backup/rollback/watchdog/healthcheck + templates)"
if ($RegisterWatchdog) { Write-Host "  watchdog  : scheduled task dsh-safe-start-watchdog (port $WebPort, ${WatchdogInterval}s)" }
Write-Host ""
Write-Host "Next steps:"
Write-Host "  1. New sessions will auto-load the installed skills."
Write-Host "  2. Review $DshHome\AGENTS.md once; it is now the service config iron rules."
Write-Host "  3. Try it:  & '$toolDir\backup.ps1'   and   & '$toolDir\healthcheck.ps1'"
exit 0
