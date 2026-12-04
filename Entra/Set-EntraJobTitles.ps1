<#
.SYNOPSIS
  Sets Entra ID job titles from a CSV file.

.DESCRIPTION
  Preview by default: nothing changes unless you add -Apply.

  The CSV needs these columns (any other columns are ignored):
    UserName,UserUPN,JobTitle
  People are matched by UPN. UserName is only used in the output and log.

  For each row it:
    - skips the row if UserUPN or JobTitle is blank, the user appears more than once in the CSV,
      or the job title is longer than Entra allows (128 characters)
    - looks up the user by UPN, skipping and logging the user if not found or disabled
    - skips users synced from on-premises AD (the job title must be set there instead)
    - reads the user's current job title, if any, and logs it as the old title
    - marks the row Unchanged if the user already has the new title (exact match, including case)
    - otherwise sets the new title, replacing any old one (only with -Apply)

  A blank JobTitle is skipped, never used to clear a title.

  It writes a log CSV beside the input CSV (or at -LogPath) and prints a summary.
  Log columns: User, UserUPN, OldTitle, NewTitle, Result, Detail

  Results:
    Set        the job title was set or changed
    Would set  preview only: the job title would be set or changed
    Unchanged  the user already has this job title
    Skipped    the row was not processed; Detail says why
    Failed     Microsoft Graph refused the change; Detail has the error

.PARAMETER CsvPath
  Path to the CSV file of job title changes.

.PARAMETER Apply
  Make the changes. Without it, the script only previews.

.PARAMETER LogPath
  Where to write the log CSV. Defaults to <csv name>-<PREVIEW|APPLY>-<timestamp>-log.csv beside the input CSV.

.EXAMPLE
  ./Set-EntraJobTitles.ps1 -CsvPath ./JobTitles.csv           # preview only
  ./Set-EntraJobTitles.ps1 -CsvPath ./JobTitles.csv -Apply    # make the changes

.NOTES
  Needs the Microsoft.Graph.Users module:  Install-Module Microsoft.Graph.Users -Scope CurrentUser
  Signing in with -Apply needs the User.ReadWrite.All permission and an account allowed to edit users.
  To build the CSV with an AI assistant, see the sample prompt in the comment below the parameters.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$CsvPath,

    [switch]$Apply,

    [string]$LogPath
)

<# ---------- Building the CSV with an AI assistant ----------
  If you have two lists, you can ask an AI assistant to build the CSV:
    1. The titles you want, such as an HR or payroll export (often in ALL CAPS)
    2. The current Entra users with their UPNs and job titles, from a Microsoft 365 or Entra
       connector, an uploaded spreadsheet, or pasted text
  Use an AI tool your organization allows for staff data. Give it both lists, then this prompt.

  The CSV it returns has extra columns (CurrentTitle, TitleCheck, Notes) for your review. This
  script ignores them. Open the CSV in a spreadsheet, filter on TitleCheck, delete the rows you
  don't want to change (for example Similar titles that already say the same thing), and check
  the Notes. Then run this script without -Apply and read the preview.

  ----- Sample prompt -----
  I've given you two lists:
    1. The source list: each person's correct job title.
    2. The Entra list: each user's display name, UPN (sign-in email) and current job title.

  Make a CSV for a script that sets job titles in Entra ID, with these columns in this order:
    UserName,UserUPN,JobTitle,CurrentTitle,TitleCheck,Notes

  Matching people:
  - Match each person in the source list to one Entra user. Use the email or UPN if the source
    list has one; otherwise match on name, allowing for nicknames, middle names and
    "Last, First" order.
  - Take UserName and UserUPN from the Entra list.
  - If a match is uncertain, include the row and say why in Notes.
  - Leave out anyone you can't match, or who could be more than one Entra user, and list them
    after the CSV instead. Include each user only once.

  The new title (JobTitle):
  - Start from the source list's title and make it easy to read: Title Case instead of
    ALL CAPS, with short words such as "of", "and", "for" and "the" in lowercase unless first.
  - Keep acronyms in capitals (IT, HR, AV, CFO). Spell out an abbreviation only when its
    meaning is certain (Asst to Assistant, Dir to Director, Mgr to Manager).
  - Don't otherwise reword a title, add words or guess. Remove extra spaces.
  - Keep each title to 128 characters or fewer.

  Comparing titles:
  - CurrentTitle is the user's current title from the Entra list, or blank if they have none.
  - Set TitleCheck to exactly one of:
      Same       JobTitle is exactly the same as CurrentTitle
      Format     the same words, differing only in capitals, spacing or punctuation
      Similar    probably the same role said a different way, such as an abbreviation,
                 different word order, "&" for "and", or "Worship Director" for
                 "Director of Worship"
      Different  a different title
      New        the user has no current title
  - For Similar and Different rows, say in a few words in Notes what differs.
  - Keep every matched row, whatever its TitleCheck. I'll decide which to drop.

  Give me the CSV in a code block, then the people you left out and why, then a count of
  rows for each TitleCheck value.
  ----- End of prompt -----

  Check every row before you run with -Apply: an AI assistant can match the wrong person or
  change what a title means.
#>

$ErrorActionPreference = 'Stop'

# ---------- Read and check the CSV before signing in ----------
if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) { throw "CSV file not found: $CsvPath" }
$CsvPath = (Resolve-Path -LiteralPath $CsvPath).Path

$required = 'UserName', 'UserUPN', 'JobTitle'
$rows = @(Import-Csv -LiteralPath $CsvPath)
if ($rows.Count -eq 0) { throw "CSV file has no data rows: $CsvPath" }

$missing = @($required | Where-Object { $rows[0].PSObject.Properties.Name -notcontains $_ })
if ($missing.Count) { throw "CSV is missing column(s): $($missing -join ', '). Expected columns: $($required -join ',')" }

# Trim stray spaces and drop fully blank lines
foreach ($r in $rows) { foreach ($c in $required) { $r.$c = "$($r.$c)".Trim() } }
$rows = @($rows | Where-Object { $_.UserName -or $_.UserUPN -or $_.JobTitle })
if ($rows.Count -eq 0) { throw "CSV file has no data rows: $CsvPath" }

# Users listed more than once (case-insensitive) are skipped, since the intended title is ambiguous
$duplicates = @{}
$rows | Where-Object UserUPN | Group-Object UserUPN | Where-Object Count -gt 1 |
    ForEach-Object { $duplicates[$_.Name.ToLower()] = $_.Count }

$maxTitleLength = 128   # Entra's limit for jobTitle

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
if (-not $Apply) { Write-Host 'Nothing will be changed. Run again with -Apply to set job titles.' -ForegroundColor Yellow }

# ---------- Helpers ----------
$notFound = 'Request_ResourceNotFound|ResourceNotFound|does not exist'
$props    = 'id,displayName,userPrincipalName,accountEnabled,onPremisesSyncEnabled,jobTitle'

# Returns @{ User = <user or $null>; Error = <$null, 'not found', or 'lookup failed: ...'> }
function Get-EntraUser([string]$upn) {
    try {
        return @{ User = (Get-MgUser -UserId $upn -Property $props -ErrorAction Stop); Error = $null }
    }
    catch {
        $msg = $_.Exception.Message
        $err = if ($msg -match $notFound) { 'not found' } else { "lookup failed: $msg" }
        return @{ User = $null; Error = $err }
    }
}

# ---------- Process rows ----------
$log = foreach ($r in $rows) {
    $result = [ordered]@{
        User     = $r.UserName
        UserUPN  = $r.UserUPN
        OldTitle = ''
        NewTitle = $r.JobTitle
        Result   = ''
        Detail   = ''
    }

    # Checks that need no lookups
    if (-not $r.UserUPN) {
        $result.Result = 'Skipped'; $result.Detail = 'No UserUPN given'
    }
    elseif (-not $r.JobTitle) {
        $result.Result = 'Skipped'; $result.Detail = 'No JobTitle given'
    }
    elseif ($duplicates.ContainsKey($r.UserUPN.ToLower())) {
        $result.Result = 'Skipped'; $result.Detail = "User is listed $($duplicates[$r.UserUPN.ToLower()]) times in the CSV"
    }
    elseif ($r.JobTitle.Length -gt $maxTitleLength) {
        $result.Result = 'Skipped'; $result.Detail = "JobTitle is $($r.JobTitle.Length) characters; the limit is $maxTitleLength"
    }
    else {
        $u    = Get-EntraUser $r.UserUPN
        $user = $u.User

        # Log the current title whenever the user exists, even on skipped rows
        if ($user) { $result.OldTitle = "$($user.JobTitle)" }

        if (-not $user)                      { $result.Result = 'Skipped'; $result.Detail = "User $($u.Error)" }
        elseif (-not $user.AccountEnabled)   { $result.Result = 'Skipped'; $result.Detail = 'User is disabled' }
        elseif ($user.OnPremisesSyncEnabled) { $result.Result = 'Skipped'; $result.Detail = 'User is synced from on-prem AD; set job title there' }
        elseif ($result.OldTitle -ceq $r.JobTitle) {
            $result.Result = 'Unchanged'; $result.Detail = 'Already has this job title'
        }
        else {
            $change = if ($result.OldTitle) { "Replaces '$($result.OldTitle)'" } else { 'No previous job title' }
            if (-not $Apply) {
                $result.Result = 'Would set'; $result.Detail = $change
            }
            else {
                try {
                    Update-MgUser -UserId $user.Id -JobTitle $r.JobTitle -ErrorAction Stop
                    $result.Result = 'Set'; $result.Detail = $change
                }
                catch {
                    $result.Result = 'Failed'; $result.Detail = $_.Exception.Message
                }
            }
        }
    }

    $old   = if ($result.OldTitle) { $result.OldTitle } else { '(none)' }
    $color = switch ($result.Result) { 'Set' {'Green'} 'Would set' {'Gray'} 'Unchanged' {'DarkGray'} 'Failed' {'Red'} default {'Yellow'} }
    Write-Host ("{0,-10} {1}: {2} -> {3}  {4}" -f $result.Result, $r.UserName, $old, $r.JobTitle, $result.Detail) -ForegroundColor $color
    [pscustomobject]$result
}

# ---------- Log and summary ----------
$log | Export-Csv -LiteralPath $LogPath -NoTypeInformation

Write-Host ''
Write-Host 'Summary' -ForegroundColor Cyan
$log | Group-Object Result | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) }
Write-Host "Log: $LogPath"
