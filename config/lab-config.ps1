# TFS 2018 lab configuration. Edit values for your environment.
$Config = @{
    # Base TFS URL WITHOUT collection name. Examples:
    # http://tfs2018:8080/tfs
    # https://tfs.contoso.local/tfs
    ServerUrl       = "http://20.115.5.43:8080/tfs"
    CollectionName  = "DefaultCollection"

    # TFS 2018 Update 2/3 = 4.1; RTW/Update 1 = 4.0
    ApiVersion      = "4.1"

    TfvcProject     = "Fabrikam-TFVC"
    GitProject      = "Fabrikam-Git"
    Description     = "Sample project provisioned for TFS-to-GitHub migration labs"

    # Optional AD user creation. Keep false unless you have AD delegated rights.
    CreateADUsers   = $false
    ADUsersOU       = "OU=LabUsers,DC=contoso,DC=local" # CHANGE to a real OU
    ADServer        = "" # DC hostname/IP (needs TCP 9389); required when this machine is not domain-joined
    ADUserPassword  = $null # Set securely at runtime; never commit a password.

    # Local Windows users on a workgroup TFS server. Run Script 02 elevated ON the TFS VM.
    CreateLocalUsers = $true

    # Agent settings for Script 06. Supply a TFS-2018-compatible agent package.
    AgentExtractedPath = "C:\TFS-Lab\agent"
    AgentPoolName      = "Default"
    AgentName          = "TFS2018-Lab-Agent"
    AgentWorkFolder    = "_work"
    AgentRunAsService  = $false
    AgentServiceAccount = "" # e.g. CONTOSO\svc-tfsagent, if running as service
}
$Config
