param(
    [string]$ProjectName
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "..\scripts\Common.ps1")

function Get-IdentityByDescriptor {
    param([Parameter(Mandatory)][string]$Descriptor)

    $escaped = [uri]::EscapeDataString($Descriptor)
    $response = Invoke-TfsRest -Method GET -Path "_apis/identities?descriptors=$escaped&queryMembership=Expanded"
    if ($response.value) { return $response.value | Select-Object -First 1 }
    if ($response -is [array]) { return $response | Select-Object -First 1 }
    return $response
}

function Get-MemberNames {
    param($Identity)

    $names = @()
    foreach ($member in @($Identity.members)) {
        if ($member -is [string]) {
            try {
                $resolvedMember = Get-IdentityByDescriptor -Descriptor $member
                $resolvedName = Get-IdentityName -Identity $resolvedMember
                $names += $(if ($resolvedName) { $resolvedName } else { $member })
            } catch {
                $names += $member
            }
        } elseif ($member.providerDisplayName) {
            $names += [string]$member.providerDisplayName
        } elseif ($member.displayName) {
            $names += [string]$member.displayName
        } elseif ($member.uniqueName) {
            $names += [string]$member.uniqueName
        } elseif ($member.descriptor) {
            $names += [string]$member.descriptor
        }
    }

    if ($Identity.isContainer -ne $true -and $names.Count -eq 0) {
        if ($Identity.displayName) { $names += [string]$Identity.displayName }
        elseif ($Identity.uniqueName) { $names += [string]$Identity.uniqueName }
    }

    @($names | Where-Object { $_ } | Sort-Object -Unique)
}

function Get-IdentityName {
    param($Identity)

    if (-not $Identity) { return $null }
    if ($Identity.displayName) { return [string]$Identity.displayName }
    if ($Identity.providerDisplayName) { return [string]$Identity.providerDisplayName }

    $account = $Identity.properties.Account.'$value'
    $domain = $Identity.properties.Domain.'$value'
    if ($account -and $domain) { return "$domain\$account" }
    if ($account) { return [string]$account }
    if ($Identity.uniqueName) { return [string]$Identity.uniqueName }
    return $null
}

function Get-IdentityType {
    param($Identity)

    if (-not $Identity) { return "Unknown" }
    $schemaClass = [string]$Identity.properties.SchemaClassName.'$value'
    if ($Identity.isContainer -eq $true -or $schemaClass -match '(?i)Group|Team|Container') { return "Group" }
    if ($schemaClass -match '(?i)User') { return "User" }
    if ($Identity.providerDisplayName -or $Identity.uniqueName) { return "User" }
    return "Unknown"
}

function Get-PermissionLevel {
    param([long]$AllowMask, [long]$DenyMask, [object[]]$Actions)

    $effectiveMask = $AllowMask -band (-bnot $DenyMask)
    $allowed = @()
    $level = "None"
    foreach ($action in $Actions) {
        $bit = [long]$action.bit
        if ($bit -gt 0 -and (($effectiveMask -band $bit) -ne 0)) {
            $allowed += [string]$action.name
            if ($action.name -match '(?i)ManagePermissions|ManageBranch') {
                $level = "Admin"
            } elseif ($level -ne "Admin" -and $action.name -match '(?i)GenericContribute|Contribute|Checkin|CreateBranch|ManageNote|Tag|Label') {
                $level = "Write"
            } elseif ($level -eq "None" -and $action.name -match '(?i)GenericRead|Read') {
                $level = "Read"
            }
        }
    }
    [PSCustomObject]@{ Level = $level; Actions = @($allowed | Sort-Object -Unique) }
}

$projectsResponse = Invoke-TfsRest -Method GET -Path "_apis/projects?stateFilter=wellFormed&`$top=1000"
$projects = @($projectsResponse.value)
if ($ProjectName) { $projects = @($projects | Where-Object { $_.name -eq $ProjectName }) }
if ($ProjectName -and $projects.Count -eq 0) { throw "TFS project not found: $ProjectName" }

$gitNamespaceId = "2e9eb7ed-3c0a-47d4-87c1-0ffdd275fd87"
$namespace = $null
foreach ($namespacePath in @(
    "_apis/securitynamespaces",
    "_apis/security/securitynamespaces",
    "_apis/securitynamespaces/$gitNamespaceId"
)) {
    try {
        $namespaceResponse = Invoke-TfsRest -Method GET -Path $namespacePath
        $candidates = @($namespaceResponse.value)
        if ($candidates.Count -eq 0 -and $namespaceResponse.name) { $candidates = @($namespaceResponse) }
        $namespace = @($candidates | Where-Object {
            $_.name -match '(?i)^Git Repositories$' -or
            ([string]$_.namespaceId).ToLowerInvariant() -eq $gitNamespaceId
        } | Select-Object -First 1)
        if ($namespace.Count -gt 0) {
            $namespace = $namespace[0]
            break
        }
    } catch {
        Write-Warning "Namespace probe failed for '$namespacePath': $($_.Exception.Message)"
    }
}
if (-not $namespace) {
    Write-Warning "Security namespace discovery is unavailable; using the known Git Repositories namespace ID."
    $namespace = [PSCustomObject]@{
        namespaceId = $gitNamespaceId
        actions = @(
            [PSCustomObject]@{ bit = 1; name = "Administer" },
            [PSCustomObject]@{ bit = 2; name = "GenericRead" },
            [PSCustomObject]@{ bit = 4; name = "GenericContribute" },
            [PSCustomObject]@{ bit = 8; name = "ForcePush" },
            [PSCustomObject]@{ bit = 16; name = "CreateBranch" },
            [PSCustomObject]@{ bit = 32; name = "CreateTag" },
            [PSCustomObject]@{ bit = 64; name = "ManageNote" },
            [PSCustomObject]@{ bit = 128; name = "PolicyExempt" },
            [PSCustomObject]@{ bit = 256; name = "CreateRepository" },
            [PSCustomObject]@{ bit = 512; name = "DeleteRepository" },
            [PSCustomObject]@{ bit = 1024; name = "RenameRepository" },
            [PSCustomObject]@{ bit = 2048; name = "EditPolicies" },
            [PSCustomObject]@{ bit = 4096; name = "RemoveOthersLocks" },
            [PSCustomObject]@{ bit = 8192; name = "ManagePermissions" }
        )
    }
}
$actions = @($namespace.actions)
$records = @()

foreach ($project in $projects) {
    Write-Host "Reading Git repository permissions: $($project.name)"
    $repositoriesResponse = Invoke-TfsRest -Method GET -Path "_apis/git/repositories?projectId=$($project.id)&`$top=1000"
    foreach ($repository in @($repositoriesResponse.value)) {
        $token = "repoV2/$($project.id)/$($repository.id)"
        $escapedToken = [uri]::EscapeDataString($token)
        $aclResponse = Invoke-TfsRest -Method GET -Path "_apis/accesscontrollists/$($namespace.namespaceId)?token=$escapedToken&includeExtendedInfo=true"

        foreach ($acl in @($aclResponse.value)) {
            foreach ($aceProperty in $acl.acesDictionary.PSObject.Properties) {
                $descriptor = $aceProperty.Name
                $ace = $aceProperty.Value
                $permission = Get-PermissionLevel -AllowMask ([long]$ace.allow) -DenyMask ([long]$ace.deny) -Actions $actions
                if ($permission.Level -eq "None") { continue }

                $identity = $null
                try {
                    $identity = Get-IdentityByDescriptor -Descriptor ([string]$descriptor)
                } catch {
                    Write-Warning "Could not resolve TFS identity '$descriptor': $($_.Exception.Message)"
                }

                $groupName = Get-IdentityName -Identity $identity
                if (-not $groupName) { $groupName = [string]$descriptor }
                $identityType = Get-IdentityType -Identity $identity
                $identityUniqueName = [string]$identity.uniqueName
                if (-not $identityUniqueName) {
                    $account = $identity.properties.Account.'$value'
                    $domain = $identity.properties.Domain.'$value'
                    if ($account -and $domain) { $identityUniqueName = "$domain\$account" }
                    elseif ($account) { $identityUniqueName = [string]$account }
                }
                $members = @(Get-MemberNames -Identity $identity)
                if ($identityType -eq "User" -and $members.Count -eq 0) { $members = @($groupName) }
                if ($identity.isContainer -eq $true -and $members.Count -eq 0) {
                    Write-Warning "No expanded members returned for TFS group '$groupName'; map or populate members before migration."
                }

                $records += [PSCustomObject]@{
                    ProjectName = [string]$project.name
                    RepositoryName = [string]$repository.name
                    SourceGroup = $groupName
                    SourceDescriptor = [string]$descriptor
                    IdentityType = $identityType
                    IdentityName = $groupName
                    IdentityUniqueName = $identityUniqueName
                    Members = ($members -join ",")
                    PermissionLevel = $permission.Level
                    AllowedPermissions = ($permission.Actions -join ";")
                    AllowMask = [long]$ace.allow
                    DenyMask = [long]$ace.deny
                }
            }
        }
    }
}

$records = @($records)
$membershipCounts = @{}
foreach ($record in $records) {
    $signature = (($record.Members -split "," | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object) -join ";")
    $key = "$($record.SourceGroup.ToLowerInvariant())|$signature"
    if (-not $membershipCounts.ContainsKey($key)) { $membershipCounts[$key] = @() }
    $membershipCounts[$key] += $record.ProjectName
}

$inventory = foreach ($record in $records) {
    $signature = (($record.Members -split "," | Where-Object { $_ } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object) -join ";")
    $key = "$($record.SourceGroup.ToLowerInvariant())|$signature"
    $common = @($membershipCounts[$key] | Sort-Object -Unique).Count -gt 1
    $teamName = if ($common) { $record.SourceGroup } else { "$($record.ProjectName) $($record.SourceGroup)" }
    [PSCustomObject]@{
        "Team Name" = $teamName
        "Team Members" = $record.Members
        "Permission level" = $record.PermissionLevel
        "Project Name" = $record.ProjectName
        "Common Group" = $(if ($common) { "Y" } else { "N" })
        "Repository Name" = $record.RepositoryName
        "Source Group" = $record.SourceGroup
        "Source Descriptor" = $record.SourceDescriptor
        "Identity Type" = $record.IdentityType
        "Identity Name" = $record.IdentityName
        "Identity Unique Name" = $record.IdentityUniqueName
        "Allowed Permissions" = $record.AllowedPermissions
        "Allow Mask" = $record.AllowMask
        "Deny Mask" = $record.DenyMask
    }
}

$userRows = @(
    [PSCustomObject]@{ ProjectName = ""; UserName = "lab.dev1"; UniqueName = "lab.dev1"; IdentityId = ""; Descriptor = ""; TeamNames = "" },
    [PSCustomObject]@{ ProjectName = ""; UserName = "lab.dev2"; UniqueName = "lab.dev2"; IdentityId = ""; Descriptor = ""; TeamNames = "" },
    [PSCustomObject]@{ ProjectName = ""; UserName = "lab.qa1"; UniqueName = "lab.qa1"; IdentityId = ""; Descriptor = ""; TeamNames = "" },
    [PSCustomObject]@{ ProjectName = ""; UserName = "lab.pm1"; UniqueName = "lab.pm1"; IdentityId = ""; Descriptor = ""; TeamNames = "" }
)
$groupRows = @()

foreach ($project in $projects) {
    $teams = @()
    try {
        $teamsResponse = Invoke-TfsRest -Method GET -Path "_apis/projects/$($project.id)/teams?`$top=1000"
        $teams = @($teamsResponse.value)
    } catch {
        Write-Warning "Could not enumerate teams for project '$($project.name)': $($_.Exception.Message)"
    }

    foreach ($team in $teams) {
        $teamMembers = @()
        try {
            $membersResponse = Invoke-TfsRest -Method GET -Path "_apis/projects/$($project.id)/teams/$($team.id)/members?`$top=1000"
            $teamMembers = @($membersResponse.value)
            if ($teamMembers.Count -eq 0 -and $membersResponse.identity) {
                $teamMembers = @($membersResponse.identity)
            }
            $teamMembers = @($teamMembers | ForEach-Object {
                if ($_.identity) { $_.identity } else { $_ }
            })
        } catch {
            Write-Warning "Could not enumerate members for team '$($team.name)' in project '$($project.name)': $($_.Exception.Message)"
        }

        $memberNames = @($teamMembers | ForEach-Object {
            if ($_.providerDisplayName) { [string]$_.providerDisplayName }
            elseif ($_.displayName) { [string]$_.displayName }
            elseif ($_.uniqueName) { [string]$_.uniqueName }
        } | Sort-Object -Unique)

        $teamDescriptor = [string]$team.identity.descriptor
        $teamUniqueName = [string]$team.identity.uniqueName
        $teamName = [string]$team.name

        $groupRows += [PSCustomObject]@{
            ProjectName = [string]$project.name
            GroupType = "Team"
            GroupName = $teamName
            GroupUniqueName = $teamUniqueName
            GroupDescriptor = $teamDescriptor
            MemberCount = $memberNames.Count
            Members = ($memberNames -join ",")
        }

        foreach ($member in $teamMembers) {
            if (-not $member) { continue }
            $userName = if ($member.providerDisplayName) { [string]$member.providerDisplayName }
                elseif ($member.displayName) { [string]$member.displayName }
                elseif ($member.uniqueName) { [string]$member.uniqueName }
                else { [string]$member.id }
            if (-not $userName) { continue }
            $userRows += [PSCustomObject]@{
                ProjectName = [string]$project.name
                UserName = $userName
                UniqueName = [string]$member.uniqueName
                IdentityId = [string]$member.id
                Descriptor = [string]$member.descriptor
                TeamNames = $teamName
            }
        }
    }
}

foreach ($record in $records) {
    if ($record.IdentityType -eq "User") {
        $userRows += [PSCustomObject]@{
            ProjectName = [string]$record.ProjectName
            UserName = [string]$record.IdentityName
            UniqueName = [string]$record.IdentityUniqueName
            IdentityId = ""
            Descriptor = [string]$record.SourceDescriptor
            TeamNames = ""
        }
    } elseif ($record.IdentityType -eq "Group") {
        $groupRows += [PSCustomObject]@{
            ProjectName = [string]$record.ProjectName
            GroupType = "ACL Group"
            GroupName = [string]$record.IdentityName
            GroupUniqueName = [string]$record.IdentityUniqueName
            GroupDescriptor = [string]$record.SourceDescriptor
            MemberCount = @($record.Members -split "," | Where-Object { $_ }).Count
            Members = [string]$record.Members
        }
    }
}

$userRows = @($userRows | Sort-Object ProjectName,UserName,UniqueName -Unique)
foreach ($row in $userRows) {
    $teamNames = @($groupRows | Where-Object {
        if ($_.ProjectName -ne $row.ProjectName) { return $false }
        $members = @($_.Members -split ',' | Where-Object { $_ })
        return $members -contains $row.UserName
    } | ForEach-Object { $_.GroupName } | Sort-Object -Unique)
    if ($teamNames.Count -gt 0) { $row.TeamNames = ($teamNames -join ";") }
}

$groupRows = @($groupRows | Sort-Object ProjectName,GroupName,GroupDescriptor -Unique)

$timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$userCsvPath = Join-Path $PSScriptRoot "tfs-user-inventory-$timestamp.csv"
$userJsonPath = Join-Path $PSScriptRoot "tfs-user-inventory-$timestamp.json"
$groupCsvPath = Join-Path $PSScriptRoot "tfs-group-inventory-$timestamp.csv"
$groupJsonPath = Join-Path $PSScriptRoot "tfs-group-inventory-$timestamp.json"

@($userRows) | Export-Csv -Path $userCsvPath -NoTypeInformation -Encoding UTF8
@($userRows) | ConvertTo-Json -Depth 8 | Set-Content -Path $userJsonPath -Encoding UTF8
@($groupRows) | Export-Csv -Path $groupCsvPath -NoTypeInformation -Encoding UTF8
@($groupRows) | ConvertTo-Json -Depth 8 | Set-Content -Path $groupJsonPath -Encoding UTF8

$csvPath = Join-Path $PSScriptRoot "tfs-git-permission-inventory-$timestamp.csv"
$jsonPath = Join-Path $PSScriptRoot "tfs-git-permission-inventory-$timestamp.json"
@($inventory) | Export-Csv -Path $csvPath -NoTypeInformation -Encoding UTF8
@($inventory) | ConvertTo-Json -Depth 8 | Set-Content -Path $jsonPath -Encoding UTF8

Write-Host "Permission rows: $(@($inventory).Count)"
Write-Host "User rows: $(@($userRows).Count)"
Write-Host "Group rows: $(@($groupRows).Count)"
Write-Host "Permission CSV: $csvPath"
Write-Host "Permission JSON: $jsonPath"
Write-Host "User CSV: $userCsvPath"
Write-Host "User JSON: $userJsonPath"
Write-Host "Group CSV: $groupCsvPath"
Write-Host "Group JSON: $groupJsonPath"
@($inventory) | Format-Table "Team Name","Permission level","Project Name","Repository Name","Common Group" -AutoSize
