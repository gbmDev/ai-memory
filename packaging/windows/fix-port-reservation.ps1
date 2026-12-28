<#
  fix-port-reservation.ps1 - give the ai-memory port back permanently.

  Symptom: "binding 127.0.0.1:49374 ... os error 10013". The default port sits in the Windows
  dynamic range (49152-65535), and WinNAT / Hyper-V reserves blocks of it at every boot. When
  a reserved block covers the port, the server cannot bind.

  Fix: stop WinNAT, add a persistent administrative exclusion for this one port (Windows never
  hands it to another reserver again; applications can still bind it), start WinNAT again, then
  start ai-memory. WSL / Docker networking drops for a few seconds while WinNAT is stopped.

  Run: right-click > "Run with PowerShell" (the script asks for elevation).
#>
param([int]$Port = $(if ($env:AI_MEMORY_PORT) { [int]$env:AI_MEMORY_PORT } else { 49374 }))
$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Start-Process powershell -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Port', $Port)
  return
}

# An administrative exclusion is listed with a trailing '*'.
$already = netsh interface ipv4 show excludedportrange protocol=tcp | Select-String -Pattern "^\s*$Port\s+$Port\s+\*\s*$"
if ($already) {
  Write-Host "Port $Port already has an administrative exclusion."
} else {
  Write-Host 'Stopping WinNAT...'
  net stop winnat | Out-Null
  try {
    netsh int ipv4 add excludedportrange protocol=tcp startport=$Port numberofports=1 store=persistent
  } finally {
    net start winnat | Out-Null
  }
  Write-Host "Port $Port is now reserved permanently."
}

netsh interface ipv4 show excludedportrange protocol=tcp | Select-String -Pattern "\b$Port\b"
Write-Host 'Starting ai-memory...'
& (Join-Path $PSScriptRoot 'ai-memory-ensure.cmd') -StartServices
try {
  $c = New-Object Net.Sockets.TcpClient('127.0.0.1', $Port); $c.Close()
  Write-Host "ai-memory is up at 127.0.0.1:$Port" -ForegroundColor Green
} catch {
  Write-Host "ai-memory is not answering yet; see the logs folder in the data directory" -ForegroundColor Yellow
}
Read-Host 'Press Enter to close'
