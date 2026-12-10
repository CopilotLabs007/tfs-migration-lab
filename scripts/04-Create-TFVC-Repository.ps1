. (Join-Path $PSScriptRoot "Common.ps1")

$project = Get-TfsProject -Name $Config.TfvcProject
if (-not $project) { throw "TFVC project not found. Run Script 01 first." }
Write-Host "sourceControlType - $($project.capabilities.versioncontrol.sourceControlType)"
if ($project.capabilities.versioncontrol.sourceControlType -ne "Tfvc") {
    Write-Warning "Project source control reported as '$($project.capabilities.versioncontrol.sourceControlType)'. This script expects a TFVC project."
}
$tf = Get-TfExe
$workRoot = Join-Path $env:TEMP "TFS-Lab-TFVC"
New-Item -ItemType Directory -Force -Path $workRoot | Out-Null
$workspace = "TFS-Lab-TFVC-$env:COMPUTERNAME"
$serverPath = "`$/$($Config.TfvcProject)"
$localPath = Join-Path $workRoot "src"

# Create workspace if it does not already exist.
& $tf workspaces /collection:$CollectionUrl
if ($LASTEXITCODE -ne 0) { throw "Unable to query TFVC workspaces." }
& $tf workspace /new $workspace /collection:$CollectionUrl /noprompt
if ($LASTEXITCODE -ne 0) { Write-Host "Workspace may already exist; attempting to use it." -ForegroundColor Yellow }

New-Item -ItemType Directory -Force -Path $localPath | Out-Null
& $tf workfold /map $serverPath $localPath /workspace:$workspace /collection:$CollectionUrl
if ($LASTEXITCODE -ne 0) { throw "TFVC workspace mapping failed." }

$source = Join-Path $PSScriptRoot "..\sample-data\TFVCApp"
Copy-Item (Join-Path $source "*") $localPath -Recurse -Force
Push-Location $localPath
try {
    & $tf add . /recursive
    if ($LASTEXITCODE -ne 0) { throw "tf add failed." }
    & $tf checkin . /recursive /comment:"Initial Fabrikam TFVC sample application" /noprompt
    if ($LASTEXITCODE -ne 0) { throw "tf checkin failed. Check workspace mapping and permissions." }
} finally { Pop-Location }
Write-Host "TFVC sample source checked in to $serverPath" -ForegroundColor Green
