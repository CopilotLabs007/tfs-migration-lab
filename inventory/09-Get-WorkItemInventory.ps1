$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "..\scripts\Common.ps1")

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$csvPath = Join-Path $PSScriptRoot "tfs-workitem-inventory-$timestamp.csv"
$jsonPath = Join-Path $PSScriptRoot "tfs-workitem-inventory-$timestamp.json"

function Get-IdentityName {
    param($Identity)

    if ($null -eq $Identity) { return $null }
    if ($Identity.PSObject.Properties.Name -contains "displayName") {
        return $Identity.displayName
    }
    return [string]$Identity
}

$projectsResponse = Invoke-TfsRest -Method GET -Path "_apis/projects?stateFilter=wellFormed&`$top=1000"

$workItemInventory = foreach ($project in $projectsResponse.value) {
    Write-Host "Querying work items: $($project.name)"

    $escapedName = $project.name.Replace("'", "''")
    $wiqlBody = @{
        query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '$escapedName' ORDER BY [System.Id]"
    }

    try {
        $queryResult = Invoke-TfsRest -Method POST -Path "_apis/wit/wiql" -Body $wiqlBody -ContentType "application/json"
        $ids = @($queryResult.workItems.id)
    }
    catch {
        Write-Warning "Could not query work items for project '$($project.name)': $($_.Exception.Message)"
        $ids = @()
    }

    for ($offset = 0; $offset -lt $ids.Count; $offset += 200) {
        $end = [Math]::Min($offset + 199, $ids.Count - 1)
        $batchIds = @($ids[$offset..$end])

        try {
            $details = Invoke-TfsRest -Method GET -Path "_apis/wit/workitems?ids=$($batchIds -join ',')"

            foreach ($item in $details.value) {
                $field = $item.fields

                [PSCustomObject]@{
                    ProjectId             = $project.id
                    ProjectName           = $project.name
                    WorkItemId            = $item.id
                    WorkItemType          = $field."System.WorkItemType"
                    Title                 = $field."System.Title"
                    State                 = $field."System.State"
                    StoryPoints           = $field."Microsoft.VSTS.Scheduling.StoryPoints"
                    AssignedTo            = Get-IdentityName $field."System.AssignedTo"
                    AreaPath              = $field."System.AreaPath"
                    IterationPath         = $field."System.IterationPath"
                    Tags                  = $field."System.Tags"
                    CreatedBy             = Get-IdentityName $field."System.CreatedBy"
                    CreatedDate           = $field."System.CreatedDate"
                    ChangedBy             = Get-IdentityName $field."System.ChangedBy"
                    ChangedDate           = $field."System.ChangedDate"
                    RelationCount         = @($item.relations).Count
                    WorkItemUrl           = "$CollectionUrl/$([uri]::EscapeDataString($project.name))/_workitems/edit/$($item.id)"
                }
            }
        }
        catch {
            Write-Warning "Could not retrieve work-item details for project '$($project.name)': $($_.Exception.Message)"
        }
    }
}

$workItemInventory = @($workItemInventory)

$workItemInventory | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
$workItemInventory | ConvertTo-Json -Depth 8 | Set-Content -Path $jsonPath -Encoding UTF8

Write-Host ""
Write-Host "Work items found: $($workItemInventory.Count)"
Write-Host "CSV: $csvPath"
Write-Host "JSON: $jsonPath"

$workItemInventory |
    Select-Object ProjectName, WorkItemId, WorkItemType, Title, State, StoryPoints, AssignedTo, AreaPath, IterationPath |
    Format-Table -AutoSize
