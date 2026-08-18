<#
.SYNOPSIS
  dsh-safe-start healthcheck: one-shot DSH service health check across the four
  verification layers (config, boot manifest, plugin bundles, functional).

.DESCRIPTION
  L1 config : runs `dsh --profile <name> --dump-config` and scans the output for
              Error / ENOENT / Cannot find / duplicate / "has been registered".
  L2 boot   : fetches the web root, parses window.__DSH_BOOT__, reports entries.
  L3 load   : requests every plugin client.js URL listed in the boot manifest; a
              non-200 means that plugin failed to load (the classic
              "插件加载失败" symptom). Use this after a restart or before telling
              the user the service is healthy.
  L4 func   : not automatable; prints a reminder to check the UI manually.

  Exit code: 0 = all automatic layers pass
             1 = service reachable but some check failed
             2 = service unreachable
             3 = config layer could not run (missing bin.js or skipped)

.PARAMETER DshHome
  DSH home directory. Defaults to $env:DSH_HOME.

.PARAMETER ProfileName
  Profile name passed to --dump-config. Defaults to "web".

.PARAMETER BaseUrl
  Web root to probe. Defaults to http://127.0.0.1:3080.

.PARAMETER Port
  TCP port for the liveness pre-check. Defaults to 3080.

.PARAMETER EntryTimeoutSec
  Per-plugin client.js request timeout. Defaults to 8.

.PARAMETER MaxEntries
  Cap on how many plugins to probe (0 = all). Useful on slow machines.

.PARAMETER ExpectedPlugin
  Optional plugin id (as listed in bundles) that must appear in the boot entries.

.PARAMETER SkipDumpConfig
  Skip the L1 config layer (e.g. when node/bin.js is not available).

.PARAMETER Quiet
  Only print the summary line, not per-plugin details.

.EXAMPLE
  .\healthcheck.ps1
  .\healthcheck.ps1 -ExpectedPlugin dsh-better-sidebar
  .\healthcheck.ps1 -SkipDumpConfig -MaxEntries 10
#>
[CmdletBinding()]
param(
    [string]$DshHome = $env:DSH_HOME,
    [string]$ProfileName = "web",
    [string]$BaseUrl = "http://127.0.0.1:3080",
    [int]$Port = 3080,
    [int]$EntryTimeoutSec = 8,
    [int]$MaxEntries = 0,
    [string]$ExpectedPlugin = "",
    [switch]$SkipDumpConfig,
    [switch]$Quiet,
    [switch]$NoBaseline
)

$ErrorActionPreference = "Stop"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$results = [System.Collections.Generic.List[string]]::new()   # "LAYER: PASS|WARN|FAIL: detail"
$exitCode = 0

function Add-Result([string]$layer, [string]$status, [string]$detail) {
    # NOTE: the extra parens matter - inside a method call, commas separate
    # method arguments, so `-f` would only receive $layer without them.
    $results.Add(("{0} : {1} : {2}" -f $layer, $status, $detail))
    if ($status -eq "FAIL") { $script:exitCode = 1 }
}

# ---- L0: TCP liveness ---------------------------------------------------------
$alive = $false
try {
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $task = $client.ConnectAsync("127.0.0.1", $Port)
        $alive = $task.Wait(3000) -and $client.Connected
    } finally { $client.Dispose() }
} catch { $alive = $false }
if (-not $alive) {
    Write-Host "[healthcheck] FAIL: service unreachable on port $Port (TCP)" -ForegroundColor Red
    exit 2
}

# ---- L1: config layer -----------------------------------------------------------
$cfgFail = $false
$bin = ""
if (-not [string]::IsNullOrWhiteSpace($DshHome)) {
    $bin = Join-Path $DshHome "profiles\node_modules\@deepseek-ai\dsh\lib\bin.js"
}
if ([string]::IsNullOrWhiteSpace($DshHome)) {
    Add-Result "L1-config" "SKIP" "DSH_HOME not set (pass -DshHome)"
    $exitCode = 3
} elseif ($SkipDumpConfig) {
    Add-Result "L1-config" "SKIP" "skipped by -SkipDumpConfig"
} elseif (Test-Path $bin) {
    $out = (& node $bin --profile $ProfileName --dump-config 2>&1 | Out-String)
    $code = $LASTEXITCODE
    $signals = @('Error', 'ENOENT', 'Cannot find', 'duplicate', 'has been registered') |
        Where-Object { $out -match [regex]::Escape($_) }
    if ($code -ne 0 -or $signals.Count -gt 0) {
        $cfgFail = $true
        Add-Result "L1-config" "FAIL" ("exit=$code signals=$($signals -join ',')")
    } else {
        Add-Result "L1-config" "PASS" "dump-config clean (exit 0, no error signals)"
    }
} else {
    Add-Result "L1-config" "SKIP" "bin.js not found: $bin (pass -SkipDumpConfig to silence)"
    $exitCode = 3
}

# ---- L2: boot manifest ------------------------------------------------------------
$entries = @()
$boot = $null
try {
    $resp = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/" -TimeoutSec 10
    $m = [regex]::Match($resp.Content, 'window\.__DSH_BOOT__\s*=\s*(\{.*?\})\s*</script>', 'Singleline')
    if (-not $m.Success) {
        Add-Result "L2-boot" "FAIL" "no window.__DSH_BOOT__ found on $BaseUrl/"
    } else {
        $boot = $m.Groups[1].Value | ConvertFrom-Json
        $entries = @($boot.entries)
        $detail = "rev=$($boot.rev) entries=$($entries.Count)"
        if ($ExpectedPlugin -and -not ($entries | Where-Object { $_.id -eq $ExpectedPlugin })) {
            Add-Result "L2-boot" "FAIL" "$detail ; expected plugin missing: $ExpectedPlugin"
        } else {
            Add-Result "L2-boot" "PASS" $detail
        }
    }
} catch {
    Add-Result "L2-boot" "FAIL" $_.Exception.Message
}

# ---- L3: plugin bundles ------------------------------------------------------------
if ($entries.Count -gt 0) {
    $cap = if ($MaxEntries -gt 0) { [Math]::Min($MaxEntries, $entries.Count) } else { $entries.Count }
    $ok = 0; $bad = [System.Collections.Generic.List[string]]::new()
    foreach ($e in ($entries | Select-Object -First $cap)) {
        try {
            $r2 = Invoke-WebRequest -UseBasicParsing -Uri ($BaseUrl + $e.url) -TimeoutSec $EntryTimeoutSec
            if ($r2.StatusCode -eq 200) { $ok++ }
            else { $bad.Add("$($e.id) -> HTTP $($r2.StatusCode)") }
        } catch {
            $bad.Add("$($e.id) -> $($_.Exception.Message)")
        }
    }
    if ($bad.Count -gt 0) {
        Add-Result "L3-load" "FAIL" "$ok/$cap ok; failures: $($bad -join '; ')"
    } else {
        Add-Result "L3-load" "PASS" "$ok/$cap plugin client.js all 200"
    }
} else {
    Add-Result "L3-load" "SKIP" "no boot entries to probe"
}

# ---- L4: functional (manual) ---------------------------------------------------------
Add-Result "L4-func" "MANUAL" "open the UI and confirm the target entry/tool is usable"

# ---- report --------------------------------------------------------------------------
Write-Host ""
Write-Host "== dsh-safe-start healthcheck ==" -ForegroundColor Cyan
foreach ($r in $results) {
    $parts = $r -split " : ", 3
    $color = switch ($parts[1]) {
        "PASS"   { "Green" }
        "WARN"   { "Yellow" }
        "FAIL"   { "Red" }
        "MANUAL" { "Cyan" }
        default  { "Gray" }
    }
    if ($Quiet) {
        Write-Host ("  {0,-10} {1}" -f $parts[1], $parts[0]) -ForegroundColor $color
    } else {
        Write-Host ("  {0,-10} {1,-18} {2}" -f $parts[1], $parts[0], $parts[2]) -ForegroundColor $color
    }
}
Write-Host ""
Write-Host "result: $(if ($exitCode -eq 0) { 'ALL PASS' } elseif ($exitCode -eq 3) { 'CONFIG LAYER UNAVAILABLE' } else { 'SOME CHECKS FAILED' })"

# ---- baseline: save this run and diff against the previous one -----------------------
if (-not $NoBaseline) {
    $bDir = Join-Path $env:TEMP "dsh-safe-start-healthcheck"
    $bFile = Join-Path $bDir "healthcheck.json"
    $summary = [pscustomobject]@{
        time    = (Get-Date -Format o)
        exit    = $exitCode
        results = @($results)
    }
    if (Test-Path $bFile) {
        try {
            $prev = Get-Content $bFile -Raw | ConvertFrom-Json
            $prevFail = @($prev.results | Where-Object { $_ -like "* : FAIL : *" })
            $nowFail = @($results | Where-Object { $_ -like "* : FAIL : *" })
            Write-Host ""
            Write-Host ("[baseline] previous exit={0} ({1}) vs now exit={2}" -f `
                $prev.exit, $prev.time, $exitCode) -ForegroundColor Cyan
            if ($prevFail.Count -ne $nowFail.Count) {
                Write-Host ("[baseline] FAIL count changed: {0} -> {1}" -f `
                    $prevFail.Count, $nowFail.Count) -ForegroundColor Yellow
                $nowFail | ForEach-Object { Write-Host "  now FAIL: $_" -ForegroundColor Yellow }
            } elseif ($nowFail.Count -gt 0) {
                Write-Host "[baseline] same FAIL count as before ($($nowFail.Count))" -ForegroundColor Yellow
            } else {
                Write-Host "[baseline] no FAIL in either run (stable)" -ForegroundColor Green
            }
        } catch {
            Write-Host "[baseline] could not read previous baseline: $($_.Exception.Message)" -ForegroundColor Gray
        }
    } else {
        Write-Host ""
        Write-Host "[baseline] no previous baseline; this run saved to $bFile" -ForegroundColor Gray
    }
    New-Item -ItemType Directory -Path $bDir -Force | Out-Null
    $json = $summary | ConvertTo-Json -Depth 3
    [System.IO.File]::WriteAllText($bFile, $json, $utf8NoBom)
}

exit $exitCode
