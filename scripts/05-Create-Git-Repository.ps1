. (Join-Path $PSScriptRoot "Common.ps1")

$project = Get-TfsProject -Name $Config.GitProject
if (-not $project) { throw "Git project not found. Run Script 01 first." }
$repos = Invoke-TfsRest -Method GET -Path "_apis/git/repositories?projectId=$($project.id)"
$repo = $repos.value | Where-Object { $_.name -eq "Fabrikam-Web" } | Select-Object -First 1
if (-not $repo) {
    $repo = Invoke-TfsRest -Method POST -Path "_apis/git/repositories" -Body @{ name="Fabrikam-Web"; project=@{ id=$project.id } }
}
# Server-reported remoteUrl uses the VM's internal hostname, which may not resolve from here.
$repoUrl = "$CollectionUrl/$([uri]::EscapeDataString($project.name))/_git/$([uri]::EscapeDataString($repo.name))"
$work = Join-Path $env:TEMP "TFS-Lab-Git"
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null
Copy-Item (Join-Path $PSScriptRoot "..\sample-data\GitApp\*") $work -Recurse -Force
Push-Location $work
try {
    git init
    if ($LASTEXITCODE -ne 0) { throw "git init failed; install Git for Windows." }
    git config user.name "tfsadmin"
    git config user.email "tfs-lab-admin@contoso.local"
    git add .
    git commit -m "Initial Fabrikam sample application"
    if ($LASTEXITCODE -ne 0) { throw "Initial git commit failed." }
    git branch -M main
    #git remote remove origin 2>$null
    git remote add origin $repoUrl
    git push -u origin main
    if ($LASTEXITCODE -ne 0) {
        throw "Git push failed. Verify the TFS Git remote URL, repository permissions, TLS trust, and Git Credential Manager/Windows authentication."
    }
    git checkout -b feature/order-search
    "Feature branch sample change" | Add-Content README.md
    git add README.md
    git commit -m "Add order search feature branch sample"
    git push -u origin feature/order-search
    if ($LASTEXITCODE -ne 0) { throw "Feature branch push failed." }
} finally { Pop-Location }
Write-Host "Git repository populated: $repoUrl" -ForegroundColor Green
