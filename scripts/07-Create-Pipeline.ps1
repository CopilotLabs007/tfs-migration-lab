. (Join-Path $PSScriptRoot "Common.ps1")

$project = Get-TfsProject -Name $Config.GitProject
if (-not $project) { throw "Git project not found. Run Script 01 first." }
$repos = Invoke-TfsRest -Method GET -Path "_apis/git/repositories?projectId=$($project.id)"
$repo = $repos.value | Where-Object { $_.name -eq "Fabrikam-Web" } | Select-Object -First 1
if (-not $repo) { throw "Fabrikam-Web repository not found. Run Script 05 first." }

# YAML build support depends on the exact TFS 2018 update. This is a best-effort
# YAML definition scaffold; TFS 2018 RTW/Update 1 may not support this process type.
$yamlPath = Join-Path $PSScriptRoot "..\sample-data\pipelines\azure-pipelines.yml"
$yamlContent = Get-Content $yamlPath -Raw
$repoRoot = Join-Path $env:TEMP "TFS-Lab-Git"
if (-not (Test-Path $repoRoot)) { throw "Local Git working copy not found. Run Script 05 first." }
Copy-Item $yamlPath (Join-Path $repoRoot "azure-pipelines.yml") -Force
Push-Location $repoRoot
try {
    git add azure-pipelines.yml
    git commit -m "Add sample CI pipeline"
    if ($LASTEXITCODE -eq 0) {
        git push origin main
        if ($LASTEXITCODE -ne 0) { throw "Could not push pipeline YAML to main." }
    } else {
        Write-Host "Pipeline YAML may already be committed; continuing." -ForegroundColor Yellow
    }
} finally { Pop-Location }

$existing = Invoke-TfsRest -Method GET -Path "_apis/build/definitions?name=Fabrikam-CI&`$top=100"
if ($existing.value -and $existing.value.Count -gt 0) {
    Write-Host "Build definition Fabrikam-CI already exists; skipping."
    return
}
$body = @{
  name = "Fabrikam-CI"
  type = "build"
  queueStatus = "enabled"
  queue = @{ name = $Config.AgentPoolName }
  repository = @{
    id = $repo.id
    name = $repo.name
    type = "TfsGit"
    url = $repo.remoteUrl
    defaultBranch = "refs/heads/main"
    properties = @{ cleanOptions="0"; fetchDepth="0"; reportBuildStatus="true" }
  }
  process = @{ type = 2; yamlFilename = "/azure-pipelines.yml" }
  path = "\"
}
try {
    $created = Invoke-TfsRest -Method POST -Path "_apis/build/definitions" -Body $body
    Write-Host "Created YAML build definition: $($created.name)" -ForegroundColor Green
} catch {
    Write-Warning "TFS rejected YAML pipeline definition. This may be an unsupported TFS 2018 update or build schema difference. Create a Classic build definition in the portal, or export a definition from your exact server update and adapt it. Error: $($_.Exception.Message)"
}
