param(
    [Parameter(Mandatory)][string]$DiscoveryCsv,
    [Parameter(Mandatory)][string]$RepositoryMapCsv,
    [Parameter(Mandatory)][string]$IdentityMapCsv,
    [Parameter(Mandatory)][string]$Organization,
    [switch]$Apply
)

$ErrorActionPreference = "Stop"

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
    if ($LASTEXITCODE -ne 0) { throw "GitHub API request failed: gh $($arguments -join ' ')" }
    if ($raw) { return (($raw -join "`n") | ConvertFrom-Json) }
}

function Get-PermissionRank {
    param([string]$Permission)
    switch ($Permission.Trim().ToLowerInvariant()) {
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
    $slug.Trim('-')
}

foreach ($path in @($DiscoveryCsv, $RepositoryMapCsv, $IdentityMapCsv)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Input file not found: $path" }
}
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw "GitHub CLI 'gh' was not found on PATH." }

$discovery = @(Import-Csv -LiteralPath $DiscoveryCsv)
if ($discovery.Count -eq 0) { throw "Discovery CSV contains no permission rows." }
$repositoryMappings = @{}
foreach ($mapping in @(Import-Csv -LiteralPath $RepositoryMapCsv)) {
    $project = [string]$mapping.'Project Name'
    $repository = [string]$mapping.'Repository Name'
    if (-not $project -or -not $repository) { throw "Repository map requires 'Project Name' and 'Repository Name' columns." }
    $sourceRepository = [string]$mapping.'Source Repository'
    if ($sourceRepository) {
        $repositoryMappings["$($project.ToLowerInvariant())`n$($sourceRepository.ToLowerInvariant())"] = $repository
    } else {
        $repositoryMappings[$project.ToLowerInvariant()] = $repository
    }
}
$identityMappings = @{}
foreach ($mapping in @(Import-Csv -LiteralPath $IdentityMapCsv)) {
    $identity = [string]$mapping.TfsIdentity
    $login = [string]$mapping.GitHubLogin
    if (-not $identity -or -not $login) { throw "Identity map requires 'TfsIdentity' and 'GitHubLogin' columns." }
    $identityMappings[$identity.Trim().ToLowerInvariant()] = $login.Trim()
}

$work = @{}
foreach ($row in $discovery) {
    $teamName = [string]$row.'Team Name'
    $projectName = [string]$row.'Project Name'
    $permission = [string]$row.'Permission level'
    if (-not $teamName -or -not $projectName) { throw "Discovery CSV rows require 'Team Name' and 'Project Name'." }
    $sourceRepo = [string]$row.'Repository Name'
    $repo = $null
    if ($sourceRepo) { $repo = [string]$repositoryMappings["$($projectName.ToLowerInvariant())`n$($sourceRepo.ToLowerInvariant())"] }
    if (-not $repo) { $repo = [string]$repositoryMappings[$projectName.ToLowerInvariant()] }
    if (-not $repo) { $repo = $sourceRepo }
    if (-not $repo) { throw "No GitHub repository mapping found for TFS project '$projectName'." }

    $members = @()
    $memberList = [string]$row.'Team Members'
    if (-not $memberList.Trim()) {
        throw "Discovery row for team '$teamName' in project '$projectName' has no members. Resolve its membership before migration."
    }
    foreach ($member in ($memberList -split ',')) {
        $sourceIdentity = $member.Trim()
        if (-not $sourceIdentity) { continue }
        $mapKey = $sourceIdentity.ToLowerInvariant()
        if (-not $identityMappings.ContainsKey($mapKey)) {
            throw "No GitHub login mapping for TFS identity '$sourceIdentity'. Add it to $IdentityMapCsv."
        }
        $members += $identityMappings[$mapKey]
    }

    $rank = Get-PermissionRank -Permission $permission
    $key = "$teamName`n$repo"
    if (-not $work.ContainsKey($key)) {
        $work[$key] = [PSCustomObject]@{
            TeamName = $teamName
            Repository = $repo
            Rank = $rank
            GitHubPermission = $null
            Members = @()
        }
    }
    if ($rank -gt $work[$key].Rank) { $work[$key].Rank = $rank }
    $work[$key].Members += $members
}

$groups = @{}
foreach ($item in $work.Values) {
    if (-not $groups.ContainsKey($item.TeamName)) {
        $groups[$item.TeamName] = [PSCustomObject]@{ TeamName = $item.TeamName; Members = @(); SlugCandidate = (Get-TeamSlugCandidate $item.TeamName) }
    }
    $groups[$item.TeamName].Members += $item.Members
}
$slugCollisions = @($groups.Values | Group-Object SlugCandidate | Where-Object { $_.Count -gt 1 })
if ($slugCollisions.Count -gt 0) {
    throw "Team names produce duplicate GitHub slugs: $(($slugCollisions | ForEach-Object { $_.Name }) -join ', '). Rename the team names in the discovery CSV."
}

foreach ($group in $groups.Values) {
    $group.Members = @($group.Members | Sort-Object -Unique)
}
$plans = @($work.Values | Sort-Object TeamName,Repository)
foreach ($item in $plans) {
    $item.Members = @($item.Members | Sort-Object -Unique)
    $item.GitHubPermission = Get-GitHubPermission -Rank $item.Rank
}

if (-not $Apply) {
    Write-Host "DRY RUN - no GitHub API calls that change state will be made. Re-run with -Apply to execute."
    $plans | Select-Object TeamName,Repository,GitHubPermission,@{Name="Members";Expression={ $_.Members -join ", " }} | Format-Table -AutoSize
    return
}

& gh auth status *> $null
if ($LASTEXITCODE -ne 0) { throw "GitHub CLI is not authenticated. Run 'gh auth login' first." }

if ($plans.Count -eq 0) { throw "No GitHub permission assignments were prepared from the discovery CSV." }
$null = Invoke-GitHubApi -Method GET -Endpoint "orgs/$Organization/teams?per_page=100"
foreach ($item in $plans | Select-Object -ExpandProperty Repository -Unique) {
    $null = Invoke-GitHubApi -Method GET -Endpoint "repos/$Organization/$item"
}

$existingTeamsResponse = & gh api --paginate --slurp "orgs/$Organization/teams?per_page=100"
if ($LASTEXITCODE -ne 0) { throw "Could not list teams in GitHub organization '$Organization'." }
$existingTeamPages = (($existingTeamsResponse -join "`n") | ConvertFrom-Json)
$existingTeams = @()
foreach ($page in $existingTeamPages) { $existingTeams += @($page) }
$teamSlugs = @{}
foreach ($team in $existingTeams) { $teamSlugs[[string]$team.name] = [string]$team.slug }

foreach ($group in $groups.Values) {
    if (-not $teamSlugs.ContainsKey($group.TeamName)) {
        Write-Host "Creating GitHub team '$($group.TeamName)'"
        $createdTeam = Invoke-GitHubApi -Method POST -Endpoint "orgs/$Organization/teams" -Fields @{
            name = $group.TeamName
            privacy = "closed"
        }
        $teamSlugs[$group.TeamName] = [string]$createdTeam.slug
    } else {
        Write-Host "Using existing GitHub team '$($group.TeamName)'"
    }

    $slug = $teamSlugs[$group.TeamName]
    foreach ($login in $group.Members) {
        Write-Host "Adding $login to team '$($group.TeamName)'"
        $null = Invoke-GitHubApi -Method PUT -Endpoint "orgs/$Organization/teams/$slug/memberships/$login" -Fields @{ role = "member" }
    }
}

foreach ($item in $plans) {
    $slug = $teamSlugs[$item.TeamName]
    Write-Host "Granting '$($item.GitHubPermission)' to '$($item.TeamName)' on '$Organization/$($item.Repository)'"
    $null = Invoke-GitHubApi -Method PUT -Endpoint "orgs/$Organization/teams/$slug/repos/$Organization/$($item.Repository)" -Fields @{
        permission = $item.GitHubPermission
    }
}

Write-Host "GitHub permission migration completed. TFS was only read by the inventory scripts; no ADO operations are included."
