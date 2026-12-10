param(
    [string]$GitHubOwner = "CopilotLabs007",
    [switch]$WhatIf
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "..\scripts\Common.ps1")

function Invoke-GitHubApi {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Endpoint,
        [hashtable]$Fields = @{}
    )

    $arguments = @("api", "--method", $Method, $Endpoint)
    foreach ($key in $Fields.Keys) {
        $arguments += "-f"
        $arguments += "$key=$($Fields[$key])"
    }

    $raw = & gh @arguments
    if ($LASTEXITCODE -ne 0) { throw "GitHub API failed: gh $($arguments -join ' ')" }
    if ($raw) { return ($raw | ConvertFrom-Json) }
}

function Get-IdentityName {
    param($Identity)

    if ($null -eq $Identity) { return $null }
    if ($Identity.PSObject.Properties.Name -contains "displayName") {
        return $Identity.displayName
    }
    return [string]$Identity
}

function Get-ExistingIssueNumbers {
    param([string]$Repository)

    $raw = & gh issue list --repo "$GitHubOwner/$Repository" --state all --limit 1000 --json number,body
    if ($LASTEXITCODE -ne 0) { throw "Could not list GitHub issues for $GitHubOwner/$Repository" }

    $issuesJson = $raw -join "`n"
    $issues = @($issuesJson | ConvertFrom-Json)
    $mapping = @{}
    foreach ($issue in $issues) {
        $body = [string]$issue.body
        if ($body -match '<!-- tfs-work-item-id:(\d+) -->') {
            $workItemId = $Matches[1]
            $issueNumber = [int][string](@($issue.number | Select-Object -First 1))
            if (-not $mapping.ContainsKey($workItemId) -or $issueNumber -lt [int]$mapping[$workItemId]) {
                $mapping[$workItemId] = $issueNumber
            }
        }
    }
    Write-Output -NoEnumerate $mapping
}

function Add-TfsDestinationRepository {
    param([string]$Repository)

    if ($WhatIf) {
        Write-Host "[Dry run] Would ensure repository: $GitHubOwner/$Repository"
        return
    }

    $repoListRaw = & gh repo list $GitHubOwner --limit 1000 --json name
    if ($LASTEXITCODE -ne 0) { throw "Could not list repositories for $GitHubOwner" }

    $repoNames = @($repoListRaw | ConvertFrom-Json | ForEach-Object { $_.name })
    if ($repoNames -contains $Repository) {
        Write-Host "Repository exists: $GitHubOwner/$Repository"
        return
    }

    throw "Destination repository '$GitHubOwner/$Repository' does not exist. Create or provide the correct target before migration."
}

function Add-TfsLabel {
    param([string]$Repository,[string]$Name,[string]$Color)

    & gh label list --repo "$GitHubOwner/$Repository" --search $Name --json name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not query labels for $GitHubOwner/$Repository" }

    $labels = @(& gh label list --repo "$GitHubOwner/$Repository" --limit 100 --json name | ConvertFrom-Json)
    if ($labels.name -contains $Name) { return }

    if (-not $WhatIf) {
        & gh label create $Name --repo "$GitHubOwner/$Repository" --color $Color --force *> $null
        if ($LASTEXITCODE -ne 0) { throw "Could not create label '$Name' in $GitHubOwner/$Repository" }
    }
}

& gh auth status *> $null
if ($LASTEXITCODE -ne 0) { throw "GitHub CLI is not authenticated. Run 'gh auth login' first." }

$projectRepositoryMap = @{
    #"Fabrikam-TFVC" = "tfvc-tailspintoys3"
    "TailSpintoys" = "tfvc-tailspintoys3"
}

$projectsResponse = Invoke-TfsRest -Method GET -Path "_apis/projects?stateFilter=wellFormed&`$top=1000"
$migrationResults = @()

foreach ($project in $projectsResponse.value) {
    if (-not $projectRepositoryMap.ContainsKey($project.name)) {
        Write-Warning "No repository mapping for TFS project '$($project.name)'; skipping."
        continue
    }

    $repository = $projectRepositoryMap[$project.name]
    Add-TfsDestinationRepository -Repository $repository

    if (-not $WhatIf) {
        foreach ($label in @(
            @{ Name="tfs-migration"; Color="1D76DB" },
            @{ Name="tfs:$($project.name)"; Color="5319E7" },
            @{ Name="type:Epic"; Color="7057FF" },
            @{ Name="type:Feature"; Color="0366D6" },
            @{ Name="type:User Story"; Color="FBCA04" },
            @{ Name="type:Task"; Color="0E8A16" },
            @{ Name="type:Bug"; Color="D93F0B" }
        )) {
            Add-TfsLabel -Repository $repository -Name $label.Name -Color $label.Color
        }
    }

    $existingIssues = @{}
    if (-not $WhatIf) {
        $issueListRaw = & gh issue list --repo "$GitHubOwner/$Repository" --state all --limit 1000 --json number,title --jq '.[] | [.number,.title] | @tsv'
        if ($LASTEXITCODE -ne 0) { throw "Could not list GitHub issues for $GitHubOwner/$Repository" }

        foreach ($line in $issueListRaw) {
            $parts = [string]$line -split "`t", 2
            if ($parts.Count -eq 2) {
                $issueNumber = [int]$parts[0]
                $title = $parts[1]
                if ($title -match '^\[[^\]]+ (\d+)\]') {
                    $workItemId = $Matches[1]
                    if (-not $existingIssues.ContainsKey($workItemId) -or $issueNumber -lt [int]$existingIssues[$workItemId]) {
                        $existingIssues[$workItemId] = $issueNumber
                    }
                }
            }
        }
    }
    Write-Host "Existing TFS markers found: $($existingIssues.Count)"
    $escapedName = $project.name.Replace("'", "''")
    $wiqlBody = @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$escapedName' ORDER BY [System.Id]" }
    $queryResult = Invoke-TfsRest -Method POST -Path "_apis/wit/wiql" -Body $wiqlBody -ContentType "application/json"
    $ids = @($queryResult.workItems.id)

    for ($offset = 0; $offset -lt $ids.Count; $offset += 200) {
        $end = [Math]::Min($offset + 199, $ids.Count - 1)
        $batchIds = @($ids[$offset..$end])
        $details = Invoke-TfsRest -Method GET -Path "_apis/wit/workitems?ids=$($batchIds -join ',')"

        foreach ($item in $details.value) {
            $field = $item.fields
            $id = [string]$item.id

            if ($existingIssues.ContainsKey($id)) {
                $migrationResults += [PSCustomObject]@{
                    ProjectName=$project.name; Repository=$repository; TfsId=$item.id
                    GitHubIssue=$existingIssues[$id]; Status="Existing"
                }
                continue
            }

            $title = $field."System.Title"
            $description = $field."System.Description"
            $workItemType = $field."System.WorkItemType"
            $state = $field."System.State"
            $assignedTo = Get-IdentityName $field."System.AssignedTo"
            $areaPath = $field."System.AreaPath"
            $iterationPath = $field."System.IterationPath"
            $tags = $field."System.Tags"

            $bodyLines = @()
            $bodyLines += "## Migrated from TFS"
            $bodyLines += ""
            $bodyLines += "- **TFS work item:** [$id]($CollectionUrl/$([uri]::EscapeDataString($project.name))/_workitems/edit/$id)"
            $bodyLines += "- **Work item type:** $workItemType"
            $bodyLines += "- **State:** $state"
            if ($areaPath) { $bodyLines += "- **Area:** $areaPath" }
            if ($iterationPath) { $bodyLines += "- **Iteration:** $iterationPath" }
            if ($assignedTo) { $bodyLines += "- **TFS assignee:** $assignedTo" }
            if ($tags) { $bodyLines += "- **TFS tags:** $tags" }

            $relations = @($item.relations)
            if ($relations.Count -gt 0) {
                $bodyLines += ""
                $bodyLines += "## TFS relations"
                foreach ($relation in $relations) {
                    if ($relation.url -match '/workItems/(\d+)') {
                        $relatedId = $Matches[1]
                        $bodyLines += "- $($relation.rel): TFS work item $relatedId"
                    }
                }
            }

            $bodyLines += ""
            if ($description) {
                $bodyLines += "## Description"
                $bodyLines += ""
                $bodyLines += $description
                $bodyLines += ""
            }
            $bodyLines += "<!-- tfs-work-item-id:$id -->"

            $body = $bodyLines -join "`n"
            $labels = @("tfs-migration", "tfs:$($project.name)")
            if ($workItemType) { $labels += "type:$workItemType" }

            if ($WhatIf) {
                $migrationResults += [PSCustomObject]@{
                    ProjectName=$project.name; Repository=$repository; TfsId=$item.id
                    GitHubIssue=$null; Status="DryRun"
                }
                continue
            }

            $created = Invoke-GitHubApi -Method POST -Endpoint "repos/$GitHubOwner/$repository/issues" -Fields @{
                title = "[$workItemType $id] $title"
                body = $body
            }

            foreach ($label in $labels) {
                Invoke-GitHubApi -Method POST -Endpoint "repos/$GitHubOwner/$repository/issues/$($created.number)/labels" -Fields @{ "labels[]" = $label } *> $null
            }

            try {
                $updates = Invoke-TfsRest -Method GET -Path "_apis/wit/workitems/$id/updates"
                foreach ($update in @($updates.value)) {
                    $history = $update.fields."System.History"
                    if ($history) {
                        $commentBody = "TFS history (revision $($update.rev)):`n`n$history"
                        Invoke-GitHubApi -Method POST -Endpoint "repos/$GitHubOwner/$repository/issues/$($created.number)/comments" -Fields @{ body = $commentBody } *> $null
                    }
                }
            }
            catch {
                Write-Warning "Could not migrate history comments for TFS work item ${id}: $($_.Exception.Message)"
            }

            if ($state -match '^(Closed|Resolved|Done|Removed|Completed)$') {
                Invoke-GitHubApi -Method PATCH -Endpoint "repos/$GitHubOwner/$repository/issues/$($created.number)" -Fields @{ state = "closed" } *> $null
            }

            $migrationResults += [PSCustomObject]@{
                ProjectName=$project.name; Repository=$repository; TfsId=$item.id
                GitHubIssue=$created.number; Status="Created"
            }

            Write-Host "Created $GitHubOwner/$repository#$($created.number) from TFS $id" -ForegroundColor Green
        }
    }
}

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$csvPath = Join-Path $PSScriptRoot "tfs-workitem-to-github-$timestamp.csv"
$jsonPath = Join-Path $PSScriptRoot "tfs-workitem-to-github-$timestamp.json"

$migrationResults = @($migrationResults)
$migrationResults | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
$migrationResults | ConvertTo-Json -Depth 6 | Set-Content -Path $jsonPath -Encoding UTF8

Write-Host ""
Write-Host "Migration results: $($migrationResults.Count)"
Write-Host "CSV: $csvPath"
Write-Host "JSON: $jsonPath"

$migrationResults | Format-Table -AutoSize
