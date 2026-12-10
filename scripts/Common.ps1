$ErrorActionPreference = "Stop"
$ScriptRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $ScriptRoot "config\lab-config.ps1")

$CollectionUrl = "$($Config.ServerUrl.TrimEnd('/'))/$($Config.CollectionName)"
$ApiVersion = $Config.ApiVersion

function Invoke-TfsRest {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        $Body = $null,
        [string]$ContentType = "application/json"
    )
    $uri = "$CollectionUrl/$($Path.TrimStart('/'))"
    if ($uri -notmatch '\?') { $uri += "?api-version=$ApiVersion" }
    elseif ($uri -notmatch 'api-version=') { $uri += "&api-version=$ApiVersion" }
    $params = @{
        Uri = $uri
        Method = $Method
        UseDefaultCredentials = $true
        ContentType = $ContentType
        Headers = @{ "Accept" = "application/json" }
    }
    if ($null -ne $Body) {
        if ($Body -is [string]) { $params.Body = $Body }
        else { $params.Body = ($Body | ConvertTo-Json -Depth 50 -Compress) }
    }
    Invoke-RestMethod @params
}
function Get-TfsProject {
    param([string]$Name)
    $all = Invoke-TfsRest -Method GET -Path "_apis/projects?stateFilter=wellFormed&`$top=1000"
    $match = @($all.value | Where-Object { $_.name -eq $Name }) | Select-Object -First 1
    if ($match) { Invoke-TfsRest -Method GET -Path "_apis/projects/$($match.id)?includeCapabilities=true" }
}
function Wait-TfsOperation {
    param([Parameter(Mandatory)][string]$StatusUrl,[int]$TimeoutSeconds=300)
    $until = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Seconds 3
        $op = Invoke-RestMethod -Uri $StatusUrl -Method GET -UseDefaultCredentials -Headers @{Accept="application/json"}
        if ($op.status -eq "succeeded") { return $op }
        if ($op.status -eq "failed" -or $op.status -eq "cancelled") {
            throw "TFS operation ended with status '$($op.status)': $($op | ConvertTo-Json -Depth 10)"
        }
    } while ((Get-Date) -lt $until)
    throw "Timed out waiting for TFS operation: $StatusUrl"
}
function Get-TfExe {
    $candidates = @(
      "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2017\Enterprise\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe",
      "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2017\Professional\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe",
      "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Enterprise\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe",
      "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Professional\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe",
      "${env:ProgramFiles(x86)}\Microsoft Visual Studio 14.0\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe"
      "C:\Program Files\Microsoft Visual Studio\2022\Community\Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\tf.exe"
    )
    $found = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $found) {
        $cmd = Get-Command tf.exe -ErrorAction SilentlyContinue
        if ($cmd) { $found = $cmd.Source }
    }
    if (-not $found) { throw "tf.exe not found. Install Visual Studio Team Explorer / TFVC client tools and add tf.exe to PATH." }
    $found
}
function Invoke-Tf {
    param([string]$TfExe,[string[]]$Arguments,[string]$WorkingDirectory)
    Push-Location $WorkingDirectory
    try {
        & $TfExe @Arguments
        if ($LASTEXITCODE -ne 0) { throw "tf.exe failed ($LASTEXITCODE): $($Arguments -join ' ')" }
    } finally { Pop-Location }
}
