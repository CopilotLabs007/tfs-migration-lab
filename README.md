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

## Script 01 only

If you want to start incrementally, run Script 01 first. It creates:
- `Fabrikam-TFVC` with TFVC source control
- `Fabrikam-Git` with Git source control

It polls the asynchronous project-creation operation until it completes.
