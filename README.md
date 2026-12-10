# FileZilla Server Log Analyzer

A single file PowerShell script (`fzlog-downloads.ps1`) that reads
**FileZilla Server 1.12.x** log files and tells you **who downloaded what,
when** reported by login name, not IP plus login activity (successful and
failed) grouped into sections.

- Downloads are counted **only when the transfer completed** (`226` response).
  Failed attempts (`550` not found, `426` transfer failed, ...) are reported
  in their own section, not counted as downloads.
- Each `RETR` line in the log is one download command from the client; the
  script pairs it with the server's response and records the login name,
  file, time, session number, and result.
- The live `filezilla-server.log` can be read while the server is running
  (shared read), as can daily rotated log files.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+ (no modules, no internet).
- FileZilla Server logging enabled (Server settings → Logging).
  Log files look like `filezilla-server.log` and
  `filezilla-server.2025-01-05.log`.

## Usage

```powershell
.\fzlog-downloads.ps1                          # scans 'C:\Program Files\FileZilla Server\logs'
.\fzlog-downloads.ps1 -Path 'D:\fzs\logs'      # any folder, single .log file, or the live log
.\fzlog-downloads.ps1 -User 'userA'            # filter by login name (wildcards OK: 'user*')
.\fzlog-downloads.ps1 -From 2025-01-05 -To 2025-01-31
.\fzlog-downloads.ps1 -Detail                  # per-day, one line per download event
.\fzlog-downloads.ps1 -NoLogins                # downloads only, hide login sections
.\fzlog-downloads.ps1 -Csv report.csv          # export every report event (downloads + logins) to CSV; no console report
.\fzlog-downloads.ps1 -NoColor                # plain text output, no console colours
```

All filters can be combined. The script always prints a help footer listing
the filters.

## Output (default = sectioned summary)

```
FileZilla Server Logs Report - 'D:\fzs\logs' - 31 log file(s), days 2025-01-01 to 2025-01-31, times local (log is UTC)

[DOWNLOADS] 6 successful download(s)
  User userA:
    report_2025-01.zip: 2 completed download(s) (2x on 2025-01-15)
    backup_2025-01.zip: 1 completed download(s) (1x on 2025-01-31)
  User userB:
    data_export.zip: 3 completed download(s) (1x on 2025-01-05, 2x on 2025-01-06)

[FAILED DOWNLOAD ATTEMPTS] 2  (not counted as downloads)
  userA tried report_2025-02.zip: 2 (1x on 2025-01-20, 1x on 2025-01-21) => 2x not found

[SUCCESSFUL LOGINS] 47 session(s)
  userA: 31x from 203.0.113.25  on 2025-01-02..2025-01-31
  userB: 16x from 198.51.100.7  on 2025-01-05, 2025-01-06

[FAILED LOGIN ATTEMPTS] 23
  (no username): 14x from 203.0.113.99 (+9 more)
  anonymous: 6x from 198.51.100.12
  admin: 3x from 192.0.2.10

TOTAL: 6 completed downloads, userA, userB downloaded files, userA, userB logged in successfully, 23 failed login attempts, 2 failed download attempts
```

`-Detail` switches to a per-day view: for each day, login activity, then one
line per download event (local time, user, file, result, session number).

Sorting: files inside `[DOWNLOADS]` are newest-first by most recent download
day; login entries are sorted by count descending, ties by name.

## Colours

Console output is colour coded (works in Windows PowerShell 5.1, PowerShell
7+, Windows Terminal, and most classic consoles):

- header line and `== day ==` headings: cyan
- `[DOWNLOADS]` / `[SUCCESSFUL LOGINS]` headings and successful events: green
- `[FAILED DOWNLOAD ATTEMPTS]` / `[FAILED LOGIN ATTEMPTS]` headings and
  failed events: red
- `TOTAL` line: yellow on dark blue
- help footer: dark grey

The palette lives in one `Say` helper (foreground + background per line), so
it is easy to change. `Write-Host` colours are stripped when output is
redirected to a file, and `-NoColor` turns colours off explicitly — use it
when piping into `Select-String`, log files, or narrow terminals.

## Notes

- Log timestamps are **UTC**; times are displayed in your local time zone.
  Days are grouped by the UTC date as it appears in the log.
- Login names appear in the log only after a successful login; download
  events from unauthenticated sessions show as `(unauthenticated)`.
- Session numbers restart per log file. A new session number means a new
  client connection, repeated downloads of the same file on one day are
  separate connections, not one resumed transfer.
- The CSV export mirrors the report: every filtered event, downloads (OK and
  failed) plus successful/failed login events, with a `type` column and
  columns day, TimeLocal, user, IP, session, file, result. Logins are
  excluded when `-NoLogins` is used.
- With `-Csv`, the console report is **not** printed: the script writes the
  file, prints `CSV written to: report.csv`, shows the help footer, and exits.
- The header prints `days X to Y` for the **days that actually contain
  events** after filtering. If `-To` asks for a date later than the newest
  log data, the range ends at the last day with data, and the header appends
  `(filter applied: -From to -To)` so the requested window is visible.
- Writing the CSV to a file that is open in Excel fails with a file-lock
  error from `Export-Csv`; close the file or pick a new name.

## Log format handled

```
2025-01-05T00:00:02.017Z >> [FTP Session 896 203.0.113.25 userA] USER userA
2025-01-05T00:00:02.200Z << [FTP Session 896 203.0.113.25 userA] 230 Login successful.
2025-01-05T00:01:02.017Z >> [FTP Session 896 203.0.113.25 userA] RETR report_2025-01.zip
2025-01-05T00:02:12.500Z << [FTP Session 896 203.0.113.25 userA] 226 Operation successful
```

`>>` is a client command, `<<` is a server response, `==` is a server event.
Response codes: `230` login OK, `530` login failed, `226` transfer complete,
`550` not found, `425` no data connection, `426` transfer failed.
