# Run from a checkout with the repository Rust toolchain and Python 3.
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path $PSScriptRoot -Parent)
try {
    foreach ($name in @('ai-memory-ensure.cmd', 'ai-memory-ensure.ps1', 'ai-memory-maintenance.ps1',
                        'verify-ai-memory-backup.py', 'providers.example.json',
                        'fix-port-reservation.ps1', 'run-hidden.vbs')) {
        $path = Join-Path 'packaging/windows' $name
        if ((Get-Item -LiteralPath $path).Length -eq 0) { throw "Empty helper: $name" }
        if ($name.EndsWith('.ps1')) {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile(
                (Resolve-Path $path).Path, [ref]$null, [ref]$errors)
            if ($errors) { throw $errors[0] }
        }
    }
    python.exe -IB tests/hooks/test_windows_maintenance.py
    if ($LASTEXITCODE -ne 0) { throw 'Windows rotation contract failed' }
    $results = cargo test --locked -p ai-memory-consolidate -p ai-memory-mcp reviewed_ -- --format pretty
    $results | Write-Output
    if ($LASTEXITCODE -ne 0) { throw 'Reviewed retention failed' }
    foreach ($test in @('digest_binds_page_path_version_scope_and_provider_instance',
                        'reviewed_forget_sweep_rejects_drift_and_preserves_pinned_pages',
                        'reviewed_forget_blocks_unbound_token_retention')) {
        if (-not ($results -match ("::" + $test + " \.\.\. ok$"))) {
            throw "Required regression did not pass: $test"
        }
    }
} finally {
    Pop-Location
}
