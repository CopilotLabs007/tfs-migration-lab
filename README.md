# TFS 2018 Lab Provisioning

PowerShell starter kit for an existing **TFS 2018** server and `DefaultCollection`.
It creates two sample team projects (one TFVC, one Git), teams, work items,
sample source repositories, and a build-agent configuration/pipeline scaffold.

## Important compatibility and safety notes

- Target the **TFS 2018 Update 2/3 REST API 4.1**. TFS 2018 RTW/Update 1 use 4.0.
  Change `ApiVersion` in `config/lab-config.ps1` to `4.0` if required.
- `DefaultCollection` is an existing project collection. These scripts create projects
  inside it; they do not create/delete collections.
- Run scripts from a domain account that has TFS Project Collection Administrator
  or sufficient project-creation permissions. For TFVC and Git check-in/push, the
  account also needs repository permissions.
- Windows Authentication is used with the current Windows identity. No password or PAT is embedded in these scripts.
- AD user creation is optional and requires the ActiveDirectory PowerShell module,
  domain connectivity, and delegated rights to create users in the chosen OU.
  A domain-joined VM does not automatically have those rights.
- Team creation is automated. Adding AD users to TFS security groups can vary with
  the TFS identity configuration; use the TFS Web Portal > Project settings >
  Permissions/Teams to grant the newly created accounts the least privileges needed.
- TFS 2018 is old. Use an agent version supported by your TFS 2018 update. Do not
  blindly download the latest Azure Pipelines agent. Script 06 configures an agent
  package that you have already downloaded/extracted.
- Script 07 creates a YAML pipeline definition only where the installed TFS 2018
  update supports YAML builds. If your server rejects `process.type=2`, use a
  Classic build definition created in the portal or import a definition exported
  from the same TFS update.

## Folder structure

- `config/lab-config.ps1` - server URL, project names, agent settings
- `scripts/01-Create-Projects.ps1` - creates TFVC/Git projects
- `scripts/02-Create-Teams-And-ADUsers.ps1` - creates teams; optional AD test users
- `scripts/03-Populate-WorkItems.ps1` - creates Epics, Features, User Stories, Tasks, Bugs
- `scripts/04-Create-TFVC-Repository.ps1` - checks in sample TFVC source using `tf.exe`
- `scripts/05-Create-Git-Repository.ps1` - creates/pushes sample Git repo and branches
- `scripts/06-Configure-BuildAgent.ps1` - configures an extracted compatible agent
- `scripts/07-Create-Pipeline.ps1` - adds YAML file and creates a YAML build definition
- `sample-data/` - small sample app and pipeline YAML

## First-time setup

1. Copy the folder to the TFS VM or a domain-joined machine with Visual Studio/TFS
   command-line tools installed.
2. Copy `config/lab-config.example.ps1` to `config/lab-config.ps1`, then edit it.
   The local config is ignored by Git. Set `ServerUrl` to your real TFS URL, for example:
   `http://tfs2018:8080/tfs`
   `CollectionName` should remain `DefaultCollection`.
3. Open **Windows PowerShell 5.1** as the domain account that will administer the lab.
4. Run a connectivity check:

   ```powershell
   . .\config\lab-config.ps1
   $u = "$($Config.ServerUrl.TrimEnd('/'))/$($Config.CollectionName)"
   Invoke-WebRequest -Uri "$u/_apis/projects?api-version=$($Config.ApiVersion)" -UseDefaultCredentials
   ```

5. Run in this order:

   ```powershell
   .\scripts\01-Create-Projects.ps1
   .\scripts\02-Create-Teams-And-ADUsers.ps1
   .\scripts\03-Populate-WorkItems.ps1
   .\scripts\04-Create-TFVC-Repository.ps1
   .\scripts\05-Create-Git-Repository.ps1
   # Configure an agent package first, then:
   .\scripts\06-Configure-BuildAgent.ps1
   .\scripts\07-Create-Pipeline.ps1
   ```

All scripts are designed to be re-runnable where practical. Existing projects/repos are
detected instead of recreated. Work items are created each time script 03 runs, so
run it once unless you intentionally want duplicate sample work items.

## Migrate TFS work items to GitHub Issues

The migration script reads work items from the configured TFS collection and creates
GitHub issues in the mapped repositories. Before running it:

- Set the TFS URL and collection in `config/lab-config.ps1`.
- Install the GitHub CLI (`gh`) and authenticate with `gh auth login`. The account
  must be able to access the destination repositories and create issues, labels,
  and comments.
- Ensure the destination GitHub repository exists. The script currently maps the
  TFS project `TailSpintoys` to `tfvc-tailspintoys3` under the GitHub owner
  `CopilotLabs007`. Update `$projectRepositoryMap` in
  `migration/10-Migrate-WorkItems-To-Github.ps1` if your project or repository differs.
- Run PowerShell as an account that can access TFS using Windows Authentication.

From PowerShell, first run a dry run:

```powershell
Set-Location 'C:\tfs\TFS2018-Lab-Provisioning'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\10-Migrate-WorkItems-To-Github.ps1' -GitHubOwner 'YOUR_GITHUB_OWNER' -WhatIf
```

After confirming the configuration, run the migration by removing `-WhatIf`:

```powershell
Set-Location 'C:\tfs\TFS2018-Lab-Provisioning'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\10-Migrate-WorkItems-To-Github.ps1' -GitHubOwner 'YOUR_GITHUB_OWNER'
```

`-GitHubOwner` defaults to `CopilotLabs007`, so it can be omitted when using that
owner. The script adds TFS work-item details, relations, and available history to
GitHub issues, applies migration/type labels, and skips work items already marked
as migrated. Each run writes timestamped CSV and JSON results under `migration/`.

## Inventory and migrate TFS Git permissions to GitHub

The permission scripts cover **TFS Git repository ACLs only**. They do not migrate
collection/project security settings, TFVC permissions, branch-specific ACLs,
ADO permissions, or change GitHub organization-wide base permissions. The inventory
maps TFS Read to GitHub Read (`pull`), check-in/contribute to Write (`push`), and
branch/permission management to Admin. Denied bits are removed from each ACE's
allowed mask before classifying it.

Run either inventory script; both write timestamped CSV and JSON files in `inventory/`.
The PowerShell version uses the Windows identity configured for the TFS connection:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\inventory\11-Get-GitPermissionInventory.ps1'
```

The Python version uses a TFS Personal Access Token and Python's standard library
(no extra packages). If `TFS_PAT` is not set, it prompts for the token without
echoing it:

```powershell
python .\inventory\11-get_git_permission_inventory.py
```

The collection URL defaults to `DEFAULT_COLLECTION_URL` near the top of the Python
script and can be overridden with `--collection-url`. Keep the default aligned with
`ServerUrl` and `CollectionName` in `config/lab-config.ps1`. Alternatively, set
`TFS_PAT` in the current PowerShell session before running it.

Review the inventory before migration. In particular, verify group membership
expansion and prepare two mapping CSVs:

- Repository map: `Project Name,Source Repository,Repository Name` for per-repository
  mappings, or `Project Name,Repository Name` as a project-wide fallback. The last
  column is the destination GitHub repository name within the organization. Exact
  project/repository mappings take precedence over project-wide mappings.
- Identity map: `TfsIdentity,GitHubLogin` (exact TFS member display name to GitHub
  username; use one row per member).

The GitHub migration script only calls GitHub. It creates/reuses organization teams,
adds mapped members, and assigns the strongest discovered permission for each
team/repository pair. It never writes to TFS or Azure DevOps and does not change
organization base permissions. It defaults to a no-write preview; apply changes only
after reviewing it:

```powershell
$env:GH_TOKEN = 'YOUR_GITHUB_TOKEN' # or authenticate with gh auth login
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\12-Migrate-GitPermissions-To-GitHub.ps1' `
  -DiscoveryCsv '.\inventory\tfs-git-permission-inventory-YYYYMMDD-HHMMSS.csv' `
  -RepositoryMapCsv '.\repository-map.csv' `
  -IdentityMapCsv '.\identity-map.csv' `
  -Organization 'YOUR_GITHUB_ORG'

# Execute the same reviewed inputs by adding -Apply:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\12-Migrate-GitPermissions-To-GitHub.ps1' `
  -DiscoveryCsv '.\inventory\tfs-git-permission-inventory-YYYYMMDD-HHMMSS.csv' `
  -RepositoryMapCsv '.\repository-map.csv' `
  -IdentityMapCsv '.\identity-map.csv' `
  -Organization 'YOUR_GITHUB_ORG' -Apply
```

For `-Apply`, authenticate `gh` with permissions to manage organization teams,
team memberships, and repository access. Unmapped or empty TFS memberships stop
preflight before GitHub writes. GitHub changes are idempotent and can be re-run;
the account needs suitable organization/repository administration permissions.

For a consolidated discovery-and-migration pass, use
`13-Migrate-Users-Groups-Permissions-To-GitHub.ps1`. It inventories TFS users,
teams/groups, and Git permissions, separates direct user repository access from team
permissions, and creates GitHub teams and memberships in one preview/apply workflow:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\13-Migrate-Users-Groups-Permissions-To-GitHub.ps1' `
  -DiscoverFirst `
  -RepositoryMapCsv '.\migration\repository-map.example.csv' `
  -IdentityMapCsv '.\migration\identity-map.example.csv' `
  -TeamMapCsv '.\migration\team-map.example.csv' `
  -Organization 'YOUR_GITHUB_ORG'

# Add -Apply only after reviewing the generated migration plan.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\migration\13-Migrate-Users-Groups-Permissions-To-GitHub.ps1' `
  -DiscoverFirst `
  -RepositoryMapCsv '.\migration\repository-map.example.csv' `
  -IdentityMapCsv '.\migration\identity-map.example.csv' `
  -TeamMapCsv '.\migration\team-map.example.csv' `
  -Organization 'YOUR_GITHUB_ORG' -Apply
```

The consolidated script writes timestamped plan and result files under
`migration/mappings/`. Use copies of the example mapping CSVs and replace every
placeholder GitHub login and repository name before `-Apply`.

## Script 01 only

If you want to start incrementally, run Script 01 first. It creates:
- `Fabrikam-TFVC` with TFVC source control
- `Fabrikam-Git` with Git source control

It polls the asynchronous project-creation operation until it completes.
