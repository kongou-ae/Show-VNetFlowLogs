# Show VNet Flow Logs

This repository contains a PowerShell script to list and parse Azure VNet Flow Logs stored in a storage account container and display them as a table or export to CSV.

![GridView Display Example](images.png)

Prerequisites
- PowerShell 5.1+ or PowerShell 7+
- Az PowerShell module (Az.Storage)
- Access to the storage account/container via Entra ID authentication (Azure AD)

Azure AD (Entra) authentication
- You must authenticate with Entra ID by running `Connect-AzAccount` before executing the script.
- The signed-in identity must have RBAC permissions to read the storage account (Storage Blob Data Reader role) to list and download blobs.

## Parameters

### Required Parameters
- **`-StorageAccountName`** (string): Name of the Azure Storage account containing the flow logs.
- **`-ContainerName`** (string): Name of the container where flow log blobs are stored (typically `insights-logs-flowlogflowevent`).

### Optional Parameters
- **`-Prefix`** (string): Blob name prefix to filter which blobs are processed. Useful for filtering by resource ID or subscription.
- **`-StartDate`** (DateTime): Start date/time for filtering logs. Only logs with timestamps >= this value will be included.
- **`-EndDate`** (DateTime): End date/time for filtering logs. Only logs with timestamps <= this value will be included.
- **`-UseJST`** (switch): Treat `StartDate` and `EndDate` as JST (Japan Standard Time, UTC+9) instead of local time. The script will automatically convert to UTC for filtering.
- **`-MaxBlobs`** (int): Maximum number of blobs to process. Default is 100. If more blobs are found, a warning will be displayed.
- **`-OutputCsv`** (string): Path to export results as CSV. If not specified, a timestamped filename will be auto-generated (e.g., `vnet-flow-logs-20251225-143000.csv`).
- **`-ResourceGroupName`** (string): Resource group name (currently unused but kept for compatibility).

Example

```powershell
# Using Entra ID authentication
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent'

# Using Entra ID authentication with prefix filter
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -Prefix 'resourceId=/SUBSCRIPTIONS' -MaxBlobs 50

# Filter logs from the last 12 hours
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -StartDate (Get-Date).AddHours(-12)

# Filter logs from the last 48 hours
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -StartDate (Get-Date).AddHours(-48)

# Filter logs for a specific date range
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -StartDate '2025-12-19 10:00' -EndDate '2025-12-20 12:00'

# Filter logs for a specific date range using JST (Japan Standard Time)
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -StartDate '2025-12-20 15:00' -EndDate '2025-12-20 16:00' -UseJST

# Filter logs from a specific date to now
.\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -StartDate '2025-12-19'
```

## Output

The script provides two output methods:

1. **GridView Display**: Results are displayed in an interactive Out-GridView window where you can:
   - Sort by clicking column headers
   - Filter using the search box
   - Select specific rows and click OK to export filtered results to a separate CSV file
   - View all flow log details in a user-friendly interface

2. **CSV Export**: All results are automatically exported to a CSV file:
   - Default filename format: `vnet-flow-logs-YYYYMMDD-HHmmss.csv`
   - Custom filename can be specified with `-OutputCsv` parameter
   - Selected rows from GridView can be exported to an additional filtered CSV file

Notes
- The script downloads blobs to the system temp directory and removes them after processing.
- VNet Flow Logs are stored as JSON files.
- If the Az module is not installed, follow the warning message to install it.
