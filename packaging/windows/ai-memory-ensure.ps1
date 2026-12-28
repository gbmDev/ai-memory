<#
  ai-memory-ensure.ps1 - single start point for a native Windows ai-memory server.

  Modes:
    (no args)       hook fast path: start the server if it is down. Never starts external services.
    -StartServices  same, and also start a provider tier's companion service (e.g. a local CLI
                    bridge) when the tier needs it, and wait up to 3 min for the server.
                    Run it from a terminal or a session hook, not from a Task Scheduler action:
                    the task's job object kills the server when this script exits
                    (docs/windows.md, Scenario E).
    -Force          stop the server, re-pick the provider and start again (implies -StartServices).
    -Status         short report.
    -Doctor         full read-only checklist for Claude Code and Codex.
    -Loud           echo log lines to the console.

  Configuration (all optional):
    AI_MEMORY_EXE        path to ai-memory.exe (default: see Resolve-AiMemoryExe)
    AI_MEMORY_DATA_DIR   data directory (default: %LOCALAPPDATA%\ai-memory)
    AI_MEMORY_PORT       loopback port (default: 49374)
    providers.json       LLM provider tiers, next to this script (see providers.example.json)
    <data-dir>\console   when it holds an index.html, served at /web through --web-ui-dir

  Rule: never fail loudly. A broken session-start hook hurts more than a missing server.
#>
[CmdletBinding()]
param([switch]$Force, [switch]$StartServices, [switch]$Status, [switch]$Doctor, [switch]$Loud)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'

function Resolve-AiMemoryExe {
  if ($env:AI_MEMORY_EXE -and (Test-Path $env:AI_MEMORY_EXE)) { return $env:AI_MEMORY_EXE }
  $root = if ($env:AI_MEMORY_INSTALL_DIR) { $env:AI_MEMORY_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\ai-memory' }
  $flat = Join-Path $root 'ai-memory.exe'
  if (Test-Path $flat) { return $flat }
  # Versioned layout (Programs\ai-memory\<version>\ai-memory.exe): newest version wins.
  $versioned = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'ai-memory.exe') } |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending | Select-Object -First 1
  if ($versioned) { return (Join-Path $versioned.FullName 'ai-memory.exe') }
  $onPath = Get-Command 'ai-memory.exe' -ErrorAction SilentlyContinue
  if ($onPath) { return $onPath.Source }
  return $flat
}

$Bin       = Resolve-AiMemoryExe
$DataDir   = if ($env:AI_MEMORY_DATA_DIR) { $env:AI_MEMORY_DATA_DIR } else { Join-Path $env:LOCALAPPDATA 'ai-memory' }
if (Test-Path -LiteralPath (Join-Path $DataDir '.maintenance')) { exit 0 }
if (-not $env:AI_MEMORY_BACKUP_DIR) {
  $env:AI_MEMORY_BACKUP_DIR = Join-Path (Split-Path $DataDir -Parent) 'ai-memory-backups'
}
$Port      = if ($env:AI_MEMORY_PORT) { [int]$env:AI_MEMORY_PORT } else { 49374 }
$LogFile   = Join-Path $DataDir 'logs\ensure.log'
$Providers = Join-Path $PSScriptRoot 'providers.json'
$ProbeSec  = 3
if ($Force) { $StartServices = $true }

function Write-EnsureLog([string]$Message) {
  try {
    $dir = Split-Path $LogFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
  } catch { }
  if ($Loud) { Write-Host $Message }
}

function Test-ServerUp {
  try {
    $c = New-Object System.Net.Sockets.TcpClient
    $a = $c.BeginConnect('127.0.0.1', $Port, $null, $null)
    $ok = $a.AsyncWaitHandle.WaitOne(500)
    if ($ok) { $c.EndConnect($a) }
    $c.Close(); return $ok
  } catch { return $false }
}

function Get-DotEnvValue([string]$File, [string]$Key) {
  if (-not (Test-Path $File)) { return $null }
  $line = Select-String -Path $File -Pattern ("^{0}\s*=" -f [regex]::Escape($Key)) | Select-Object -Last 1
  if (-not $line) { return $null }
  return (($line.Line -split '=', 2)[1]).Trim().Trim('"').Trim("'")
}

function Get-TierKey($Tier) {
  if ($Tier.api_key_env) {
    $v = [Environment]::GetEnvironmentVariable($Tier.api_key_env)
    if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    if ($Tier.api_key_dotenv) {
      $v = Get-DotEnvValue $Tier.api_key_dotenv $Tier.api_key_env
      if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    }
  }
  return $null
}

function Get-FirstModelId([string]$BaseUrl, [string]$Key) {
  try {
    $h = @{}
    if ($Key) { $h['Authorization'] = "Bearer $Key" }
    $r = Invoke-RestMethod -Uri ($BaseUrl.TrimEnd('/') + '/models') -Headers $h -TimeoutSec $ProbeSec -ErrorAction Stop
    if ($r.data -and $r.data.Count -gt 0) { return [string]$r.data[0].id }
  } catch { }
  return $null
}

function Start-TierService($Tier) {
  if (-not $Tier.start_script) { return $false }
  if (-not (Test-Path $Tier.start_script)) {
    Write-EnsureLog ("SERVICE tier '{0}': script missing ({1})" -f $Tier.name, $Tier.start_script); return $false
  }
  Write-EnsureLog ("SERVICE tier '{0}': starting via {1}" -f $Tier.name, (Split-Path $Tier.start_script -Leaf))
  $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Tier.start_script)
  if ($Tier.start_args) { $argList += $Tier.start_args }
  try {
    $p = Start-Process -FilePath 'powershell' -ArgumentList $argList -WorkingDirectory $Tier.start_cwd -WindowStyle Hidden -PassThru -ErrorAction Stop
    $p.WaitForExit(180000) | Out-Null
    return $true
  } catch {
    Write-EnsureLog ("SERVICE tier '{0}': failed - {1}" -f $Tier.name, $_.Exception.Message); return $false
  }
}

function Select-Provider([bool]$AllowStart) {
  if (-not (Test-Path $Providers)) { Write-EnsureLog 'PROVIDER providers.json missing'; return $null }
  $cfg = Get-Content $Providers -Raw | ConvertFrom-Json
  foreach ($tier in $cfg.tiers) {
    if ([string]::IsNullOrWhiteSpace($tier.base_url)) { Write-EnsureLog ("PROVIDER tier '{0}' skipped (empty base_url)" -f $tier.name); continue }
    $key   = Get-TierKey $tier
    $probe = Get-FirstModelId $tier.base_url $key
    if ([string]::IsNullOrWhiteSpace($probe) -and $AllowStart -and $tier.start_script) {
      if (Start-TierService $tier) { $key = Get-TierKey $tier; $probe = Get-FirstModelId $tier.base_url $key }
    }
    if ([string]::IsNullOrWhiteSpace($probe)) { Write-EnsureLog ("PROVIDER tier '{0}' skipped (no answer at {1})" -f $tier.name, $tier.base_url); continue }
    $model = $tier.model
    if ([string]::IsNullOrWhiteSpace($model) -or $model -eq 'auto') { $model = $probe }
    Write-EnsureLog ("PROVIDER tier '{0}' won ({1} @ {2})" -f $tier.name, $model, $tier.base_url)
    return @{ provider = $tier.provider; model = $model; base_url = $tier.base_url; key = $key; tier = $tier.name }
  }
  return $null
}

function Invoke-Doctor {
  $srv = Test-ServerUp
  Write-Host ''
  Write-Host '=== ai-memory: doctor ===' -ForegroundColor Cyan
  Write-Host ("  binary                : {0}" -f $Bin)
  Write-Host ("  server 127.0.0.1:{0}  : {1}" -f $Port, $(if ($srv) { 'UP' } else { 'DOWN' }))
  $excluded = netsh interface ipv4 show excludedportrange protocol=tcp 2>$null |
    Where-Object { $_ -match '^\s*(\d+)\s+(\d+)' -and [int]$Matches[1] -le $Port -and [int]$Matches[2] -ge $Port }
  if ($excluded -and -not ($excluded -match '\*')) { Write-Host ("  port reservation      : {0} is inside a WinNAT/Hyper-V reserved range - run fix-port-reservation.ps1" -f $Port) -ForegroundColor Yellow }
  if ($srv) {
    $st = & $Bin --data-dir $DataDir status 2>&1 | Out-String
    foreach ($pat in @('pages:', 'sessions:', 'observations:', 'pending:', 'llm:')) {
      $l = ($st -split "`n" | Where-Object { $_ -match [regex]::Escape($pat) } | Select-Object -First 1)
      if ($l) { Write-Host ("  {0}" -f $l.Trim()) }
    }
  }
  Write-Host ''
  $cs = Join-Path $env:USERPROFILE '.claude\settings.json'
  $xh = Join-Path $env:USERPROFILE '.codex\hooks.json'
  $xc = Join-Path $env:USERPROFILE '.codex\config.toml'
  Write-Host ("  Claude Code hooks     : {0}" -f @(Select-String $cs -Pattern 'ai-memory' -SimpleMatch).Count)
  Write-Host ("  Claude Code MCP       : {0}" -f $(if (Select-String (Join-Path $env:USERPROFILE '.claude.json') -Pattern "$Port/mcp" -SimpleMatch -Quiet) { 'ok' } else { 'MISSING' }))
  Write-Host ("  Codex hooks           : {0}" -f @(Select-String $xh -Pattern 'ai-memory' -SimpleMatch).Count)
  Write-Host ("  Codex MCP             : {0}" -f $(if (Select-String $xc -Pattern 'mcp_servers.ai-memory' -SimpleMatch -Quiet) { 'ok' } else { 'MISSING' }))
  if (Test-Path $Providers) {
    foreach ($t in (Get-Content $Providers -Raw | ConvertFrom-Json).tiers) {
      $m = Get-FirstModelId $t.base_url (Get-TierKey $t)
      Write-Host ("  tier {0,-18}: {1}" -f $t.name, $(if ($m) { "alive ($m)" } else { 'silent' }))
    }
  }
  if (Test-Path $LogFile) { Write-Host ''; Write-Host '  last log lines:'; Get-Content $LogFile -Tail 5 | ForEach-Object { Write-Host "    $_" } }
  Write-Host ''
}

if ($Doctor) { Invoke-Doctor; exit 0 }

$up = Test-ServerUp
if ($Status) {
  if ($up) { Write-Host "ai-memory: UP at 127.0.0.1:$Port" } else { Write-Host 'ai-memory: DOWN' }
  if (Test-Path $LogFile) { Get-Content $LogFile -Tail 5 }
  exit 0
}
if ($up -and -not $Force) { exit 0 }
if (-not (Test-Path $Bin)) { Write-EnsureLog "ABORT binary not found: $Bin"; exit 0 }

if ($up -and $Force) {
  Write-EnsureLog 'FORCE re-picking the provider; stopping the running server'
  Get-Process -Name 'ai-memory' -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Bin } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 800
}

$pick = Select-Provider ([bool]$StartServices)
foreach ($v in @('AI_MEMORY_LLM_PROVIDER', 'AI_MEMORY_LLM_MODEL', 'AI_MEMORY_LLM_BASE_URL', 'LLM_API_KEY')) { [Environment]::SetEnvironmentVariable($v, $null) }
if ($pick) {
  [Environment]::SetEnvironmentVariable('AI_MEMORY_LLM_PROVIDER', $pick.provider)
  [Environment]::SetEnvironmentVariable('AI_MEMORY_LLM_MODEL', $pick.model)
  if ($pick.base_url) { [Environment]::SetEnvironmentVariable('AI_MEMORY_LLM_BASE_URL', $pick.base_url) }
  if ($pick.key) { [Environment]::SetEnvironmentVariable('LLM_API_KEY', $pick.key) }
} else {
  Write-EnsureLog 'PROVIDER no tier answered; starting in zero-LLM mode'
}

$serveArgs = @('--data-dir', $DataDir, 'serve', '--transport', 'http', '--bind', "127.0.0.1:$Port", '--enable-web')
$console = Join-Path $DataDir 'console'
if (Test-Path (Join-Path $console 'index.html')) { $serveArgs += @('--web-ui-dir', $console) }

# The server's stderr goes to a file: a hidden process otherwise loses the one
# line that explains a failed start (e.g. "binding 127.0.0.1:49374 ... os error
# 10013" when WinNAT reserved the port).
$ServeErr = Join-Path $DataDir 'logs\serve-stderr.log'
try {
  $proc = Start-Process -FilePath $Bin -ArgumentList $serveArgs -WindowStyle Hidden -RedirectStandardError $ServeErr -PassThru -ErrorAction Stop
} catch {
  Write-EnsureLog ("ERROR starting: {0}" -f $_.Exception.Message); exit 0
}

# A large store takes over a minute to start (and longer while migrations run).
# The scheduled task (-StartServices) waits up to 3 min; the session hook only
# 10 s so it never blocks a session start - the server keeps starting anyway.
$waitTicks = if ($StartServices) { 360 } else { 20 }
for ($i = 0; $i -lt $waitTicks; $i++) {
  Start-Sleep -Milliseconds 500
  if (Test-ServerUp) {
    $what = if ($pick) { "provider={0}/{1} (tier {2})" -f $pick.provider, $pick.model, $pick.tier } else { 'zero-LLM' }
    Write-EnsureLog ("OK server up after {0}s; {1}" -f [int](($i + 1) / 2), $what)
    exit 0
  }
  if ($proc.HasExited) { break }
}
$why = ''
if (Test-Path $ServeErr) { $why = (Get-Content $ServeErr -Tail 4 | Where-Object { $_ -match 'Error|Caused|error' }) -join ' | ' }
if ($proc.HasExited) { Write-EnsureLog ("FAIL server exited (code {0}): {1}" -f $proc.ExitCode, $why) }
elseif ($StartServices) { Write-EnsureLog ("STARTING server still starting after 3 min (pid {0}; migrations?) {1}" -f $proc.Id, $why) }
else { Write-EnsureLog ("STARTING server still starting (pid {0}); the watchdog task confirms" -f $proc.Id) }
exit 0
