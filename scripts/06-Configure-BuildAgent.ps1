. (Join-Path $PSScriptRoot "Common.ps1")

$agentPath = $Config.AgentExtractedPath
$configCmd = Join-Path $agentPath "config.cmd"
if (-not (Test-Path $configCmd)) {
    throw "Agent config.cmd not found at '$configCmd'. Extract a TFS-2018-compatible Windows agent package there first."
}
$pool = Invoke-TfsRest -Method GET -Path "_apis/distributedtask/pools?poolName=$([uri]::EscapeDataString($Config.AgentPoolName))"
if (-not $pool.value -or $pool.value.Count -eq 0) {
    throw "Agent pool '$($Config.AgentPoolName)' not found. Create it in Collection settings > Agent pools, then rerun."
}
$arguments = @(
  "--unattended",
  "--url", $CollectionUrl,
  "--auth", "Integrated",
  "--pool", $Config.AgentPoolName,
  "--agent", $Config.AgentName,
  "--work", $Config.AgentWorkFolder
)
if ($Config.AgentRunAsService) {
    if (-not $Config.AgentServiceAccount) { throw "Set AgentServiceAccount in config before service registration." }
    $arguments += @("--runAsService","--windowsLogonAccount",$Config.AgentServiceAccount)
}
Push-Location $agentPath
try {
    & $configCmd @arguments
    if ($LASTEXITCODE -ne 0) { throw "Agent configuration failed with exit code $LASTEXITCODE." }
} finally { Pop-Location }
Write-Host "Agent configured. Check Collection settings > Agent pools > $($Config.AgentPoolName)." -ForegroundColor Green
