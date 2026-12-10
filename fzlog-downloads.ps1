<#
.SYNOPSIS
  Analyzes FileZilla Server 1.12.x logs and reports, per day, which user
  (by login name) downloaded which files, with times and success/failure.

.DESCRIPTION
  Parses FileZilla Server log files (filezilla-server*.log), extracts FTP
  RETR (download) commands, pairs them with the server's response code
  (226 = OK, 550 = not found, 426 = transfer failed, ...) and groups the
  results by day, by user, by file.

  The live filezilla-server.log can be read even while the server has it
  open (shared read).

.EXAMPLE
  .\fzlog-downloads.ps1                                   # summary of 'C:\Program Files\FileZilla Server\logs'
  .\fzlog-downloads.ps1 -Path 'sample logs'               # summary of another folder
  .\fzlog-downloads.ps1 -Path 'sample logs' -User 'user*' -From 2025-01-05 -To 2025-01-10
  .\fzlog-downloads.ps1 -Detail                           # one line per download event
  .\fzlog-downloads.ps1 -Csv report.csv                   # export all report events to CSV (no console report)
  .\fzlog-downloads.ps1 -NoColor                          # plain text, no console colours
#>
param(
    [string]$Path  = "C:\Program Files\FileZilla Server\logs",  # a .log file, a folder; defaults to the FileZilla Server log folder
    [string]$User  = "*",          # filter by login name (wildcard, e.g. "user*")
    [string]$From  = "",           # first day, e.g. 2025-01-05
    [string]$To    = "",           # last day, e.g. 2025-01-10
    [switch]$Detail,               # show every download event instead of grouped summary
    [switch]$NoLogins,            # hide the login section
    [string]$Csv   = "",           # export all report events (downloads + logins) to this CSV file
    [switch]$NoColor              # plain text, no console colours (for piping, logs, narrow terminals)
)

$ErrorActionPreference = "Stop"

# Colour helper: one place to change the palette, and -NoColor turns it off.
function Say([string]$text, [string]$fg, [string]$bg) {
    if ($NoColor) { Write-Host $text }
    else { Write-Host $text -ForegroundColor $fg -BackgroundColor $bg }
}

function Get-LogLines([string]$p) {
    # Read the file with FileShare ReadWrite so the live, server-locked log can be read too.
    try {
        $s = [System.IO.File]::Open($p, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $r = New-Object System.IO.StreamReader($s, [System.Text.Encoding]::UTF8)
        $out = [System.Collections.Generic.List[string]]::new()
        while (($l = $r.ReadLine()) -ne $null) { $out.Add($l) }
        $r.Dispose(); $s.Dispose()
        return $out
    } catch {
        Write-Warning "Skipping '$p': $($_.Exception.Message)"
        return @()
    }
}

function ToLocal([string]$day, [string]$time) {
    ([datetime]::Parse("$($day)T$($time)Z")).ToLocalTime()
}

function Format-Days([string[]]$days) {
    # compress "2025-01-11, 2025-01-12, 2025-01-13" into "2025-01-11..2025-01-13"
    $d = @($days | Sort-Object -Unique)
    $out = [System.Collections.Generic.List[string]]::new()
    $i = 0
    while ($i -lt $d.Count) {
        $start = $d[$i]; $end = $start
        while ($i + 1 -lt $d.Count -and ([datetime]::Parse($d[$i+1])).Date -eq ([datetime]::Parse($end)).Date.AddDays(1)) {
            $i++; $end = $d[$i]
        }
        $out.Add($(if ($end -eq $start) { $start } else { "$start..$end" }))
        $i++
    }
    return ($out -join ", ")
}

function Show-Help {
    Say ""            DarkGray Black
    Say "Help - filters:"                         DarkGray Black
    Say "  -Path 'C:\Program Files\FileZilla Server\logs'   Folder of log files (default), a single .log file, or the live log" DarkGray Black
    Say "  -User 'userA'                                      Show only this login name (wildcards OK, e.g. 'user*')" DarkGray Black
    Say "  -From '2025-01-05'  -To '2025-01-10'              Only include days in this UTC date range" DarkGray Black
    Say "  -Detail                                            Per-day view: time, user, file, result, session number" DarkGray Black
    Say "  -NoLogins                                          Hide the login sections / per-day login lines" DarkGray Black
    Say "  -Csv 'report.csv'                                Export everything in the report (downloads + logins, all filters applied) to CSV, then exit" DarkGray Black
    Say "  -NoColor                                          Plain text: no console colours (for redirected output)" DarkGray Black
}

# --- 1. Find log files -------------------------------------------------------
if (Test-Path -LiteralPath $Path -PathType Container) {
    $files = Get-ChildItem -LiteralPath $Path -Recurse -Filter "*.log" |
             Where-Object { $_.Name -match 'filezilla' } | Sort-Object Name
} elseif (Test-Path -LiteralPath $Path -PathType Leaf) {
    $files = @(Get-Item -LiteralPath $Path)
} else {
    Write-Error "Path not found: $Path  -  run with -Path 'your\log\folder'"
    exit 1
}
if (-not $files) { Write-Host "No FileZilla log files found in '$Path'"; exit 1 }

# Log line shape (example, fictional values):
# 2025-01-05T00:00:02.017Z >> [FTP Session 896 203.0.113.25 userA] USER userA
$lineRx = '^(?<day>\d{4}-\d{2}-\d{2})T(?<time>\d{2}:\d{2}:\d{2})(?:\.\d+)?Z? (?<dir><<|>>) \[FTP Session (?<sid>\d+) (?<tag>[^\]]*?)\] (?<msg>.*)$'

$downloads = [System.Collections.Generic.List[object]]::new()
$logins    = [System.Collections.Generic.List[object]]::new()

# --- 2. Parse every log file ------------------------------------------------
foreach ($f in $files) {
    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($line in (Get-LogLines $f.FullName)) {
        $m = [regex]::Match($line, $lineRx)
        if (-not $m.Success) { continue }
        $parts = ($m.Groups['tag'].Value -split '\s+')
        $ip  = if ($parts.Count -ge 1) { $parts[0] } else { "?" }
        $usr = if ($parts.Count -ge 2) { $parts[1] } else { $null }
        $entries.Add([pscustomobject]@{
            dir  = $m.Groups['dir'].Value
            sid  = $m.Groups['sid'].Value
            ip   = $ip
            user = $usr
            msg  = $m.Groups['msg'].Value
            day  = $m.Groups['day'].Value
            time = $m.Groups['time'].Value
        })
    }

    # Group entries per session (in file order) so each RETR can be paired
    # with the response the server sent after it.
    foreach ($g in ($entries | Group-Object sid)) {
        $list = $g.Group
        $lastUser = $null
        for ($i = 0; $i -lt $list.Count; $i++) {
            $e = $list[$i]

            # Track the login name being attempted
            if ($e.dir -eq '>>' -and $e.msg -match '^USER\s+(.+)$') {
                $lastUser = $Matches[1].Trim()
            }

            # Login result: 230 = success, 530 = wrong password/user
            if ($e.dir -eq '<<') {
                if ($e.msg -match '^230') {
                    $logins.Add([pscustomobject]@{ day=$e.day; time=$e.time; user=$lastUser; ip=$e.ip; sid=$g.Name; ok=$true })
                } elseif ($e.msg -match '^530') {
                    $logins.Add([pscustomobject]@{ day=$e.day; time=$e.time; user=$lastUser; ip=$e.ip; sid=$g.Name; ok=$false })
                }
            }

            # Download command
            if ($e.dir -eq '>>' -and $e.msg -match '^RETR\s+(.+)$') {
                $file = $Matches[1].Trim().Trim('"').Trim("'")
                if ($file -match '^/(.+)$') { $file = $Matches[1] }
                # Find the server response to this RETR (skip interim 150)
                $result = 'no response'
                for ($j = $i + 1; $j -lt $list.Count; $j++) {
                    $r = $list[$j]
                    if ($r.dir -ne '<<') { continue }
                    if ($r.msg -match '^150') { continue }
                    $code = if ($r.msg -match '^\d{3}') { $Matches[0] } else { '000' }
                    $result = switch ($code) {
                        '226' { 'OK' }
                        '550' { 'not found' }
                        '551' { 'page moved' }
                        '552' { 'storage exceeded' }
                        '425' { 'no data connection' }
                        '426' { 'transfer failed' }
                        default { "code $code" }
                    }
                    break
                }
                $downloads.Add([pscustomobject]@{
                    day    = $e.day
                    time   = $e.time
                    user   = $(if ($e.user) { $e.user } else { '(unauthenticated)' })
                    ip     = $e.ip
                    sid    = $g.Name
                    file   = $file
                    result = $result
                    log    = $f.Name
                })
            }
        }
    }
}

# --- 3. Filters --------------------------------------------------------------
if ($From) { $downloads = @($downloads | Where-Object { $_.day -ge $From })
             $logins    = @($logins    | Where-Object { $_.day -ge $From }) }
if ($To)   { $downloads = @($downloads | Where-Object { $_.day -le $To })
             $logins    = @($logins    | Where-Object { $_.day -le $To }) }
if ($User -ne "*") {
    $downloads = @($downloads | Where-Object { $_.user -like $User })
    $logins    = @($logins    | Where-Object { $_.user -like $User })
}

if ($Csv) {
    # CSV mirrors the report: all filtered download events plus login events
    # (logins included unless -NoLogins), in one file with a type column.
    $events = @($downloads | ForEach-Object { [pscustomobject]@{
        day=$_.day; time=$_.time; type='download'; user=$_.user; ip=$_.ip; sid=$_.sid; file=$_.file; result=$_.result } })
    if (-not $NoLogins) {
        $events += @($logins | ForEach-Object { [pscustomobject]@{
            day=$_.day; time=$_.time; type=$(if ($_.ok) {'login OK'} else {'login failed'});
            user=$_.user; ip=$_.ip; sid=$_.sid; file=''; result='' } })
    }
    $events | Sort-Object day, time |
        Select-Object day, @{n='TimeLocal';e={ (ToLocal $_.day $_.time).ToString('HH:mm:ss') }}, type, user, ip, sid, file, result |
        Export-Csv -NoTypeInformation -Path $Csv -Encoding UTF8
    Say "CSV written to: $Csv" Green Black
    Show-Help
    exit 0   # CSV mode: no console report
}

# --- 4. Console report -------------------------------------------------------
$days = @(($downloads + $logins) | ForEach-Object { $_.day } | Sort-Object -Unique)
if (-not $days) {
    Say "FileZilla Server Logs Report - '$Path' - no events in the requested range" Yellow Black
    Show-Help
    exit 0
}
$note = $(if ($From -or $To) { "  (filter applied: $(if ($From) { $From } else { 'first day' }) to $(if ($To) { $To } else { 'last day' }))" } else { "" })
Say "FileZilla Server Logs Report - '$Path' - $($files.Count) log file(s), days $($days[0]) to $($days[-1]), times local (log is UTC)$note" Cyan Black

if ($Detail) {
    # -Detail: everything per day, every event
    foreach ($day in $days) {
        Say "" Cyan Black
        Say "== $day ==" Cyan Black
        if (-not $NoLogins) {
            $ok = $logins | Where-Object { $_.day -eq $day -and $_.ok }
            foreach ($u in ($ok | Group-Object user | Sort-Object Name)) {
                $ips = ($u.Group.ip | Sort-Object -Unique) -join ", "
                Say ("  Login {0}: {1} session(s) from {2}" -f $u.Name, $u.Count, $ips) Green Black
            }
            $fail = $logins | Where-Object { $_.day -eq $day -and -not $_.ok }
            foreach ($u in ($fail | Group-Object user | Sort-Object Name)) {
                $ips = ($u.Group.ip | Sort-Object -Unique) -join ", "
                Say ("  FAILED login {0}: {1} attempt(s) from {2}" -f $u.Name, $u.Count, $ips) Red Black
            }
        }
        $dayDl = $downloads | Where-Object { $_.day -eq $day }
        foreach ($d in ($dayDl | Sort-Object time)) {
            $line = ("  {0}  {1} downloaded {2}  [{3}]  sess {4}" -f `
                (ToLocal $d.day $d.time).ToString('HH:mm:ss'), $d.user, $d.file, $d.result, $d.sid)
            Say $line $(if ($d.result -eq 'OK') { 'Green' } else { 'Red' }) Black
        }
        if (-not $dayDl) { Say "  (no downloads)" DarkGray Black }
    }
} else {
    # Default: summary in sections
    $okLogins  = @($logins | Where-Object { $_.ok })
    $failLogins = @($logins | Where-Object { -not $_.ok })
    $okDl  = @($downloads | Where-Object { $_.result -eq 'OK' })
    $badDl = @($downloads | Where-Object { $_.result -ne 'OK' })

    Say "" White Green
    Say "[DOWNLOADS] $($okDl.Count) successful download(s)" White Green
    if (-not $okDl) { Say "  (none)" DarkGray Black }
    foreach ($u in ($okDl | Group-Object user | Sort-Object Name)) {
        Say ("  User {0}:" -f $u.Name) Cyan Black
        # files sorted by most recent download day, newest first
        foreach ($fl in ($u.Group | Group-Object file | Sort-Object { ($_.Group.day | Sort-Object | Select-Object -Last 1) } -Descending)) {
            # per-file: completed downloads only, broken down per day (oldest day listed first)
            $perDay = ($fl.Group | Group-Object day | Sort-Object Name | ForEach-Object { "$($_.Count)x on $($_.Name)" }) -join ", "
            Say ("    {0}: {1} completed download(s) ({2})" -f $fl.Name, $fl.Count, $perDay) White Black
        }
    }

    if ($badDl) {
        Say "" Red Black
        Say "[FAILED DOWNLOAD ATTEMPTS] $($badDl.Count)  (not counted as downloads)" White Red
        foreach ($u in ($badDl | Group-Object user | Sort-Object Name)) {
            foreach ($fl in ($u.Group | Group-Object file | Sort-Object { ($_.Group.day | Sort-Object | Select-Object -Last 1) } -Descending)) {
                $perDay = ($fl.Group | Group-Object day | ForEach-Object { "$($_.Count)x on $($_.Name)" }) -join ", "
                $res = ($fl.Group | Group-Object result | ForEach-Object { "$($_.Count)x $($_.Name)" }) -join ", "
                Say ("  {0} tried {1}: {2} ({3}) => {4}" -f $u.Name, $fl.Name, $fl.Count, $perDay, $res) Red Black
            }
        }
    }

    if (-not $NoLogins) {
        Say "" Green Black
        Say "[SUCCESSFUL LOGINS] $($okLogins.Count) session(s)" White Green
        foreach ($u in ($okLogins | Group-Object user | Sort-Object @{e={-($_.Count)}}, { $_.Name })) {
            $ips = ($u.Group.ip | Sort-Object -Unique) -join ", "
            $dl = Format-Days ($u.Group.day)
            Say ("  {0}: {1}x from {2}  on {3}" -f $u.Name, $u.Count, $ips, $dl) Green Black
        }

        Say "" Red Black
        Say "[FAILED LOGIN ATTEMPTS] $($failLogins.Count)" White Red
        foreach ($u in ($failLogins | Group-Object user | Sort-Object @{e={-($_.Count)}}, { $_.Name })) {
            $uips = @($u.Group.ip | Sort-Object -Unique)
            $ips = $(if ($uips.Count -le 6) { $uips -join ", " } else { (($uips | Select-Object -First 6) -join ", ") + " (+$($uips.Count - 6) more)" })
            Say ("  {0}: {1}x from {2}" -f $(if ($u.Name) { $u.Name } else { '(no username)' }), $u.Count, $ips) Red Black
        }
    }

    Say "" Yellow Black
    Say "TOTAL: $($okDl.Count) completed downloads, $(($okDl | ForEach-Object user | Sort-Object -Unique) -join ', ') downloaded files, $(($okLogins | ForEach-Object user | Sort-Object -Unique) -join ', ') logged in successfully, $($failLogins.Count) failed login attempts, $($badDl.Count) failed download attempts" Yellow DarkBlue
}

# ---- Help footer (always shown) --------------------------------------------
Show-Help
