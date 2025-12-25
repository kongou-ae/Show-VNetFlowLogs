<#
.SYNOPSIS
  Show VNet Flow Logs stored in an Azure Storage account container as a table.

.DESCRIPTION
  This script lists blobs in a storage container (optionally filtered by prefix),
  downloads each blob, parses Azure VNet Flow Logs JSON files,
  extracts flow tuples and displays them in table form. Optionally exports to CSV.

.PREREQUISITES
  - PowerShell 5.1+ or PowerShell 7+
  - Az PowerShell module (Az.Storage)
  - Permissions to read the storage account/container (SAS, account key, or Az login)

.PARAMETER ResourceGroupName
  Resource group of the storage account (used to fetch account key when needed).

.PARAMETER StorageAccountName
  Storage account name that contains the flow logs.

.PARAMETER ContainerName
  Container name where flow log blobs are stored.

.PARAMETER Prefix
  Optional blob name prefix to restrict which blobs are processed.

.PARAMETER MaxBlobs
  Maximum number of blobs to process (default 100).

.PARAMETER OutputCsv
  Optional path to export parsed results as CSV.

.PARAMETER UseJST
  If specified, StartDate and EndDate are treated as JST (Japan Standard Time) and converted to UTC for filtering.

.EXAMPLE
  .\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName 'insights-logs-flowlogflowevent' -Prefix 'resourceId=/SUBSCRIPTIONS' -MaxBlobs 50

.EXAMPLE
  .\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName flows -OutputCsv flow-table.csv

.EXAMPLE
  .\Show-VNetFlowLogs.ps1 -StorageAccountName mystorage -ContainerName flows -StartDate '2025-12-20 15:00' -EndDate '2025-12-20 16:00' -UseJST
#>

param(
    [string]$ResourceGroupName,
    [Parameter(Mandatory=$true)][string]$StorageAccountName,
    [Parameter(Mandatory=$true)][string]$ContainerName,
    [string]$Prefix = "",
    [DateTime]$StartDate,
    [DateTime]$EndDate,
    [int]$MaxBlobs = 100,
    [string]$OutputCsv,
    [switch]$UseJST
)

function Ensure-AzModule {
    if (-not (Get-Module -ListAvailable -Name Az)) {
        Write-Warning "Az module not found. Install-Module -Name Az -Scope CurrentUser -Repository PSGallery"
    }
}

Ensure-AzModule

# Convert JST to UTC if UseJST is specified
if ($UseJST) {
    $jstZone = [TimeZoneInfo]::FindSystemTimeZoneById('Tokyo Standard Time')
    
    if ($StartDate) {
        $originalStart = $StartDate
        $StartDate = [TimeZoneInfo]::ConvertTimeToUtc($StartDate, $jstZone)
        Write-Verbose "Converted StartDate from JST ($originalStart) to UTC ($StartDate)"
    }
    
    if ($EndDate) {
        $originalEnd = $EndDate
        $EndDate = [TimeZoneInfo]::ConvertTimeToUtc($EndDate, $jstZone)
        Write-Verbose "Converted EndDate from JST ($originalEnd) to UTC ($EndDate)"
    }
}

# Use Entra ID (Azure AD) authentication via Az context
# This requires the user to be signed in with Connect-AzAccount and have appropriate RBAC on the storage account
Write-Verbose "Using Azure AD (Entra) authentication via Az context"

try {
    # Create storage context using OAuth token (Entra ID)
    $ctx = New-AzStorageContext -StorageAccountName $StorageAccountName -UseConnectedAccount -ErrorAction Stop
}
catch {
    Write-Error "Failed to create storage context using Entra ID/Azure AD auth: $($_.Exception.Message)`nEnsure you ran Connect-AzAccount and have appropriate RBAC on the storage account." -ErrorAction Stop
}

try {
    $allBlobs = Get-AzStorageBlob -Container $ContainerName -Context $ctx -Prefix $Prefix -ErrorAction Stop
}
catch {
    if ($_.Exception.Message -match "AuthorizationFailure|not authorized") {
        Write-Error @"
Authorization failed. Your account does not have the required permissions.

Required RBAC role on the storage account '$StorageAccountName':
  - Storage Blob Data Reader (recommended)
  - Storage Blob Data Contributor
  - Storage Blob Data Owner

To assign the role, run:
  `$user = Get-AzADUser -UserPrincipalName (Get-AzContext).Account.Id
  New-AzRoleAssignment -ObjectId `$user.Id -RoleDefinitionName 'Storage Blob Data Reader' -Scope '/subscriptions/<subscription-id>/resourceGroups/$ResourceGroupName/providers/Microsoft.Storage/storageAccounts/$StorageAccountName'

Current user: $((Get-AzContext).Account.Id)
Error: $($_.Exception.Message)
"@ -ErrorAction Stop
    }
    else {
        Write-Error "Failed to list blobs: $($_.Exception.Message)" -ErrorAction Stop
    }
}

# Filter blobs by date/time if specified
if ($StartDate -or $EndDate) {
    $blobs = $allBlobs | Where-Object {
        $include = $true
        
        # Try to extract date and time from blob path (format: y=2025/m=12/d=20/h=15/m=30/)
        if ($_.Name -match 'y=(\d{4})/m=(\d{2})/d=(\d{2})/h=(\d{2})/m=(\d{2})') {
            try {
                # Extract date and time components
                $year = $Matches[1]
                $month = $Matches[2]
                $day = $Matches[3]
                $hour = $Matches[4]
                $minute = $Matches[5]
                
                $blobDateTime = [DateTime]::ParseExact("$year-$month-$day $hour`:$minute", "yyyy-MM-dd HH:mm", $null)
                
                Write-Verbose "Blob: $($_.Name) -> DateTime: $blobDateTime"
                
                # Blob directory time represents start of a time range (typically 1 hour for PT1H.json)
                # Include blob if its time range overlaps with the requested range
                $blobEndTime = $blobDateTime.AddHours(1)
                
                # Overlap check: blob range [blobDateTime, blobEndTime) overlaps with [StartDate, EndDate]
                # Overlap exists if: blobDateTime < EndDate AND blobEndTime > StartDate
                if ($StartDate -and $blobEndTime -le $StartDate) { 
                    Write-Verbose "  Excluding: blob end time ($blobEndTime) <= StartDate ($StartDate)"
                    $include = $false 
                }
                if ($EndDate -and $blobDateTime -gt $EndDate) { 
                    Write-Verbose "  Excluding: blob start time ($blobDateTime) > EndDate ($EndDate)"
                    $include = $false 
                }
                if ($include) {
                    Write-Verbose "  Including blob (covers $blobDateTime to $blobEndTime)"
                }
            }
            catch {
                # If parsing fails, fall back to LastModified
                if ($StartDate -and $_.LastModified -lt $StartDate) { $include = $false }
                if ($EndDate -and $_.LastModified -gt $EndDate) { $include = $false }
            }
        }
        elseif ($_.Name -match 'y=(\d{4})/m=(\d{2})/d=(\d{2})') {
            # Date only in path
            try {
                $blobDate = [DateTime]::ParseExact("$($Matches[1])-$($Matches[2])-$($Matches[3])", "yyyy-MM-dd", $null)
                if ($StartDate -and $blobDate -lt $StartDate.Date) { $include = $false }
                if ($EndDate -and $blobDate.Date -gt $EndDate.Date) { $include = $false }
            }
            catch {
                if ($StartDate -and $_.LastModified -lt $StartDate) { $include = $false }
                if ($EndDate -and $_.LastModified -gt $EndDate) { $include = $false }
            }
        }
        else {
            # Use LastModified if date not in path
            if ($StartDate -and $_.LastModified -lt $StartDate) { $include = $false }
            if ($EndDate -and $_.LastModified -gt $EndDate) { $include = $false }
        }
        
        $include
    }
    
    Write-Verbose "Filtered $($allBlobs.Count) blobs to $($blobs.Count) based on date/time range"
}
else {
    $blobs = $allBlobs
}

# Warn if blob count exceeds MaxBlobs limit
if ($blobs.Count -gt $MaxBlobs) {
    Write-Warning "Found $($blobs.Count) blobs, but only processing the first $MaxBlobs. To process more blobs, specify -MaxBlobs parameter (e.g., -MaxBlobs $($blobs.Count))."
}

$blobs = $blobs | Select-Object -First $MaxBlobs

if (-not $blobs) {
    Write-Output "No blobs found in container $ContainerName with prefix '$Prefix' for the specified date range."
    return
}

$results = @()

foreach ($b in $blobs) {
    $blobName = $b.Name
    Write-Verbose "Processing blob: $blobName"

    $tempBase = Join-Path -Path $env:TEMP -ChildPath ([IO.Path]::GetFileNameWithoutExtension([IO.Path]::GetRandomFileName()))
    $downloadPath = "$tempBase.download"

    try {
        Get-AzStorageBlobContent -Blob $blobName -Container $ContainerName -Destination $downloadPath -Context $ctx -Force -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Warning "Failed to download blob $blobName - $($_.Exception.Message)"
        continue
    }

    $content = $null
    try {
        $content = Get-Content -Raw -Encoding UTF8 $downloadPath
    }
    catch {
        Write-Warning "Failed to read $blobName - $($_.Exception.Message)"
        Remove-Item -Force $downloadPath -ErrorAction SilentlyContinue
        continue
    }

    Remove-Item -Force $downloadPath -ErrorAction SilentlyContinue

    if (-not $content) { continue }

    try {
        $json = $content | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        Write-Warning "ConvertFrom-Json failed for $blobName - $($_.Exception.Message)"
        continue
    }

    # VNet Flow Logs structure: { "records": [ { "time": "...", "flowRecords": [ {...} ] } ] }
    $records = $null
    if ($json -is [System.Array] -and $json.Count -gt 0 -and $json[0].PSObject.Properties.Match('records')) {
        $records = @()
        foreach ($item in $json) { if ($item.records) { $records += $item.records } }
    }
    elseif ($json.PSObject.Properties.Name -contains 'records') {
        $records = $json.records
    }
    elseif ($json.records) {
        $records = $json.records
    }
    else {
        $records = @($json)
    }

    foreach ($rec in $records) {
        $recTime = $rec.time
        $targetResourceID = $rec.targetResourceID
        $macAddress = $rec.macAddress
        
        # VNet Flow Logs structure: flowRecords.flows[].flowGroups[].flowTuples[]
        if ($rec.flowRecords -and $rec.flowRecords.flows) {
            foreach ($flow in $rec.flowRecords.flows) {
                $aclID = $flow.aclID
                
                foreach ($flowGroup in $flow.flowGroups) {
                    $rule = $flowGroup.rule
                    
                    foreach ($tuple in $flowGroup.flowTuples) {
                        # Parse flowTuple: timestamp,srcIP,destIP,srcPort,destPort,protocol,direction,flowState,encryptionStatus,packetsStoD,bytesStoD,packetsDtoS,bytesDtoS
                        $parts = $tuple -split ','
                        
                        if ($parts.Count -ge 9) {
                            $timestamp = $null
                            if ($parts[0]) {
                                try {
                                    # Convert Unix timestamp (milliseconds) to DateTime
                                    $timestamp = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$parts[0]).DateTime
                                } catch {
                                    $timestamp = $parts[0]
                                }
                            }
                            
                            # Map protocol number to name
                            $protocolName = switch ($parts[5]) {
                                '6' { 'TCP' }
                                '17' { 'UDP' }
                                '1' { 'ICMP' }
                                default { $parts[5] }
                            }
                            
                            # Map direction
                            $direction = switch ($parts[6]) {
                                'I' { 'Inbound' }
                                'O' { 'Outbound' }
                                default { $parts[6] }
                            }
                            
                            # Map flow state
                            $flowState = switch ($parts[7]) {
                                'B' { 'Begin' }
                                'C' { 'Continuing' }
                                'E' { 'End' }
                                'D' { 'Denied' }
                                default { $parts[7] }
                            }
                            
                            # Apply record-level date/time filtering
                            $includeRecord = $true
                            if ($timestamp -is [DateTime]) {
                                if ($StartDate -and $timestamp -lt $StartDate) { $includeRecord = $false }
                                if ($EndDate -and $timestamp -gt $EndDate) { $includeRecord = $false }
                            }
                            
                            if ($includeRecord) {
                                $obj = [PSCustomObject]@{
                                    Blob = $blobName
                                    RecordTime = $recTime
                                    FlowTime = $timestamp
                                    SourceIP = $parts[1]
                                    DestinationIP = $parts[2]
                                    SourcePort = if ($parts[3]) { [int]$parts[3] } else { $null }
                                    DestinationPort = if ($parts[4]) { [int]$parts[4] } else { $null }
                                    Protocol = $protocolName
                                    FlowDirection = $direction
                                    FlowState = $flowState
                                    EncryptionStatus = if ($parts.Count -gt 8) { $parts[8] } else { $null }
                                    PacketsStoD = if ($parts.Count -gt 9 -and $parts[9]) { [long]$parts[9] } else { $null }
                                    BytesStoD = if ($parts.Count -gt 10 -and $parts[10]) { [long]$parts[10] } else { $null }
                                    PacketsDtoS = if ($parts.Count -gt 11 -and $parts[11]) { [long]$parts[11] } else { $null }
                                    BytesDtoS = if ($parts.Count -gt 12 -and $parts[12]) { [long]$parts[12] } else { $null }
                                    Rule = $rule
                                    ACLID = $aclID
                                    MACAddress = $macAddress
                                    TargetResourceID = $targetResourceID
                                }
                                $results += $obj
                            }
                        }
                    }
                }
            }
        }
        else {
            Write-Warning "No flowRecords.flows found in blob $blobName - skipping record"
        }
    }
}

if ($results.Count -eq 0) {
    Write-Output "No flow records parsed from blobs."
    return
}

Write-Output "Found $($results.Count) flow records."

# Prepare data for display
$tableColumns = 'RecordTime','FlowTime','SourceIP','DestinationIP','SourcePort','DestinationPort','Protocol','FlowDirection','FlowState','EncryptionStatus','PacketsStoD','BytesStoD','PacketsDtoS','BytesDtoS','Rule','ACLID','MACAddress','TargetResourceID','Blob'
$displayData = $results | Select-Object $tableColumns | Sort-Object RecordTime,FlowTime -Descending

# Auto-generate CSV filename if not specified
if (-not $OutputCsv) {
    $OutputCsv = "vnet-flow-logs-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
}

# Always export all results to CSV automatically
try {
    $displayData | Export-Csv -Path $OutputCsv -NoTypeInformation -Force
    Write-Output "Exported all $($results.Count) results to $OutputCsv"
}
catch {
    Write-Warning "Failed to export CSV - $($_.Exception.Message)"
}

# Show in GridView with PassThru to allow additional filtered export
Write-Output "Opening GridView... Select rows and click OK to export filtered results, or Cancel to view only."
$selectedData = $displayData | Out-GridView -Title "VNet Flow Logs - $($results.Count) records (all results saved to $OutputCsv)" -PassThru

# If user selected specific data in GridView, offer to export filtered results
if ($selectedData -and $selectedData.Count -gt 0 -and $selectedData.Count -ne $displayData.Count) {
    Write-Output "`nYou selected $($selectedData.Count) record(s)."
    
    Add-Type -AssemblyName System.Windows.Forms
    $saveDialog = New-Object System.Windows.Forms.SaveFileDialog
    $saveDialog.Filter = "CSV files (*.csv)|*.csv|All files (*.*)|*.*"
    $saveDialog.Title = "Export Selected Records to CSV"
    $saveDialog.FileName = "vnet-flow-logs-filtered-$(Get-Date -Format 'yyyyMMdd-HHmmss').csv"
    
    if ($saveDialog.ShowDialog() -eq 'OK') {
        try {
            $selectedData | Export-Csv -Path $saveDialog.FileName -NoTypeInformation -Force
            Write-Output "Exported $($selectedData.Count) selected record(s) to $($saveDialog.FileName)"
        }
        catch {
            Write-Warning "Failed to export selected data - $($_.Exception.Message)"
        }
    }
    else {
        Write-Output "Filtered export cancelled."
    }
}
