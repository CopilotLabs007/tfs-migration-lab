. (Join-Path $PSScriptRoot "Common.ps1")

function New-LabWorkItem {
    param([string]$Project,[string]$Type,[string]$Title,[string]$Description,[string]$Priority="2")
    $patch = @(
      @{ op="add"; path="/fields/System.Title"; value=$Title },
      @{ op="add"; path="/fields/System.Description"; value=$Description },
      @{ op="add"; path="/fields/Microsoft.VSTS.Common.Priority"; value=[int]$Priority }
    )
    $path = "$([uri]::EscapeDataString($Project))/_apis/wit/workitems/`$$([uri]::EscapeDataString($Type))?suppressNotifications=true"
    Invoke-TfsRest -Method POST -Path $path -Body $patch -ContentType "application/json-patch+json"
}
$work = @(
  @{P=$Config.GitProject; T="Epic"; Title="Modernize Fabrikam ordering platform"; D="Migration lab epic covering application modernization and source control migration."},
  @{P=$Config.GitProject; T="Feature"; Title="Customer order management"; D="Enable customers to create and track orders."},
  @{P=$Config.GitProject; T="User Story"; Title="As a customer, I can view my orders"; D="Display recent orders with status and order date."},
  @{P=$Config.GitProject; T="Task"; Title="Create orders API endpoint"; D="Implement GET /api/orders with sample response."},
  @{P=$Config.GitProject; T="Bug"; Title="Order status is not refreshed"; D="Status remains stale after order update."},
  @{P=$Config.TfvcProject; T="Epic"; Title="Legacy warehouse application support"; D="Legacy TFVC project used for migration exercises."},
  @{P=$Config.TfvcProject; T="Feature"; Title="Inventory lookup"; D="Search inventory by SKU and description."},
  @{P=$Config.TfvcProject; T="User Story"; Title="As a warehouse user, I can search inventory"; D="Search should return matching SKUs."},
  @{P=$Config.TfvcProject; T="Task"; Title="Implement inventory search"; D="Add search method and unit tests."},
  @{P=$Config.TfvcProject; T="Bug"; Title="Inventory search ignores lowercase"; D="Search should be case-insensitive."}
)
foreach ($w in $work) {
    try {
        $null = New-LabWorkItem -Project $w.P -Type $w.T -Title $w.Title -Description $w.D
        Write-Host "Created $($w.T): $($w.Title)" -ForegroundColor Green
    } catch {
        Write-Warning "Could not create '$($w.Title)' in $($w.P): $($_.Exception.Message). Confirm the selected Agile process includes work item type '$($w.T)' and that you have permissions."
    }
}
Write-Host "Work item population finished. Note: this starter creates flat work items; parent/child links and sprint assignments can be added in a second pass."
