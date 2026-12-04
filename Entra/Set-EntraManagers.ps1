<#
.SYNOPSIS
  Sets Entra ID managers from a CSV file, for users with or without a manager already.

.DESCRIPTION
  Preview by default: nothing changes unless you add -Apply.

  The CSV needs these columns (any other columns are ignored):
    UserName,UserUPN,ManagerName,ManagerUPN
  People are matched by UPN. UserName and ManagerName are only used in the output and log.

  For each row it:
    - skips the row if a UPN is blank, the user appears more than once in the CSV,
      or the user would be their own manager
    - looks up the user and the new manager by UPN, skipping and logging either one if not found or disabled
    - skips users synced from on-premises AD (the manager must be set there instead)
    - reads the user's current manager, if any, and logs it as the old manager
    - marks the row Unchanged if the user already has the new manager
    - otherwise sets the new manager, replacing any old one (only with -Apply)

  It writes a log CSV beside the input CSV (or at -LogPath) and prints a summary.
  Log columns: User, UserUPN, OldManager, OldManagerUPN, NewManager, NewManagerUPN, Result, Detail

  Results:
    Set        the manager was set or changed
    Would set  preview only: the manager would be set or changed
    Unchanged  the user already has this manager
    Skipped    the row was not processed; Detail says why
    Failed     Microsoft Graph refused the change; Detail has the error

.PARAMETER CsvPath
  Path to the CSV file of manager changes.

.PARAMETER Apply
  Make the changes. Without it, the script only previews.

.PARAMETER LogPath
  Where to write the log CSV. Defaults to <csv name>-<PREVIEW|APPLY>-<timestamp>-log.csv beside the input CSV.

.EXAMPLE
  ./Set-EntraManagers.ps1 -CsvPath ./ManagerChanges.csv           # preview only
  ./Set-EntraManagers.ps1 -CsvPath ./ManagerChanges.csv -Apply    # make the changes

.NOTES
  Needs the Microsoft.Graph.Users module:  Install-Module Microsoft.Graph.Users -Scope CurrentUser
  Signing in with -Apply needs the User.ReadWrite.All permission and an account allowed to edit users.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$CsvPath,

    [switch]$Apply,

    [string]$LogPath
)

$ErrorActionPreference = 'Stop'

# ---------- Read and check the CSV before signing in ----------
if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) { throw "CSV file not found: $CsvPath" }
$CsvPath = (Resolve-Path -LiteralPath $CsvPath).Path

$required = 'UserName', 'UserUPN', 'ManagerName', 'ManagerUPN'
$rows = @(Import-Csv -LiteralPath $CsvPath)
if ($rows.Count -eq 0) { throw "CSV file has no data rows: $CsvPath" }

$missing = @($required | Where-Object { $rows[0].PSObject.Properties.Name -notcontains $_ })
if ($missing.Count) { throw "CSV is missing column(s): $($missing -join ', '). Expected columns: $($required -join ',')" }

# Trim stray spaces and drop fully blank lines
foreach ($r in $rows) { foreach ($c in $required) { $r.$c = "$($r.$c)".Trim() } }
$rows = @($rows | Where-Object { $_.UserName -or $_.UserUPN -or $_.ManagerName -or $_.ManagerUPN })
if ($rows.Count -eq 0) { throw "CSV file has no data rows: $CsvPath" }

# Users listed more than once (case-insensitive) are skipped, since the intended manager is ambiguous
$duplicates = @{}
$rows | Where-Object UserUPN | Group-Object UserUPN | Where-Object Count -gt 1 |
    ForEach-Object { $duplicates[$_.Name.ToLower()] = $_.Count }

$mode = if ($Apply) { 'APPLY' } else { 'PREVIEW' }
if (-not $LogPath) {
    $stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'
    $base    = [IO.Path]::GetFileNameWithoutExtension($CsvPath)
    $LogPath = Join-Path (Split-Path -Parent $CsvPath) "$base-$mode-$stamp-log.csv"
}

# ---------- Sign in ----------
$scope = if ($Apply) { 'User.ReadWrite.All' } else { 'User.Read.All' }
Connect-MgGraph -Scopes $scope -NoWelcome

Write-Host "Mode: $mode ($($rows.Count) rows from $CsvPath)" -ForegroundColor Cyan
if (-not $Apply) { Write-Host 'Nothing will be changed. Run again with -Apply to set managers.' -ForegroundColor Yellow }

# ---------- Helpers ----------
$notFound = 'Request_ResourceNotFound|ResourceNotFound|does not exist'
$props    = 'id,displayName,userPrincipalName,accountEnabled,onPremisesSyncEnabled'
$cache    = @{}

# Returns @{ User = <user or $null>; Error = <$null, 'not found', or 'lookup failed: ...'> }
function Get-EntraUser([string]$upn) {
    $key = $upn.ToLower()
    if (-not $cache.ContainsKey($key)) {
        try {
            $cache[$key] = @{ User = (Get-MgUser -UserId $upn -Property $props -ErrorAction Stop); Error = $null }
        }
        catch {
            $msg = $_.Exception.Message
            $err = if ($msg -match $notFound) { 'not found' } else { "lookup failed: $msg" }
            $cache[$key] = @{ User = $null; Error = $err }
        }
    }
    return $cache[$key]
}

# ---------- Process rows ----------
$log = foreach ($r in $rows) {
    $result = [ordered]@{
        User          = $r.UserName
        UserUPN       = $r.UserUPN
        OldManager    = ''
        OldManagerUPN = ''
        NewManager    = $r.ManagerName
        NewManagerUPN = $r.ManagerUPN
        Result        = ''
        Detail        = ''
    }

    # Checks that need no lookups
    if (-not $r.UserUPN) {
        $result.Result = 'Skipped'; $result.Detail = 'No UserUPN given'
    }
    elseif (-not $r.ManagerUPN) {
        $result.Result = 'Skipped'; $result.Detail = 'No ManagerUPN given'
    }
    elseif ($duplicates.ContainsKey($r.UserUPN.ToLower())) {
        $result.Result = 'Skipped'; $result.Detail = "User is listed $($duplicates[$r.UserUPN.ToLower()]) times in the CSV"
    }
    elseif ($r.UserUPN -eq $r.ManagerUPN) {
        $result.Result = 'Skipped'; $result.Detail = 'User and manager are the same person'
    }
    else {
        $u    = Get-EntraUser $r.UserUPN
        $m    = Get-EntraUser $r.ManagerUPN
        $user = $u.User
        $mgr  = $m.User

        # Read the current manager whenever the user exists, so the log shows it even on skipped rows
        $current = $null; $checkError = $null
        if ($user) {
            try { $current = Get-MgUserManager -UserId $user.Id -ErrorAction Stop }
            catch {
                # 'Not found' just means no manager is set; anything else means we couldn't check
                if ($_.Exception.Message -notmatch $notFound) { $checkError = $_.Exception.Message }
            }
            if ($current) {
                $result.OldManager    = $current.AdditionalProperties['displayName']
                $result.OldManagerUPN = $current.AdditionalProperties['userPrincipalName']
            }
        }

        if (-not $user)                      { $result.Result = 'Skipped'; $result.Detail = "User $($u.Error)" }
        elseif (-not $user.AccountEnabled)   { $result.Result = 'Skipped'; $result.Detail = 'User is disabled' }
        elseif ($user.OnPremisesSyncEnabled) { $result.Result = 'Skipped'; $result.Detail = 'User is synced from on-prem AD; set manager there' }
        elseif (-not $mgr)                   { $result.Result = 'Skipped'; $result.Detail = "Manager $($m.Error)" }
        elseif (-not $mgr.AccountEnabled)    { $result.Result = 'Skipped'; $result.Detail = 'Manager is disabled' }
        elseif ($user.Id -eq $mgr.Id)        { $result.Result = 'Skipped'; $result.Detail = 'User and manager are the same account' }
        elseif ($checkError)                 { $result.Result = 'Skipped'; $result.Detail = "Couldn't check current manager: $checkError" }
        elseif ($current -and $current.Id -eq $mgr.Id) {
            $result.Result = 'Unchanged'; $result.Detail = 'Already has this manager'
        }
        else {
            $change = if ($current) { "Replaces $($result.OldManagerUPN)" } else { 'No previous manager' }
            if (-not $Apply) {
                $result.Result = 'Would set'; $result.Detail = $change
            }
            else {
                try {
                    Set-MgUserManagerByRef -UserId $user.Id -ErrorAction Stop -BodyParameter @{
                        '@odata.id' = "https://graph.microsoft.com/v1.0/users/$($mgr.Id)"
                    }
                    $result.Result = 'Set'; $result.Detail = $change
                }
                catch {
                    $result.Result = 'Failed'; $result.Detail = $_.Exception.Message
                }
            }
        }
    }

    $old   = if ($result.OldManager) { $result.OldManager } else { '(none)' }
    $color = switch ($result.Result) { 'Set' {'Green'} 'Would set' {'Gray'} 'Unchanged' {'DarkGray'} 'Failed' {'Red'} default {'Yellow'} }
    Write-Host ("{0,-10} {1}: {2} -> {3}  {4}" -f $result.Result, $r.UserName, $old, $r.ManagerName, $result.Detail) -ForegroundColor $color
    [pscustomobject]$result
}

# ---------- Log and summary ----------
$log | Export-Csv -LiteralPath $LogPath -NoTypeInformation

Write-Host ''
Write-Host 'Summary' -ForegroundColor Cyan
$log | Group-Object Result | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) }
Write-Host "Log: $LogPath"
