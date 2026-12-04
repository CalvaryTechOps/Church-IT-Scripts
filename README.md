# Church IT Scripts

Scripts for everyday IT admin work at a church or small nonprofit. Most are for Microsoft Entra ID and Microsoft 365; some are for managing Mac and Windows computers.

## Folders

Each folder holds the scripts for one platform:

| Folder | What's in it |
| --- | --- |
| [Entra](Entra/) | Microsoft Entra ID (Azure AD) users and groups |

## Scripts

| Script | What it does |
| --- | --- |
| [Entra/Set-EntraJobTitles.ps1](Entra/Set-EntraJobTitles.ps1) | Sets users' job titles in Entra ID from a CSV file |
| [Entra/Set-EntraManagers.ps1](Entra/Set-EntraManagers.ps1) | Sets users' managers in Entra ID from a CSV file |

## Before you run a script

- **Read it first.** Each script has help at the top that says what it changes and what it needs. In PowerShell you can also run `Get-Help ./Entra/Set-EntraManagers.ps1 -Full`.
- **Preview first.** Scripts that change things only preview by default. Add `-Apply` to make the changes, after the preview looks right.
- **Check the log.** Scripts that change things write a log CSV of what they did.
- **Use PowerShell 7.** The PowerShell scripts are written for [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell), which runs on Windows, macOS and Linux.
- **Install the modules a script needs.** Each script's help lists them. The Entra scripts use the Microsoft Graph PowerShell SDK, for example:

  ```powershell
  Install-Module Microsoft.Graph.Users -Scope CurrentUser
  ```

## Example: set managers from a CSV

Make a CSV with these columns:

```csv
UserName,UserUPN,ManagerName,ManagerUPN
Jane Doe,jane.doe@example.org,Sam Smith,sam.smith@example.org
Alex Lee,alex.lee@example.org,Sam Smith,sam.smith@example.org
```

Then preview, and apply when the preview looks right:

```powershell
./Entra/Set-EntraManagers.ps1 -CsvPath ./ManagerChanges.csv          # preview only
./Entra/Set-EntraManagers.ps1 -CsvPath ./ManagerChanges.csv -Apply   # make the changes
```

## Example: set job titles from a CSV

Make a CSV with these columns:

```csv
UserName,UserUPN,JobTitle
Jane Doe,jane.doe@example.org,Office Manager
Alex Lee,alex.lee@example.org,Youth Pastor
```

To build this CSV from an HR export and a list of your Entra users, see the sample AI prompt in the script's comments.

Then preview, and apply when the preview looks right:

```powershell
./Entra/Set-EntraJobTitles.ps1 -CsvPath ./JobTitles.csv          # preview only
./Entra/Set-EntraJobTitles.ps1 -CsvPath ./JobTitles.csv -Apply   # make the changes
```

## No warranty

These scripts are shared as-is, with no warranty. Test them on a few accounts, or in a test tenant, before running them on everyone.

## License

[MIT](LICENSE): you're free to use, change and share these scripts.
