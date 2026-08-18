<#
.SYNOPSIS
  dsh-safe-start backup: snapshot DSH profile config files into a timestamped backup directory.

.DESCRIPTION
  Copies package.json, pnpm-workspace.yaml and cordis.patch.yml from a DSH profile
  directory into <BackupRoot>/dsh-safe-start-<timestamp>/. Writes manifest.txt with
  SHA-256 hashes so a later restore can verify integrity. Idempotent: every run
  creates a fresh timestamped directory and never touches existing backups.

.PARAMETER DshHome
  DSH home directory. Defaults to $env:DSH_HOME.

.PARAMETER ProfileName
  Profile directory name under $DshHome/profiles. Defaults to "web".

.PARAMETER BackupRoot
  Directory holding all timestamped backups. Defaults to $DshHome/backups/dsh-safe-start.

.PARAMETER FileNames
  Comma-separated file names (relative to the profile dir) to snapshot.

.PARAMETER Keep
  When set, prune old backups beyond -KeepCount (oldest first).

.PARAMETER KeepCount
  Maximum backups to keep when -Keep is set. Defaults to 20.

.EXAMPLE
  .\backup.ps1
  .\backup.ps1 -DshHome F:\DSH\.dsh -Keep -KeepCount 20
#>
[CmdletBinding()]
param(
    [string]$DshHome = $env:DSH_HOME,
    [string]$ProfileName = "web",
    [string]$BackupRoot = "",
    [string]$FileNames = "package.json,pnpm-workspace.yaml,cordis.patch.yml",
    [switch]$Keep,
    [int]$KeepCount = 20
)

$ErrorActionPreference = "Stop"

function Write-Step([string]$msg) { Write-Host "[backup] $msg" }
function Write-Err([string]$msg) { Write-Host "[backup] ERROR: $msg" -ForegroundColor Red }

# ---- resolve DSH home -------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($DshHome)) {
    Write-Err "DSH_HOME is not set. Pass -DshHome explicitly (e.g. -DshHome F:\DSH\.dsh)."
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

# ---- resolve backup root -----------------------------------------------------
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $DshHome "backups\dsh-safe-start"
}
New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null

# ---- disk space guard (snapshots are small, but warn on a nearly-full disk) ------
try {
    $drive = [System.IO.DriveInfo]::new(([System.IO.Path]::GetPathRoot($BackupRoot)))
    if ($drive.AvailableFreeSpace -lt 100MB) {
        Write-Host ("[backup] WARNING: low disk space on {0} ({1} MB free)" -f `
            $drive.Name, [math]::Round($drive.AvailableFreeSpace / 1MB, 0)) -ForegroundColor Yellow
    }
} catch {
    # drive info is best-effort; never fail the backup over it
}

# ---- create the timestamped snapshot ----------------------------------------
# Milliseconds + uniqueness loop: two runs in the same second must never
# overwrite each other's snapshot directory.
$base = "dsh-safe-start-$(Get-Date -Format 'yyyyMMdd-HHmmssfff')"
$backupDir = Join-Path $BackupRoot $base
$n = 1
while (Test-Path $backupDir) {
    $backupDir = Join-Path $BackupRoot "$base-$n"
    $n++
}
New-Item -ItemType Directory -Path $backupDir | Out-Null

$manifest = [System.Collections.Generic.List[string]]::new()
$copied = 0
foreach ($name in ($FileNames.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
    $src = Join-Path $profileDir $name
    if (-not (Test-Path $src)) {
        Write-Step "skip (not present): $name"
        continue
    }
    Copy-Item $src (Join-Path $backupDir $name)
    $hash = (Get-FileHash $src -Algorithm SHA256).Hash
    $manifest.Add("$name`t$hash")
    $copied++
}
$manifest.Add("profile`t$profileDir")
$manifest.Add("created`t$(Get-Date -Format o)")

if ($copied -eq 0) {
    Write-Err "No matching files under $profileDir (FileNames: $FileNames). Nothing backed up."
    Remove-Item $backupDir -Recurse -Force
    exit 1
}

# Write manifest as UTF-8 WITHOUT BOM so tools parsing it never see a BOM.
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllLines((Join-Path $backupDir "manifest.txt"), $manifest, $utf8NoBom)

Write-Step "snapshot created: $backupDir ($copied file(s))"

# ---- optional pruning ---------------------------------------------------------
if ($Keep) {
    $all = Get-ChildItem $BackupRoot -Directory -Filter "dsh-safe-start-*" |
        Sort-Object Name -Descending
    foreach ($old in $all | Select-Object -Skip $KeepCount) {
        Remove-Item $old.FullName -Recurse -Force
        Write-Step "pruned: $($old.Name)"
    }
}

exit 0
