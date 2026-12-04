# Church IT Scripts

A public library of IT admin scripts, posted on GitHub. Mostly Microsoft Entra ID and Microsoft 365, plus some local macOS and Windows scripts.

## Keep private data out

Everything in this repo is public. Nothing may identify the organization that wrote these scripts or the people in it. This applies to scripts, comments, help text, examples, sample files, the README, commit messages and file names.

The one exception is the copyright line in `LICENSE`, which names the team that hosts the GitHub repo. Leave it as it is, and don't repeat that name (or the repo's URL) anywhere else.

Never include:

- The organization's name, abbreviation, city, or anything that hints at it
- Domain names, email addresses or UPNs from the real tenant
- Names of staff, volunteers or members
- Computer names, server names, printer names, share paths, SSIDs
- Tenant IDs, app (client) IDs, object IDs, subscription IDs, group or site names
- IP addresses, MAC addresses, serial numbers, asset tags
- Passwords, secrets, certificates, API keys, tokens, license keys
- Local paths that contain a username (such as `/Users/<name>/...` or `C:\Users\<name>\...`)
- Output, logs or CSVs from real runs, and data returned by connected tools (Entra, Microsoft 365, etc.)

Use these placeholders instead:

| Kind | Placeholder |
| --- | --- |
| Domain | `example.org` (or `example.com`, `example.net`) |
| Email / UPN | `jane.doe@example.org`, `sam.smith@example.org` |
| People | Jane Doe, Sam Smith, Alex Lee |
| Organization | Example Church |
| Computer | `OFFICE-PC01`, `STAFF-MAC01` |
| IDs | `00000000-0000-0000-0000-000000000000` |
| IP address | `192.0.2.10` (reserved for documentation) |
| Paths | `./ManagerChanges.csv`, `$HOME/...`, `~/...` |

Scripts must take tenant-specific values (domains, group names, IDs) as parameters, never hard-code them.

Before finishing any change, search the files you touched for real names, domains, emails and IDs. If the user pastes real data to explain a problem, use it only to understand the problem, and write placeholders into the repo.

## Layout

- One folder per platform, one level deep: `Entra/`, and later folders such as `Exchange/`, `Intune/`, `SharePoint/`, `Teams/`, `macOS/`, `Windows/`. No subfolders.
- Script names use PowerShell Verb-Noun form (`Set-EntraManagers.ps1`). Shell scripts use lowercase with hyphens (`reset-printer.sh`).
- When adding, renaming or removing a script or folder, update both tables in `README.md`.

## Script conventions

Follow `Entra/Set-EntraManagers.ps1`:

- Comment-based help at the top: synopsis, description, parameters, examples, and required modules and permissions in `.NOTES`.
- Scripts that change anything preview by default and change things only with `-Apply`.
- Check inputs before signing in or changing anything.
- Ask for the least Graph permission the mode needs (read-only scopes when previewing).
- Write a log CSV of what was done, and print a summary.
- Written for PowerShell 7.
