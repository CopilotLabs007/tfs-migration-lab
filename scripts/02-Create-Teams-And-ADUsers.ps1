. (Join-Path $PSScriptRoot "Common.ps1")

function Ensure-Team([string]$ProjectName,[string]$TeamName) {
    $project = Get-TfsProject -Name $ProjectName
    if (-not $project) { throw "Project '$ProjectName' not found. Run Script 01 first." }
    $teams = Invoke-TfsRest -Method GET -Path "_apis/projects/$($project.id)/teams"
    if ($teams.value.name -contains $TeamName) {
        Write-Host "Team exists: $TeamName"
        return
    }
    $body = @{ name=$TeamName; description="Sample $TeamName team for migration labs" }
    Invoke-TfsRest -Method POST -Path "_apis/projects/$($project.id)/teams" -Body $body | Out-Null
    Write-Host "Created team: $TeamName" -ForegroundColor Green
}
Ensure-Team $Config.TfvcProject "Fabrikam-Developers"
Ensure-Team $Config.TfvcProject "Fabrikam-QA"
Ensure-Team $Config.GitProject "Fabrikam-Git-Developers"
Ensure-Team $Config.GitProject "Fabrikam-Git-QA"

$users = @(
  @{Sam="lab.dev1"; Given="Alex"; Surname="Developer"},
  @{Sam="lab.dev2"; Given="Jamie"; Surname="Developer"},
  @{Sam="lab.qa1"; Given="Taylor"; Surname="Tester"},
  @{Sam="lab.pm1"; Given="Morgan"; Surname="Manager"}
)
$password = $Config.ADUserPassword
if (($Config.CreateADUsers -or $Config.CreateLocalUsers) -and -not $password) {
    $password = Read-Host "Enter temporary password for lab users" -AsSecureString
}

if ($Config.CreateADUsers) {
    Import-Module ActiveDirectory -ErrorAction Stop
    $adParams = @{}
    if ($Config.ADServer) {
        $adParams.Server = $Config.ADServer
        $adParams.Credential = Get-Credential -Message "Domain account with rights to create users in $($Config.ADUsersOU)"
    }
    foreach ($u in $users) {
        $existing = Get-ADUser @adParams -Filter "SamAccountName -eq '$($u.Sam)'" -ErrorAction SilentlyContinue
        if ($existing) { Write-Host "AD user exists: $($u.Sam)"; continue }
        New-ADUser @adParams -Name "$($u.Given) $($u.Surname)" -GivenName $u.Given -Surname $u.Surname `
          -SamAccountName $u.Sam -UserPrincipalName "$($u.Sam)@$((Get-ADDomain @adParams).DNSRoot)" `
          -Path $Config.ADUsersOU -AccountPassword $password -Enabled $true `
          -ChangePasswordAtLogon $true
        Write-Host "Created AD user: $($u.Sam)" -ForegroundColor Green
    }
    Write-Warning "AD accounts are created, but TFS project/team permissions must be granted. In the TFS Web Portal, open Project settings > Permissions and add the accounts to the appropriate Contributors/Readers groups. Do not grant Project Administrators unless needed."
} else {
    Write-Host "AD user creation is disabled in config. Set CreateADUsers = `$true only if you have AD delegated rights."
}

if ($Config.CreateLocalUsers) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw "Creating local users requires an elevated PowerShell session." }
    if ((Read-Host "Create local users on $env:COMPUTERNAME? This must be the TFS VM (y/N)") -eq 'y') {
        foreach ($u in $users) {
            if (Get-LocalUser -Name $u.Sam -ErrorAction SilentlyContinue) { Write-Host "Local user exists: $($u.Sam)"; continue }
            New-LocalUser -Name $u.Sam -FullName "$($u.Given) $($u.Surname)" -Password $password `
              -PasswordNeverExpires -AccountNeverExpires | Out-Null
            Add-LocalGroupMember -Group "Users" -Member $u.Sam
            Write-Host "Created local user: $($u.Sam)" -ForegroundColor Green
        }
        Write-Warning "Local accounts are created, but TFS permissions must be granted. In the TFS Web Portal, open Project settings > Permissions and add $env:COMPUTERNAME\<user> to the appropriate Contributors/Readers groups."
    } else {
        Write-Host "Skipped local user creation."
    }
}
Write-Host "Team provisioning complete."
