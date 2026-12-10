$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "..\scripts\Common.ps1")

function Get-PagedArray {
    param([string]$Path)

    $result = Invoke-TfsRest -Method GET -Path $Path
    if ($null -eq $result) { return @() }
    if ($null -ne $result.value) { return @($result.value) }
    return @($result)
}

function Get-ProjectUsers {
    param([object]$Project)

    $teams = @(Get-PagedArray -Path "_apis/projects/$($Project.id)/teams?`$top=1000")
    $users = foreach ($team in $teams) {
        try {
            $members = @(Get-PagedArray -Path "_apis/projects/$($Project.id)/teams/$($team.id)/members?`$top=1000")
            foreach ($member in $members) {
                $identity = $member.identity
                if ($identity) {
                    [PSCustomObject]@{
                        Id = $identity.id
                        DisplayName = $identity.displayName
                        UniqueName = $identity.uniqueName
                    }
                }
            }
        }
        catch {
            Write-Warning "Could not read members for team '$($team.name)' in project '$($Project.name)': $($_.Exception.Message)"
        }
    }

    $uniqueUsers = @($users | Sort-Object -Property Id,DisplayName -Unique)
    [PSCustomObject]@{
        Teams = $teams
        Users = $uniqueUsers
    }
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$projectsResponse = Invoke-TfsRest -Method GET -Path "_apis/projects?stateFilter=wellFormed&`$top=1000"
$projects = @($projectsResponse.value)

$inventory = foreach ($project in $projects) {
    Write-Host "Inventorying project: $($project.name)"

    $projectDetails = Invoke-TfsRest -Method GET -Path "_apis/projects/$($project.id)?includeCapabilities=true"
    $projectUsers = Get-ProjectUsers -Project $project

    $gitRepositories = @()
    $gitFileCount = 0
    $gitSizeBytes = 0
    $gitNames = @()

    try {
        $gitRepositories = @(Get-PagedArray -Path "_apis/git/repositories?projectId=$($project.id)&`$top=1000")
        foreach ($repository in $gitRepositories) {
            $gitNames += $repository.name
            try {
                $gitItems = @(Get-PagedArray -Path "_apis/git/repositories/$($repository.id)/items?recursionLevel=Full")
                $gitFiles = @($gitItems | Where-Object { $_.gitObjectType -eq "blob" })
                $gitFileCount += $gitFiles.Count
                foreach ($item in $gitFiles) {
                    $size = 0
                    if ($null -ne $item.size) { $size = [long]$item.size }
                    elseif ($null -ne $item.contentMetadata.size) { $size = [long]$item.contentMetadata.size }
                    $gitSizeBytes += $size
                }
            }
            catch {
                Write-Warning "Could not enumerate Git files for '$($repository.name)' in project '$($project.name)': $($_.Exception.Message)"
            }
        }
    }
    catch {
        Write-Warning "Could not enumerate Git repositories for project '$($project.name)': $($_.Exception.Message)"
    }

    $tfvcFileCount = 0
    $tfvcSizeBytes = 0
    try {
        $tfvcPath = "_apis/tfvc/items?scopePath=" + '$/' + [uri]::EscapeDataString($project.name) + "&recursionLevel=Full&includeContentMetadata=true"
        $tfvcItems = @(Get-PagedArray -Path $tfvcPath)
        $tfvcFiles = @($tfvcItems | Where-Object { $_.isFolder -ne $true })
        $tfvcFileCount = $tfvcFiles.Count
        foreach ($item in $tfvcFiles) {
            $size = 0
            if ($null -ne $item.size) { $size = [long]$item.size }
            elseif ($null -ne $item.contentMetadata -and $null -ne $item.contentMetadata.size) { $size = [long]$item.contentMetadata.size }
            $tfvcSizeBytes += $size
        }
    }
    catch {
        Write-Warning "Could not enumerate TFVC files for project '$($project.name)': $($_.Exception.Message)"
    }

    $workItemCount = 0
    try {
        $escapedName = $project.name.Replace("'", "''")
        $wiqlBody = @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$escapedName'" }
        $workItems = Invoke-TfsRest -Method POST -Path "_apis/wit/wiql?`$timePrecision=true" -Body $wiqlBody -ContentType "application/json"
        $workItemCount = @($workItems.workItems).Count
    }
    catch {
        Write-Warning "Could not count work items for project '$($project.name)': $($_.Exception.Message)"
    }

    $buildDefinitionCount = 0
    try {
        $buildDefinitions = Invoke-TfsRest -Method GET -Path "_apis/build/definitions?`$top=1000"
        $projectBuildDefinitions = @($buildDefinitions.value | Where-Object {
            $_.project.id -eq $project.id -or $_.project.name -eq $project.name
        })
        $buildDefinitionCount = $projectBuildDefinitions.Count
    }
    catch {
        Write-Warning "Could not count build definitions for project '$($project.name)': $($_.Exception.Message)"
    }

    $sourceControlType = $null
    if ($projectDetails.capabilities -and $projectDetails.capabilities.versioncontrol) {
        $sourceControlType = $projectDetails.capabilities.versioncontrol.sourceControlType
    }

    [PSCustomObject]@{
        ProjectId = $project.id
        ProjectName = $project.name
        ProjectState = $project.state
        Description = $projectDetails.description
        SourceControl = $sourceControlType
        TeamCount = @($projectUsers.Teams).Count
        Teams = (@($projectUsers.Teams.name) -join "; ")
        UniqueUserCount = @($projectUsers.Users).Count
        Users = (@($projectUsers.Users | ForEach-Object { if ($_.DisplayName) { $_.DisplayName } elseif ($_.UniqueName) { $_.UniqueName } else { $_.Id } }) -join "; ")
        GitRepositoryCount = @($gitRepositories).Count
        GitRepositories = (@($gitNames) -join "; ")
        GitFileCount = $gitFileCount
        GitSizeBytes = $gitSizeBytes
        GitSizeMB = [math]::Round($gitSizeBytes / 1MB, 2)
        TFVCFileCount = $tfvcFileCount
        TFVCSizeBytes = $tfvcSizeBytes
        TFVCSizeMB = [math]::Round($tfvcSizeBytes / 1MB, 2)
        TotalFileCount = $gitFileCount + $tfvcFileCount
        TotalKnownFileSizeBytes = $gitSizeBytes + $tfvcSizeBytes
        TotalKnownFileSizeMB = [math]::Round(($gitSizeBytes + $tfvcSizeBytes) / 1MB, 2)
        WorkItemCount = $workItemCount
        BuildDefinitionCount = $buildDefinitionCount
        ProjectUrl = $project.url
    }
}

$inventory = @($inventory)
$csvPath = Join-Path $PSScriptRoot "tfs-collection-inventory-$timestamp.csv"
$jsonPath = Join-Path $PSScriptRoot "tfs-collection-inventory-$timestamp.json"

$inventory | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
$inventory | ConvertTo-Json -Depth 6 | Set-Content -Path $jsonPath -Encoding UTF8

Write-Host ""
Write-Host "Project count: $($inventory.Count)"
Write-Host "CSV: $csvPath"
Write-Host "JSON: $jsonPath"

$inventory | Format-Table -AutoSize
