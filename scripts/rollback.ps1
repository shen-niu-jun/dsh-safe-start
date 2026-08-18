<#
.SYNOPSIS
  dsh-safe-start rollback: list snapshots and restore one back into the DSH profile.

.DESCRIPTION
  -List shows available snapshots. Restoring copies the snapshot files over the
  current profile files. Before restoring, the CURRENT state is snapshotted into a
  pre-rollback backup directory, so the restore is always reversible.

.PARAMETER DshHome
  DSH home directory. Defaults to $env:DSH_HOME.

.PARAMETER ProfileName
  Profile directory name under $DshHome/profiles. Defaults to "web".

.PARAMETER BackupRoot
  Directory holding all timestamped backups. Must match the one backup.ps1 used.

.PARAMETER List
  Only list available snapshots and exit.

.PARAMETER Target
  Exact snapshot directory name, e.g. "dsh-safe-start-20260101-120000".

.PARAMETER Latest
  Restore the newest snapshot.

.PARAMETER Yes
  Skip the confirmation prompt (for automation).

.EXAMPLE
  .\rollback.ps1 -List
  .\rollback.ps1 -Latest
  .\rollback.ps1 -Target dsh-safe-start-20260101-120000 -Yes
#>
[CmdletBinding()]
param(
    [string]$DshHome = $env:DSH_HOME,
    [string]$ProfileName = "web",
    [string]$BackupRoot = "",
    [switch]$List,
    [string]$Target = "",
    [switch]$Latest,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"

function Write-Step([string]$msg) { Write-Host "[rollback] $msg" }
function Write-Err([string]$msg) { Write-Host "[rollback] ERROR: $msg" -ForegroundColor Red }

# ---- resolve DSH home ---------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($DshHome)) {
    Write-Err "DSH_HOME is not set. Pass -DshHome explicitly."
    exit 1
}
$DshHome = [System.IO.Path]::GetFullPath($DshHome)
if (-not (Test-Path $DshHome)) {
    Write-Err "DSH home does not exist: $DshHome"
    exit 1
}
$profileDir = Join-Path $DshHome "profiles\$ProfileName"
if (-not (Test-Path $profileDir)) {
    Write-Err "Profile directory does not exist: $profileDir"
    exit 1
}

# ---- resolve backup root -------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $DshHome "backups\dsh-safe-start"
}
if (-not (Test-Path $BackupRoot)) {
    Write-Err "No backups found under $BackupRoot. Run backup.ps1 first."
    exit 1
}
$snapshots = Get-ChildItem $BackupRoot -Directory -Filter "dsh-safe-start-*" |
    Sort-Object Name -Descending
if (-not $snapshots) {
    Write-Err "No snapshots (dsh-safe-start-*) found under $BackupRoot."
    exit 1
}

# ---- list mode ----------------------------------------------------------------
if ($List) {
    Write-Host "Available snapshots under $BackupRoot :"
    foreach ($s in $snapshots) {
        $files = @(Get-ChildItem $s.FullName -File | Where-Object { $_.Name -ne "manifest.txt" })
        Write-Host ("  {0}  ({1} file(s))" -f $s.Name, $files.Count)
    }
    exit 0
}

# ---- select target --------------------------------------------------------------
# NOTE: local variable must NOT be named $target (PowerShell is case-insensitive,
# so it would shadow the -Target parameter and wipe the user's input).
$chosen = $null
if (-not [string]::IsNullOrWhiteSpace($Target)) {
    $chosen = Join-Path $BackupRoot $Target
    if (-not (Test-Path $chosen)) {
        Write-Err "Snapshot not found: $Target"
        exit 1
    }
} elseif ($Latest) {
    $chosen = $snapshots[0].FullName
} else {
    Write-Err "Nothing to do: pass -List, -Latest or -Target <name>."
    Write-Err "Available snapshots:"
    foreach ($s in $snapshots) { Write-Err "  $($s.Name)" }
    exit 1
}

# ---- pre-restore safety backup of the CURRENT state -----------------------------
$base = "pre-rollback-$(Get-Date -Format 'yyyyMMdd-HHmmssfff')"
$preDir = Join-Path $BackupRoot $base
$n = 1
while (Test-Path $preDir) {
    $preDir = Join-Path $BackupRoot "$base-$n"
    $n++
}
New-Item -ItemType Directory -Path $preDir | Out-Null
$preCopied = 0
foreach ($f in (Get-ChildItem $chosen -File | Where-Object { $_.Name -ne "manifest.txt" })) {
    $src = Join-Path $profileDir $f.Name
    if (Test-Path $src) {
        Copy-Item $src (Join-Path $preDir $f.Name)
        $preCopied++
    }
}
Write-Step "current state snapshotted: $preDir ($preCopied file(s))"

# ---- confirm ----------------------------------------------------------------------
if (-not $Yes) {
    $answer = Read-Host "Restore snapshot '$([System.IO.Path]::GetFileName($chosen))' into $profileDir ? [y/N]"
    if ($answer -notmatch "^[yY]") {
        Write-Step "Aborted by user. Current state is safe in $preDir"
        exit 0
    }
}

# ---- restore ------------------------------------------------------------------------
$restored = 0
foreach ($f in (Get-ChildItem $chosen -File | Where-Object { $_.Name -ne "manifest.txt" })) {
    Copy-Item $f.FullName (Join-Path $profileDir $f.Name) -Force
    Write-Step "restored: $($f.Name)"
    $restored++
}
if ($restored -eq 0) {
    Write-Err "Snapshot contains no files to restore."
    exit 1
}

# ---- verify against manifest hashes --------------------------------------------------
$manifestPath = Join-Path $chosen "manifest.txt"
if (Test-Path $manifestPath) {
    foreach ($line in (Get-Content $manifestPath)) {
        $parts = $line -split "`t"
        if ($parts.Count -ne 2) { continue }
        $name, $expected = $parts[0], $parts[1]
        if ($name -in @("profile", "created")) { continue }
        $current = Join-Path $profileDir $name
        if (Test-Path $current) {
            $actual = (Get-FileHash $current -Algorithm SHA256).Hash
            if ($actual -eq $expected) {
                Write-Step "verified: $name"
            } else {
                Write-Host "[rollback] WARNING: hash mismatch for $name (file may have changed since snapshot)" -ForegroundColor Yellow
            }
        }
    }
}

Write-Step "restore complete from $([System.IO.Path]::GetFileName($chosen))"
Write-Host "[rollback] Next: run --dump-config to verify, then ask the user to restart." -ForegroundColor Cyan
exit 0
