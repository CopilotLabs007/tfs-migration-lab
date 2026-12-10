. (Join-Path $PSScriptRoot "Common.ps1")

Write-Host "TFS collection: $CollectionUrl"
$null = Invoke-TfsRest -Method GET -Path "_apis/projects?`$top=1"
$processes = Invoke-TfsRest -Method GET -Path "_apis/process/processes"
$agile = $processes.value | Where-Object { $_.name -eq "Agile" } | Select-Object -First 1
if (-not $agile) { throw "Agile process template was not found. Check the collection process templates." }

$projects = @(
    @{ Name=$Config.TfvcProject; SourceControl="Tfvc" },
    @{ Name=$Config.GitProject;  SourceControl="Git" }
)
foreach ($p in $projects) {
    if (Get-TfsProject -Name $p.Name) {
        Write-Host "Project already exists; skipping: $($p.Name)" -ForegroundColor Yellow
        continue
    }
    $body = @{
        name = $p.Name
        description = $Config.Description
        capabilities = @{
            versioncontrol = @{ sourceControlType = $p.SourceControl }
            processTemplate = @{ templateTypeId = $agile.id }
        }
    }
    Write-Host "Creating $($p.Name) ($($p.SourceControl))..."
    $op = Invoke-TfsRest -Method POST -Path "_apis/projects" -Body $body
    if (-not $op.url) { throw "Project creation did not return an operation URL: $($op | ConvertTo-Json -Depth 8)" }
    Wait-TfsOperation -StatusUrl $op.url | Out-Null
    Write-Host "Created: $($p.Name)" -ForegroundColor Green
}
Write-Host "Project provisioning complete."
