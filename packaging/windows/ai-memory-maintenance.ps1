<#
  ai-memory-maintenance.ps1 - weekly upkeep for a native Windows ai-memory install.

  1. Backup through `ai-memory backup` (keeps the newest -KeepBackups "weekly-*.tar.gz")
  2. git gc on the wiki history (packs loose objects; checkpoints are kept)
  3. Optional: prune context-mode stores when CONTEXT_MODE_CLI points at its cli.bundle.mjs
  4. ai-memory logs older than -LogDays

  Meant for a weekly scheduled task. Run by hand with -Loud to echo the log.
  The server keeps running; `ai-memory backup` takes a consistent snapshot.
#>
[CmdletBinding()]
param([switch]$Loud, [int]$KeepBackups = 2, [int]$LogDays = 30)

$ErrorActionPreference = 'Continue'
$DataDir   = if ($env:AI_MEMORY_DATA_DIR) { $env:AI_MEMORY_DATA_DIR } else { Join-Path $env:LOCALAPPDATA 'ai-memory' }
$BackupDir = if ($env:AI_MEMORY_BACKUP_DIR) { $env:AI_MEMORY_BACKUP_DIR } else { Join-Path (Split-Path $DataDir -Parent) 'ai-memory-backups' }
$Wiki      = Join-Path $DataDir 'wiki'
$Log       = Join-Path $DataDir 'logs\maintenance.log'
$CmCli     = $env:CONTEXT_MODE_CLI

function Resolve-AiMemoryExe {
  if ($env:AI_MEMORY_EXE -and (Test-Path $env:AI_MEMORY_EXE)) { return $env:AI_MEMORY_EXE }
  $root = if ($env:AI_MEMORY_INSTALL_DIR) { $env:AI_MEMORY_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\ai-memory' }
  $flat = Join-Path $root 'ai-memory.exe'
  if (Test-Path $flat) { return $flat }
  $versioned = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'ai-memory.exe') } |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending | Select-Object -First 1
  if ($versioned) { return (Join-Path $versioned.FullName 'ai-memory.exe') }
  return $flat
}
$Bin = Resolve-AiMemoryExe

function Note([string]$m) {
  $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
  Add-Content -Path $Log -Value $line
  if ($Loud) { Write-Host $line }
}

Note '--- start'

# 1. Backup with rotation. Old backups are removed only after a new one exists.
if (Test-Path $Bin) {
  New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
  # Capture candidates before publishing. A short path may expand during enumeration.
  $previous = @(Get-ChildItem -LiteralPath $BackupDir -File -Filter 'weekly-*.tar.gz' -ErrorAction Stop)
  $dest = Join-Path $BackupDir ('weekly-{0}.tar.gz' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
  $pending = $dest + '.' + [guid]::NewGuid().ToString('N') + '.partial'
  $verify = Join-Path $PSScriptRoot 'verify-ai-memory-backup.py'
  $python = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $python -or !(Test-Path -LiteralPath $verify -PathType Leaf) -or $KeepBackups -lt 1) {
    Note 'backup skipped: Python 3, verify-ai-memory-backup.py and positive retention required'
    return
  }
  $out = & $Bin --data-dir $DataDir backup --to $pending 2>&1 | Out-String
  $complete = $false
  if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $pending -PathType Leaf)) {
    $validation = & $python.Source -IB $verify $pending 2>&1 | Out-String
    $complete = $? -and $LASTEXITCODE -eq 0
  }
  if ($complete -and $KeepBackups -gt 0) {
    try { [IO.File]::Move($pending, $dest) }
    catch { Note 'backup rename failed'; return }
    finally {
      if (Test-Path -LiteralPath $pending -PathType Leaf) {
        Remove-Item -LiteralPath $pending -ErrorAction Stop
      }
    }
    Note ("backup ok: {0} ({1:N0} MB)" -f $dest, ((Get-Item $dest).Length / 1MB))
    $previous | Sort-Object LastWriteTime -Descending | Select-Object -Skip ($KeepBackups - 1) |
      ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force; Note "old backup removed: $($_.Name)" }
  } else {
    if (Test-Path -LiteralPath $pending -PathType Leaf) {
      Remove-Item -LiteralPath $pending -ErrorAction Stop
    }
    Note ("backup FAILED; rotation skipped: {0}" -f ($out -split "`n" | Where-Object { $_ -match 'Error|error' } | Select-Object -First 1))
  }
}

# 2. git gc on the wiki. If it fails with "bad tree object", see README.md (history repair).
if (Test-Path (Join-Path $Wiki '.git')) {
  $before = (git -C $Wiki count-objects -v | Select-String '^size-pack:').ToString()
  $gc = git -C $Wiki gc --quiet 2>&1 | Out-String
  $code = $LASTEXITCODE
  $after = (git -C $Wiki count-objects -v | Select-String '^size-pack:').ToString()
  if ($code -eq 0) { Note "wiki git gc ok ($before -> $after KB)" }
  else { Note ("wiki git gc FAILED: {0}" -f $gc.Trim()) }
}

# 3. context-mode stores (optional companion tool)
if ($CmCli -and (Test-Path $CmCli)) {
  foreach ($root in @((Join-Path $env:USERPROFILE '.codex\context-mode'), (Join-Path $env:USERPROFILE '.claude\context-mode'))) {
    if (-not (Test-Path $root)) { continue }
    $r = node $CmCli storage --root $root --prune --apply 2>&1 | Select-String 'Removed'
    Note ("context-mode {0}: {1}" -f $root, $r)
  }
}

# 4. Old logs
$cut = (Get-Date).AddDays(-$LogDays)
Get-ChildItem (Join-Path $DataDir 'logs') -Filter 'ai-memory.log.*' | Where-Object { $_.LastWriteTime -lt $cut } |
  ForEach-Object { Remove-Item $_.FullName -Force; Note "old log removed: $($_.Name)" }

Note '--- end'
