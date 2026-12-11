# Copy this file to lab-config.ps1 and edit values for your environment.
$Config = @{
    # Base TFS URL WITHOUT collection name. Examples:
    # http://tfs2018:8080/tfs
    # https://tfs.contoso.local/tfs
    ServerUrl       = "http://tfs2018:8080/tfs"
    CollectionName  = "DefaultCollection"

    # TFS 2018 REST API compatibility version.
    ApiVersion      = "3.0"

    TfvcProject     = "Fabrikam-TFVC"
    GitProject      = "Fabrikam-Git"
    Description     = "Sample project provisioned for TFS-to-GitHub migration labs"

    # Optional AD user creation. Keep false unless you have AD delegated rights.
    CreateADUsers   = $false
    ADUsersOU       = "OU=LabUsers,DC=contoso,DC=local"
    ADServer        = ""
    ADUserPassword  = $null

    # Local Windows users on a workgroup TFS server. Run Script 02 elevated ON the TFS VM.
    CreateLocalUsers = $true

    # Agent settings for Script 06. Supply a TFS-2018-compatible agent package.
    AgentExtractedPath = "C:\TFS-Lab\agent"
    AgentPoolName      = "Default"
    AgentName          = "TFS2018-Lab-Agent"
    AgentWorkFolder    = "_work"
    AgentRunAsService  = $false
    AgentServiceAccount = ""
}
$Config
