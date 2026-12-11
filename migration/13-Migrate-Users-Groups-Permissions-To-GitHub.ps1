param(
    [string]$DiscoveryCsv,
    [string]$UserCsv,
    [string]$GroupCsv,
    [string]$RepositoryMapCsv,
    [string]$IdentityMapCsv,
    [string]$TeamMapCsv,
    [Parameter(Mandatory)][string]$Organization,
    [switch]$DiscoverFirst,
    [switch]$Apply,
    [string]$OutputDir
)

$ErrorActionPreference = "Stop"
if (-not $OutputDir) {
    $OutputDir = Join-Path $PSScriptRoot "mappings"
}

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
    if ($LASTEXITCODE -ne 0) {
        throw "GitHub API request failed: gh $($arguments -join ' ')"
    }
    if ($raw) { return (($raw -join "`n") | ConvertFrom-Json) }
}

function Get-OptionValues {
    param([string]$CsvPath)
    if (-not $CsvPath) { return @() }
    $resolved = Resolve-Path -LiteralPath $CsvPath -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
        throw "Input file not found: $CsvPath"
    }
    return @(Import-Csv -LiteralPath $resolved)
}

function Get-PermissionRank {
    param([string]$Permission)
    switch ([string]$Permission.Trim().ToLowerInvariant()) {
        "read" { return 1 }
        "write" { return 2 }
        "admin" { return 3 }
        default { throw "Unsupported permission '$Permission'. Expected Read, Write, or Admin." }
    }
}

function Get-GitHubPermission {
    param([int]$Rank)
    switch ($Rank) {
        1 { return "pull" }
        2 { return "push" }
        3 { return "admin" }
        default { throw "Invalid permission rank: $Rank" }
    }
}

function Get-TeamSlugCandidate {
    param([string]$Name)
    $slug = $Name.ToLowerInvariant() -replace '[^a-z0-9-]+', '-' -replace '-+', '-'
    return $slug.Trim('-')
}

function Get-IdentityAliasKeys {
    param([object]$Identity)

    $aliases = @()
    foreach ($property in @("TfsIdentity", "Identity Name", "IdentityName", "Identity Unique Name", "IdentityUniqueName", "UniqueName", "UserName", "SourceIdentity", "Member")) {
        $value = [string]$Identity.$property
        if ($value) {
            $aliases += $value.Trim().ToLowerInvariant()
            $aliases += ($value -replace '^.*\\', '').Trim().ToLowerInvariant()
        }
    }
    return @($aliases | Sort-Object -Unique)
}

function Get-LatestInventoryCsv {
    param([string]$Prefix)
    $inventoryFiles = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot "..\inventory") -Filter "$Prefix-*.csv" -File |
        Sort-Object LastWriteTime -Descending)
    if ($inventoryFiles.Count -eq 0) { return $null }
    return $inventoryFiles[0].FullName
}

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw "GitHub CLI 'gh' was not found on PATH."
}

if ($DiscoverFirst -or -not $DiscoveryCsv -or -not $UserCsv -or -not $GroupCsv) {
    Write-Host "Running TFS permission, user, and team inventory..."
    $inventoryScript = Join-Path $PSScriptRoot "..\inventory\11-Get-GitPermissionInventory.ps1"
    if (-not (Test-Path -LiteralPath $inventoryScript -PathType Leaf)) {
        throw "Inventory script not found: $inventoryScript"
    }
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $inventoryScript
    if ($LASTEXITCODE -ne 0) { throw "TFS inventory failed." }

    if (-not $DiscoveryCsv) { $DiscoveryCsv = Get-LatestInventoryCsv "tfs-git-permission-inventory" }
    if (-not $UserCsv) { $UserCsv = Get-LatestInventoryCsv "tfs-user-inventory" }
    if (-not $GroupCsv) { $GroupCsv = Get-LatestInventoryCsv "tfs-group-inventory" }
}

foreach ($path in @($DiscoveryCsv, $UserCsv, $GroupCsv, $RepositoryMapCsv, $IdentityMapCsv)) {
    if (-not $path) { throw "A required input path is missing. Supply DiscoveryCsv, UserCsv, GroupCsv, RepositoryMapCsv, and IdentityMapCsv." }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Input file not found: $path" }
}

$discovery = @(Get-OptionValues $DiscoveryCsv)
$userRows = @(Get-OptionValues $UserCsv)
$groupRows = @(Get-OptionValues $GroupCsv)
$repositoryMappings = @(Get-OptionValues $RepositoryMapCsv)
$identityMappings = @(Get-OptionValues $IdentityMapCsv)
$teamMappings = @(Get-OptionValues $TeamMapCsv)

if ($discovery.Count -eq 0) { throw "Discovery CSV contains no permission rows." }

$repositoryMap = @{}
foreach ($mapping in $repositoryMappings) {
    $project = [string]$mapping.'Project Name'
    $repository = [string]$mapping.'Repository Name'
    if (-not $project -or -not $repository) {
        throw "Repository map requires 'Project Name' and 'Repository Name' columns."
    }
    $sourceRepository = [string]$mapping.'Source Repository'
    if ($sourceRepository) {
        $repositoryMap["$($project.Trim().ToLowerInvariant())`n$($sourceRepository.Trim().ToLowerInvariant())"] = $repository.Trim()
    } else {
        $repositoryMap[$project.Trim().ToLowerInvariant()] = $repository.Trim()
    }
}

$identityMap = @{}
foreach ($mapping in $identityMappings) {
    $identity = [string]($mapping.TfsIdentity)
    $login = [string]($mapping.GitHubLogin)
    if (-not $identity -or -not $login) {
        throw "Identity map requires 'TfsIdentity' and 'GitHubLogin' columns."
    }
    $identityMap[$identity.Trim().ToLowerInvariant()] = $login.Trim()
}

$teamMap = @{}
foreach ($mapping in $teamMappings) {
    $sourceTeam = [string]($mapping.TfsTeam)
    $githubTeam = [string]($mapping.GitHubTeam)
    if (-not $sourceTeam -or -not $githubTeam) {
        throw "Team map requires 'TfsTeam' and 'GitHubTeam' columns."
    }
    $teamMap[$sourceTeam.Trim().ToLowerInvariant()] = $githubTeam.Trim()
}

function Get-GitHubTeamName {
    param([string]$SourceTeam)
    $mapped = $teamMap[$SourceTeam.Trim().ToLowerInvariant()]
    if ($mapped) { return $mapped }
    return $SourceTeam
}

function Get-GitHubLogin {
    param([object]$SourceIdentity)

    $aliases = @()
    if ($SourceIdentity -is [string]) {
        $aliases = @($SourceIdentity, ($SourceIdentity -replace '^.*\\', ''))
    } else {
        $aliases = @(Get-IdentityAliasKeys $SourceIdentity)
    }

    foreach ($alias in $aliases) {
        $key = ([string]$alias).Trim().ToLowerInvariant()
        if ($key -and $identityMap.ContainsKey($key)) { return $identityMap[$key] }
    }
    return $null
}

$teams = @{}
$permissions = @{}
$directUsers = @{}

foreach ($row in $groupRows) {
    $sourceTeam = [string]$row.GroupName
    $githubTeam = Get-GitHubTeamName $sourceTeam
    if (-not $githubTeam) { continue }

    if (-not $teams.ContainsKey($githubTeam.ToLowerInvariant())) {
        $teams[$githubTeam.ToLowerInvariant()] = [PSCustomObject]@{
            SourceTeam = $sourceTeam
            GitHubTeam = $githubTeam
            Members = @()
        }
    }

    foreach ($member in ([string]$row.Members -split ',')) {
        $member = $member.Trim()
        if (-not $member) { continue }
        $login = Get-GitHubLogin ([object]$member)
        if ($login) { $teams[$githubTeam.ToLowerInvariant()].Members += $login }
    }
}

foreach ($row in $discovery) {
    $sourceTeam = [string]$row.'Source Group'
    if (-not $sourceTeam) { $sourceTeam = [string]$row.'Team Name' }
    $projectName = [string]$row.'Project Name'
    $sourceRepository = [string]$row.'Repository Name'
    $permissionLevel = [string]$row.'Permission level'
    $identityType = [string]$row.'Identity Type'

    if (-not $projectName) {
        throw "Discovery rows require 'Project Name'."
    }

    $repository = $repositoryMap["$($projectName.Trim().ToLowerInvariant())`n$($sourceRepository.Trim().ToLowerInvariant())"]
    if (-not $repository) { $repository = $repositoryMap[$projectName.Trim().ToLowerInvariant()] }
    if (-not $repository) { $repository = $sourceRepository }
    if (-not $repository) { throw "No GitHub repository mapping found for '$projectName/$sourceRepository'." }

    $rank = Get-PermissionRank $permissionLevel

    if ($identityType -eq "User") {
        $directMember = [string]$row.'Identity Name'
        if (-not $directMember) { $directMember = [string]$row.'Team Members' }
        $login = Get-GitHubLogin ([object]$directMember)
        if (-not $login) {
            throw "No GitHub login mapping for TFS user '$directMember'. Add it to $IdentityMapCsv."
        }
        $directKey = "$($login.ToLowerInvariant())`n$($repository.ToLowerInvariant())"
        if (-not $directUsers.ContainsKey($directKey)) {
            $directUsers[$directKey] = [PSCustomObject]@{
                GitHubLogin = $login
                Repository = $repository
                Rank = $rank
            }
        } elseif ($rank -gt $directUsers[$directKey].Rank) {
            $directUsers[$directKey].Rank = $rank
        }
        continue
    }

    $githubTeam = Get-GitHubTeamName $sourceTeam
    if (-not $teams.ContainsKey($githubTeam.ToLowerInvariant())) {
        $teams[$githubTeam.ToLowerInvariant()] = [PSCustomObject]@{
            SourceTeam = $sourceTeam
            GitHubTeam = $githubTeam
            Members = @()
        }
    }

    foreach ($member in ([string]$row.'Team Members' -split ',')) {
        $member = $member.Trim()
        if (-not $member) { continue }
        $login = Get-GitHubLogin ([object]$member)
        if ($login) { $teams[$githubTeam.ToLowerInvariant()].Members += $login }
    }

    $permissionKey = "$($githubTeam.ToLowerInvariant())`n$($repository.ToLowerInvariant())"
    if (-not $permissions.ContainsKey($permissionKey)) {
        $permissions[$permissionKey] = [PSCustomObject]@{
            GitHubTeam = $githubTeam
            Repository = $repository
            Rank = $rank
        }
    } elseif ($rank -gt $permissions[$permissionKey].Rank) {
        $permissions[$permissionKey].Rank = $rank
    }
}

foreach ($row in $userRows) {
    $login = Get-GitHubLogin $row
    if (-not $login) { continue }

    foreach ($teamName in ([string]$row.TeamNames -split ';')) {
        $teamName = $teamName.Trim()
        if (-not $teamName) { continue }
        $githubTeam = Get-GitHubTeamName $teamName
        if (-not $teams.ContainsKey($githubTeam.ToLowerInvariant())) {
            $teams[$githubTeam.ToLowerInvariant()] = [PSCustomObject]@{
                SourceTeam = $teamName
                GitHubTeam = $githubTeam
                Members = @()
            }
        }
        $teams[$githubTeam.ToLowerInvariant()].Members += $login
    }
}

foreach ($team in $teams.Values) {
    $team.Members = @($team.Members | Sort-Object -Unique)
}

$slugCollisions = @($teams.Values | Group-Object { Get-TeamSlugCandidate $_.GitHubTeam } | Where-Object { $_.Count -gt 1 })
if ($slugCollisions.Count -gt 0) {
    throw "GitHub team names produce duplicate slugs: $(($slugCollisions | ForEach-Object { $_.Name }) -join ', ')."
}

$permissionPlans = @(
    foreach ($item in $permissions.Values) {
        [PSCustomObject]@{
            GitHubTeam = $item.GitHubTeam
            Repository = $item.Repository
            GitHubPermission = Get-GitHubPermission $item.Rank
        }
    }
) | Sort-Object GitHubTeam,Repository

$directUserPlans = @(
    foreach ($item in $directUsers.Values) {
        [PSCustomObject]@{
            GitHubLogin = $item.GitHubLogin
            Repository = $item.Repository
            GitHubPermission = Get-GitHubPermission $item.Rank
        }
    }
) | Sort-Object GitHubLogin,Repository

$teamPlans = @(
    foreach ($team in $teams.Values) {
        [PSCustomObject]@{
            SourceTeam = $team.SourceTeam
            GitHubTeam = $team.GitHubTeam
            GitHubSlug = Get-TeamSlugCandidate $team.GitHubTeam
            Members = ($team.Members -join ";")
        }
    }
) | Sort-Object GitHubTeam

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$planCsv = Join-Path $OutputDir "github-migration-plan-$timestamp.csv"
$planJson = Join-Path $OutputDir "github-migration-plan-$timestamp.json"

$planRows = foreach ($directUser in $directUserPlans) {
    [PSCustomObject]@{
        Action = "AddDirectRepositoryCollaborator"
        SourceTeam = ""
        GitHubTeam = ""
        Repository = $directUser.Repository
        GitHubPermission = $directUser.GitHubPermission
        Members = $directUser.GitHubLogin
    }
}
$planRows += foreach ($team in $teamPlans) {
    $teamPermissions = @($permissionPlans | Where-Object GitHubTeam -eq $team.GitHubTeam)
    if ($teamPermissions.Count -eq 0) {
        [PSCustomObject]@{
            Action = "CreateTeamAndAddMembers"
            SourceTeam = $team.SourceTeam
            GitHubTeam = $team.GitHubTeam
            Repository = ""
            GitHubPermission = ""
            Members = $team.Members
        }
    } else {
        foreach ($permission in $teamPermissions) {
            [PSCustomObject]@{
                Action = "CreateTeamAddMembersAndGrantPermission"
                SourceTeam = $team.SourceTeam
                GitHubTeam = $team.GitHubTeam
                Repository = $permission.Repository
                GitHubPermission = $permission.GitHubPermission
                Members = $team.Members
            }
        }
    }
}
$planRows = @($planRows)
$planRows | Export-Csv -LiteralPath $planCsv -NoTypeInformation -Encoding UTF8
$planRows | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $planJson -Encoding UTF8

Write-Host "GitHub migration plan: $planCsv"
$mappedUserCount = @((@($teamPlans.Members | ForEach-Object { $_ -split ';' }) + @($directUserPlans.GitHubLogin)) | Where-Object { $_ } | Sort-Object -Unique).Count
Write-Host "Teams: $($teamPlans.Count); direct users: $($directUserPlans.Count); team repository assignments: $($permissionPlans.Count); mapped users: $mappedUserCount"
$planRows | Format-Table Action,SourceTeam,GitHubTeam,Repository,GitHubPermission,Members -AutoSize

if (-not $Apply) {
    Write-Host "DRY RUN - no GitHub changes were made. Re-run with -Apply to execute."
    return
}

& gh auth status *> $null
if ($LASTEXITCODE -ne 0) { throw "GitHub CLI is not authenticated. Run 'gh auth login' first." }

foreach ($repository in @($permissionPlans.Repository | Sort-Object -Unique)) {
    $null = Invoke-GitHubApi -Method GET -Endpoint "repos/$Organization/$repository"
}

$existingTeamsResponse = & gh api --paginate --slurp "orgs/$Organization/teams?per_page=100"
if ($LASTEXITCODE -ne 0) { throw "Could not list teams in GitHub organization '$Organization'." }
$existingTeams = @()
foreach ($pageJson in (($existingTeamsResponse -join "`n") | ConvertFrom-Json)) {
    $existingTeams += @($pageJson)
}

$teamSlugs = @{}
foreach ($team in $existingTeams) {
    $teamSlugs[[string]$team.name] = [string]$team.slug
}

foreach ($team in $teamPlans) {
    $slug = $teamSlugs[$team.GitHubTeam]
    if (-not $slug) {
        Write-Host "Creating GitHub team '$($team.GitHubTeam)'"
        $created = Invoke-GitHubApi -Method POST -Endpoint "orgs/$Organization/teams" -Fields @{
            name = $team.GitHubTeam
            privacy = "closed"
        }
        $slug = [string]$created.slug
        $teamSlugs[$team.GitHubTeam] = $slug
    } else {
        Write-Host "Using existing GitHub team '$($team.GitHubTeam)'"
    }

    foreach ($login in @($team.Members -split ';' | Where-Object { $_ })) {
        Write-Host "Adding $login to team '$($team.GitHubTeam)'"
        $null = Invoke-GitHubApi -Method PUT -Endpoint "orgs/$Organization/teams/$slug/memberships/$login" -Fields @{ role = "member" }
    }
}

foreach ($directUser in $directUserPlans) {
    Write-Host "Adding direct collaborator '$($directUser.GitHubLogin)' to '$Organization/$($directUser.Repository)' with '$($directUser.GitHubPermission)'"
    $null = Invoke-GitHubApi -Method PUT -Endpoint "repos/$Organization/$($directUser.Repository)/collaborators/$($directUser.GitHubLogin)" -Fields @{ permission = $directUser.GitHubPermission }
}

foreach ($permission in $permissionPlans) {
    $slug = $teamSlugs[$permission.GitHubTeam]
    if (-not $slug) { throw "GitHub slug was not resolved for team '$($permission.GitHubTeam)'." }
    Write-Host "Granting '$($permission.GitHubPermission)' to '$($permission.GitHubTeam)' on '$Organization/$($permission.Repository)'"
    $null = Invoke-GitHubApi -Method PUT -Endpoint "orgs/$Organization/teams/$slug/repos/$Organization/$($permission.Repository)" -Fields @{ permission = $permission.GitHubPermission }
}

$resultCsv = Join-Path $OutputDir "github-migration-result-$timestamp.csv"
$planRows | Add-Member -NotePropertyName Status -NotePropertyValue "Applied" -PassThru |
    Export-Csv -LiteralPath $resultCsv -NoTypeInformation -Encoding UTF8

Write-Host "GitHub migration completed."
Write-Host "Result CSV: $resultCsv"
