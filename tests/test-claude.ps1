# SIMULATED tests for the Claude widget. Fake CLAUDE_CONFIG_DIR with non-credential placeholder values; no network.
param([string]$Dir, [string]$Root)
$ErrorActionPreference = 'Stop'
$Collector = Join-Path $Dir 'claude-usage.ps1'; $Widget = Join-Path $Dir 'claude-usage-widget.ps1'
$utf8 = New-Object Text.UTF8Encoding($false)
if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
$cfg = Join-Path $Root 'claude-home'; [void](New-Item -ItemType Directory -Path $cfg -Force)
$cache = Join-Path $Root 'cache\usage-cache.json'
$results = New-Object System.Collections.ArrayList
function Check($name, [bool]$ok, $detail) { [void]$results.Add([pscustomobject]@{ Result = $(if ($ok) { 'PASS' } else { 'FAIL' }); Check = $name; Detail = "$detail" }) }
function Set-Creds([long]$expMs, [string]$acct = 'fixture-acct-A') {
    [IO.File]::WriteAllText((Join-Path $cfg '.credentials.json'), (ConvertTo-Json @{ claudeAiOauth = @{ accessToken = 'fixture-not-a-real-token-0000'; refreshToken = 'fixture-refresh'; expiresAt = $expMs; subscriptionType = 'team' } }), $utf8)
    [IO.File]::WriteAllText((Join-Path $cfg '.claude.json'), (ConvertTo-Json @{ oauthAccount = @{ accountUuid = $acct; organizationUuid = 'fixture-org'; emailAddress = 'fixture@example.invalid' } }), $utf8)
}
function Resp($name, $obj) { $p = Join-Path $Root "$name.json"; [IO.File]::WriteAllText($p, (ConvertTo-Json $obj -Depth 10), $utf8); $p }
# Fake Claude Code CLIs (never the real one): "renew" pushes the fixture expiry into the future, "fail" changes nothing.
$calls = Join-Path $Root 'cli-calls.txt'
$fakeOk = Join-Path $Root 'fake-claude-ok.cmd'
[IO.File]::WriteAllText($fakeOk, ("@echo off`r`necho %*>>""$calls""`r`npowershell -NoProfile -Command ""`$p = Join-Path `$env:CLAUDE_CONFIG_DIR '.credentials.json'; `$j = Get-Content `$p -Raw | ConvertFrom-Json; `$j.claudeAiOauth.expiresAt = 4102444800000; [IO.File]::WriteAllText(`$p, (`$j | ConvertTo-Json -Depth 5))""`r`n"))
$fakeFail = Join-Path $Root 'fake-claude-fail.cmd'
[IO.File]::WriteAllText($fakeFail, "@echo off`r`necho %*>>""$calls""`r`nexit /b 1`r`n")
function Run([string[]]$extra, [string]$home1 = $cfg, [string]$cli = $fakeFail) {
    $env:CLAUDE_CONFIG_DIR = $home1
    $psi = New-Object Diagnostics.ProcessStartInfo (Join-Path $PSHOME 'powershell.exe'), ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Diagnostics -CachePath "{1}" -ClaudeCliPath "{2}" {3}' -f $Collector, $cache, $cli, ($extra -join ' '))
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true; $psi.StandardOutputEncoding = $utf8; $psi.StandardErrorEncoding = $utf8
    $p = [Diagnostics.Process]::Start($psi); $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync(); $p.WaitForExit()
    $env:CLAUDE_CONFIG_DIR = $null
    $json = $null; try { $json = $o.Result | ConvertFrom-Json } catch { }
    [pscustomobject]@{ code = $p.ExitCode; raw = $o.Result.Trim(); lines = @($o.Result -split "`n" | Where-Object { $_.Trim() }).Count; json = $json; diag = $e.Result.Trim() }
}
$future = 4102444800000
Set-Creds $future
$full = Resp 'full' ([ordered]@{
    five_hour = [ordered]@{ utilization = 22.5; resets_at = '2030-11-13T01:59:59.912345+00:00' }
    seven_day = [ordered]@{ utilization = 61; resets_at = '2030-11-19T02:59:41.5+00:00' }
    seven_day_oauth_apps = $null
    seven_day_opus = [ordered]@{ utilization = 80; resets_at = '2030-11-19T02:59:41+00:00' }
    seven_day_sonnet = [ordered]@{ utilization = $null; resets_at = $null }
    extra_usage = [ordered]@{ is_enabled = $true; monthly_limit = 5000; used_credits = 1250; utilization = 25.0 } })

$r = Run @('-TestResponseFile', $full, '-Force')
Check 'stdout is exactly 1 JSON document' ($r.lines -eq 1 -and $null -ne $r.json) "lines=$($r.lines)"
Check 'seven_day -> weekly (604800), left = 100 - used' ($r.json.weekly.used -eq 61 -and $r.json.weekly.left -eq 39 -and $r.json.weekly.window_seconds -eq 604800) ($r.json.weekly | ConvertTo-Json -Compress)
Check 'five_hour -> session (18000)' ($r.json.session.used -eq 22.5 -and $r.json.session.window_seconds -eq 18000) ($r.json.session | ConvertTo-Json -Compress)
Check 'ISO +00:00 / fractional -> UTC Z' ($r.json.weekly.resets_at -eq '2030-11-19T02:59:41Z' -and $r.json.session.resets_at -eq '2030-11-13T01:59:59Z') "$($r.json.weekly.resets_at) $($r.json.session.resets_at)"
Check 'scoped Opus kept; null Sonnet skipped; weekly not overwritten' (@($r.json.scoped).Count -eq 1 -and $r.json.scoped[0].id -eq 'seven_day_opus' -and $r.json.scoped[0].name -eq 'Opus' -and $r.json.scoped[0].kind -eq 'weekly' -and $r.json.weekly.used -eq 61) ($r.json.scoped | ConvertTo-Json -Compress)
Check 'single scoped item serialized as array' ($r.raw.Contains('"scoped":[{')) ''
Check 'plan from local sign-in, extra usage %' ($r.json.plan -eq 'team' -and $r.json.extra_usage.enabled -eq $true -and $r.json.extra_usage.utilization -eq 25) ($r.json.extra_usage | ConvertTo-Json -Compress)
Check 'exit 0 live, verified' ($r.code -eq 0 -and $r.json.source -eq 'live' -and $r.json.account_verified -eq $true) $r.diag
# #74: a cache that can't be saved still returns the reading and leaves a "warn:" line for the widget log.
$keepCache = $cache; $cache = Join-Path $Root 'cache-dir\usage-cache.json'; [void](New-Item -ItemType Directory -Path $cache -Force)
try { $r = Run @('-TestResponseFile', $full, '-Force') } finally { $cache = $keepCache }
Check '#74: cache write failure -> reading kept, warn: line on stderr' ($r.code -eq 0 -and $r.json.source -eq 'live' -and $r.diag -match '(?m)^warn: cache not saved: ') $r.diag

# Account check: the saved token belongs to another account than Claude Code's own record -> account_warning.
$keepCache = $cache; $cache = Join-Path $Root 'acct-cache\usage-cache.json'
try {
    $same = Resp 'profile-same' @{ account = @{ uuid = 'fixture-acct-A' } }
    $other = Resp 'profile-other' @{ account = @{ uuid = 'fixture-acct-B' } }
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $same, '-Force')
    Check 'account check: same account -> no account_warning' ($r.code -eq 0 -and $null -eq $r.json.account_warning -and $r.raw.Contains('"account_warning":null')) $r.raw
    Set-Creds $future   # new .credentials.json write time -> checked again at once
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $other, '-Force')
    Check 'account check: other account -> account_warning with the fix' ($r.code -eq 0 -and [string]$r.json.account_warning -match 'different account' -and [string]$r.json.account_warning -match 'Sign in again' -and [string]$r.json.account_warning -notmatch 'fixture-acct') $r.json.account_warning
    $st = Get-Content (Join-Path (Split-Path $cache) 'collector-state.json') -Raw
    Check 'account check: state keeps only 0/1, no account ids' ($st -match '"acct_mismatch":1' -and $st -notmatch 'fixture-acct') $st
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $same)
    Check 'account check: cache hit keeps the warning, no new check within 10 min' ($r.diag -match 'cache=hit' -and [string]$r.json.account_warning -match 'different account') $r.diag
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $same, '-Force')
    Check 'account check: throttled to 10 min (same credentials file)' ([string]$r.json.account_warning -match 'different account') ''
    Start-Sleep -Milliseconds 50; Set-Creds $future   # signed in again: re-checked, warning gone
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $same, '-Force')
    Check 'account check: sign-in again with the right account clears the warning' ($null -eq $r.json.account_warning) $r.raw
    Set-Creds $future
    $r = Run @('-TestResponseFile', $full, '-TestProfileFile', $other, '-Force')
    Set-Creds $future
    $r2 = Run @('-TestResponseFile', $full, '-TestProfileFile', (Resp 'profile-bad' @{ nope = 1 }), '-Force')
    Check 'account check: unreadable profile -> no warning for the new credentials (unknown, never guessed)' ($null -eq $r2.json.account_warning -and $r2.code -eq 0) $r2.raw
} finally { $cache = $keepCache }
$src1 = Get-Content $Widget -Raw
Check 'widget (source check): account_warning goes into the status box' ($src1 -match '\$d\.account_warning\) \{ \[void\]\$status\.Add') ''

$r = Run @('-TestResponseFile', (Resp 'no7' ([ordered]@{ five_hour = [ordered]@{ utilization = 40; resets_at = '2026-11-13T01:00:00+00:00' }; seven_day = $null })), '-Force')
Check 'missing weekly -> null (never the 5-hour value)' ($null -eq $r.json.weekly -and $r.json.session.used -eq 40 -and $r.raw.Contains('"scoped":[]')) $r.raw
$r = Run @('-TestResponseFile', (Resp 'zero' ([ordered]@{ five_hour = $null; seven_day = [ordered]@{ utilization = 0; resets_at = '2030-11-19T02:59:41+00:00' } })), '-Force')
Check 'used 0 -> left 100, no session' ($r.json.weekly.left -eq 100 -and $null -eq $r.json.session -and $r.json.limit_reached -eq $false) ''
$r = Run @('-TestResponseFile', (Resp 'max' ([ordered]@{ seven_day = [ordered]@{ utilization = 100; resets_at = '2030-11-19T02:59:41+00:00' } })), '-Force')
Check 'used 100 -> left 0, limit_reached' ($r.json.weekly.left -eq 0 -and $r.json.limit_reached -eq $true) ''
$r = Run @('-TestResponseFile', (Resp 'smax' ([ordered]@{ five_hour = [ordered]@{ utilization = 100; resets_at = '2030-11-13T01:00:00+00:00' }; seven_day = [ordered]@{ utilization = 40; resets_at = '2030-11-19T02:59:41+00:00' } })), '-Force')
Check '#39: 5-hour window at 100% -> limit_reached (weekly 40%)' ($r.json.session.left -eq 0 -and $r.json.limit_reached -eq $true) $r.raw

$a = Run @('-TestResponseFile', $full, '-Force'); Start-Sleep -Seconds 2
$b = Run @('-TestResponseFile', $full)
Check 'cache hit: 0 HTTP calls, same fetched_at' ($b.diag -match 'http_calls=0 cache=hit' -and $b.json.fetched_at -eq $a.json.fetched_at -and $b.json.age_seconds -ge 1) "$($b.diag) a=$($a.json.fetched_at) b=$($b.json.fetched_at)"
$c = Run @('-TestResponseFile', $full, '-Force')
Check '-Force bypasses cache' ($c.diag -match 'http_calls=1 cache=bypassed .*source=live') $c.diag
Check 'cache written via atomic replace (no .tmp left, updated)' (@(Get-ChildItem (Split-Path $cache) -Filter '*.tmp').Count -eq 0 -and ((Get-Content $cache -Raw | ConvertFrom-Json).observation.fetched_at -eq $c.json.fetched_at)) ''
$ct = Get-Content $cache -Raw
Check 'cache holds no token/account/email' (-not $ct.Contains('fixture-not-a-real') -and -not $ct.Contains('fixture-acct') -and -not $ct.Contains('@')) ''

$e = Run @('-TestHttpStatus', '401', '-Force')
Check '401 -> stale cache, sanitized message, exit 2' ($e.code -eq 2 -and $e.json.source -eq 'cache' -and $e.json.stale -and $e.json.error.code -eq 'http_401' -and $e.json.fetched_at -eq $c.json.fetched_at) $e.json.error.message
$n = Run @('-TestHttpStatus', '-1', '-Force')
Check 'network failure -> stale cache' ($n.code -eq 2 -and $n.json.error.code -eq 'network') ''
Set-Creds 1000000000000
Remove-Item $calls, (Join-Path $Root 'cache\collector-state.json') -Force -ErrorAction SilentlyContinue   # the 401 tests above legitimately tried a renewal
$x = Run @('-Force', '-NoRenew')
Check 'expired token + -NoRenew: no HTTP, no CLI, auth_expired, stale cache' ($x.diag -match 'http_calls=0' -and $x.diag -match 'renew=none' -and $x.json.error.code -eq 'auth_expired' -and $x.json.source -eq 'cache' -and $x.code -eq 2 -and -not (Test-Path $calls)) $x.json.error.message
$x = Run @('-Force')
Check 'expired + CLI renewal fails: auth_expired stale, CLI called once' ($x.diag -match 'renew=exit_1' -and $x.json.error.code -eq 'auth_expired' -and $x.json.error.message -match 'retry within 10 minutes' -and @(Get-Content $calls).Count -eq 1) "$($x.diag) | $($x.json.error.message)"
Check 'renewal uses the local /usage command, no session saved, no MCP' ((Get-Content $calls -Raw) -match '-p "/usage" --no-session-persistence --strict-mcp-config') (Get-Content $calls -Raw)
$x = Run @('-Force')
Check 'failed renewal throttled: CLI not run again within 10 min' ($x.diag -match 'renew=throttled' -and @(Get-Content $calls).Count -eq 1) $x.diag
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
$x = Run @('-TestResponseFile', $full, '-Force') $cfg $fakeOk
Check 'expired + CLI renews: live data in the same run' ($x.diag -match 'renew=renewed' -and $x.diag -match 'http_calls=1' -and $x.json.source -eq 'live' -and $x.code -eq 0) $x.diag
$x = Run @('-TestResponseFile', $full, '-Force') $cfg $fakeOk
Check 'valid token: CLI never run' ($x.diag -match 'renew=none' -and @(Get-Content $calls).Count -eq 2) $x.diag
Set-Creds 1000000000000
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
$x = Run @('-Force') $cfg (Join-Path $Root 'no-such-claude.exe')
Check 'no CLI found: clear message' ($x.diag -match 'renew=no_cli' -and $x.json.error.message -match 'was not found') $x.json.error.message
# #52: the Claude desktop app's bundled Claude Code (not on PATH) is found; newest version wins (2.1.10 over 2.1.9).
$app = Join-Path $Root 'localappdata'; $cc = Join-Path $app 'Claude-Data\claude_fixture\claude-code'
$v9 = Join-Path $cc (Join-Path '2.1.9' 'aaa'); $v10 = Join-Path $cc (Join-Path '2.1.10' 'bbb')
[void](New-Item -ItemType Directory -Path $v9, $v10 -Force)
[IO.File]::WriteAllText((Join-Path $v9 'claude.exe'), 'not a program', $utf8)
Copy-Item (Join-Path $env:SystemRoot 'System32\whoami.exe') (Join-Path $v10 'claude.exe')
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
# #70: isolated profile, so a Claude Code installed on this PC (%USERPROFILE%\.local\bin, PATH) can't leak into the test.
function Invoke-IsolatedProfile([scriptblock]$Body) {
    $saved = @{}; foreach ($k in 'LOCALAPPDATA', 'APPDATA', 'USERPROFILE', 'HOME', 'PATH') { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
    $env:LOCALAPPDATA = $app; $env:APPDATA = (Join-Path $Root 'no-appdata'); $env:USERPROFILE = (Join-Path $Root 'profile'); $env:HOME = $env:USERPROFILE
    $env:PATH = (Join-Path $env:SystemRoot 'System32') + ';' + $env:SystemRoot
    try { & $Body } finally { foreach ($k in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
}
$x = Invoke-IsolatedProfile { Run @('-Force') $cfg '' }
Check '#52: bundled desktop-app CLI found, newest version' ($x.diag -match 'renew=exit_' -and $x.diag -notmatch 'renew=(no_cli|start_failed)') $x.diag
Set-Creds $future
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
$x = Run @('-TestHttpStatus', '401', '-Force') $cfg $fakeOk
Check '401: one CLI renewal then one retry' ($x.diag -match 'renew=renewed' -and $x.diag -match 'http_calls=2' -and $x.json.error.code -eq 'http_401') $x.diag
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
$x = Run @('-TestHttpStatus', '429', '-Force')
$st = Get-Content (Join-Path $Root 'cache\collector-state.json') -Raw | ConvertFrom-Json
Check '429: backoff saved (~2 min), stale cache, next try time shown' ($x.code -eq 2 -and $x.json.error.code -eq 'http_429' -and $st.backoff_count -eq 1 -and ($st.backoff_until - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) -gt 100 -and $x.json.error.message -match 'next try at') $x.json.error.message
Check 'state file holds no token/account' (-not (Get-Content (Join-Path $Root 'cache\collector-state.json') -Raw).Contains('fixture')) ''
$x = Run @('-TestResponseFile', $full, '-TestNowUnix', ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 90))   # cache older than 60 s, backoff still running
Check 'during backoff: 0 HTTP calls, stale cache' ($x.diag -match 'http_calls=0' -and $x.diag -match 'backoff' -and $x.json.stale -eq $true) $x.diag
$x = Run @('-TestResponseFile', $full, '-Force')
$st = Get-Content (Join-Path $Root 'cache\collector-state.json') -Raw | ConvertFrom-Json
Check 'Refresh now (-Force) ignores backoff; success clears it' ($x.diag -match 'http_calls=1' -and $x.json.source -eq 'live' -and $st.backoff_count -eq 0) $x.diag
$stPath = Join-Path $Root 'cache\collector-state.json'
$nowU = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
[IO.File]::WriteAllText($stPath, ('{{"backoff_until":{0},"backoff_count":3,"backoff_code":"http_503","renew_at":{0},"cli_read_at":{0}}}' -f ($nowU + 86400)), $utf8)
$x = Run @('-TestResponseFile', $full, '-TestNowUnix', ($nowU + 90))
Check 'QA-02 #90: back-off a day ahead (clock jumped back) is dropped, live read' ($x.code -eq 0 -and $x.json.source -eq 'live' -and $x.diag -match 'http_calls=1') $x.diag
[IO.File]::WriteAllText($stPath, '{"backoff_until":"soon","backoff_count":"many","renew_at":[1],"cli_read_at":{"a":1}}', $utf8)
$x = Run @('-TestResponseFile', $full, '-TestNowUnix', ($nowU + 200))
Check 'QA-02 #90: non-number state values keep defaults, no internal error' ($x.code -eq 0 -and $x.json.source -eq 'live') "$($x.code) $($x.json.error.code)"
[IO.File]::WriteAllText($stPath, '{"backoff_until": Gül_Şahin}', $utf8)
$x = Run @('-TestResponseFile', $full, '-TestNowUnix', ($nowU + 300))
Check 'QA-17 #105: warnings reach the widget as UTF-8 (non-ASCII kept)' ($x.code -eq 0 -and $x.diag.Contains('warn: state file unreadable') -and $x.diag.Contains('Gül_Şahin')) $x.diag
Remove-Item $stPath -Force
$cAst = [System.Management.Automation.Language.Parser]::ParseFile($Collector, [ref]$null, [ref]$null)
& {
    $script:Inv = [Globalization.CultureInfo]::InvariantCulture
    foreach ($f in $cAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'ConvertTo-Number', 'ConvertTo-UtcDate', 'Format-Iso', 'New-Window' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
    $bad = $null; $err = ''
    try { $bad = New-Window 40 1e30 $null } catch { $err = $_.Exception.Message }
    $okW = New-Window 40 604800 $null
    Check 'QA-18 #106: absurd window length is skipped, not an overflow' ($null -eq $bad -and -not $err -and $okW.window_seconds -eq 604800) $err
}
$rb = Run @('-TestHttpStatus', '503', '-TestNowUnix', '1921287700')
Check 'reset passed -> weekly null + reset_passed' ($null -eq $rb.json.weekly -and @($rb.json.reset_passed) -contains 'weekly') ($rb.json.reset_passed -join ',')
Set-Creds $future 'fixture-acct-B'
$ac = Run @('-TestHttpStatus', '401')
Check 'account change -> cache not used, unavailable' ($ac.diag -match 'cache=incompatible' -and $ac.json.status -eq 'unavailable' -and $ac.code -eq 3) $ac.diag
Remove-Item (Join-Path $cfg '.credentials.json')
$m = Run @('-Force')
Check 'missing sign-in -> auth_missing, no HTTP' ($m.json.error.code -eq 'auth_missing' -and $m.diag -match 'http_calls=0') $m.json.error.message
Check '#71: sign-in errors point to Sign in again, terminal only as fallback' ($m.json.error.message.Contains('choose Sign in again (or run "claude" in a terminal)')) $m.json.error.message
$ch = Run @('-Force') (Join-Path $Root 'nope')
Check 'missing CLAUDE_CONFIG_DIR honored (no fallback)' ($ch.json.error.code -eq 'config_missing') $ch.json.error.message
$cb = Run @('-Force') 'C:\bad|dir?'
Check '#33: invalid CLAUDE_CONFIG_DIR path -> config_missing, 1 JSON document' ($cb.lines -eq 1 -and $cb.json.error.code -eq 'config_missing' -and $cb.code -eq 3) "$($cb.raw) | $($cb.diag)"
Set-Creds $future
$bad = Join-Path $Root 'bad.json'; [IO.File]::WriteAllText($bad, '<html>', $utf8)
$br = Run @('-TestResponseFile', $bad, '-Force')
Check 'non-JSON -> bad_response' ($br.json.error.code -eq 'bad_response') ''

# Widget functions loaded via AST only (widget is never run)
$tok = $null; $err = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Widget, [ref]$tok, [ref]$err)
$want = 'ConvertTo-UtcTime', 'ConvertTo-Unix', 'Get-Left', 'Format-Percent', 'Get-LevelKey', 'Format-Span', 'Get-ResetText', 'Format-LocalTime', 'Format-Rate',
    'Get-PaceInfo', 'Get-PaceView', 'Write-AtomicText', 'Get-PillFitHeight', 'New-History', 'Read-History', 'Add-HistorySample', 'ConvertTo-HistoryJson', 'Get-ClearX', 'Write-Log',
    'Format-Number', 'Format-Share', 'Test-Snoozed', 'Get-SnoozeUntil', 'Format-SnoozeEnd', 'Find-SignInCli', 'Find-BundledClaudeCli', 'Get-SameWindowSamples', 'Get-DailyBudget', 'Get-ChartGeometry', 'Get-Trend', 'Get-AlertsDue', 'ConvertTo-Settings', 'Add-WindowSample', 'Get-SpendValue', 'Format-DayTime', 'Format-ResetLine', 'Format-UsedShare', 'Get-PaceSummary', 'Get-WindowLabel', 'Invoke-Alerts', 'Get-BindingLimit',
    'Read-JsonFile', 'Write-FlushedText', 'Save-CorruptCopy', 'Test-InBackoff', 'Test-CollectorBusy', 'Read-AlertsSent', 'Test-AlertSent', 'Get-ClampedPosition', 'Format-AlertAt', 'Get-IdleSessionSummary',
    'Format-ResetWhen', 'Get-CardLayout', 'Get-ContrastRatio', 'Get-AccentText', 'Get-LimitRowModel', 'Get-HeaderTint'
$script:AppDir = $Root; $script:LogPath = Join-Path $Root 'widget.log'; $script:HistoryDays = 15; $script:AnchorGapPx = 8; $script:Inv = [Globalization.CultureInfo]::InvariantCulture
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $want -contains $n.Name }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
foreach ($a2 in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -in '$script:PillXaml', '$script:CardXaml', '$script:Thresholds' }, $true)) { . ([scriptblock]::Create($a2.Extent.Text)) }
Add-Type -AssemblyName PresentationFramework
foreach ($nm in 'PillXaml', 'CardXaml') {
    $xml = (Get-Variable -Scope Script -Name $nm).Value
    try { $d0 = New-Object Xml.XmlDocument; $d0.LoadXml($xml); $w = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader ([xml]$xml))); Check "$nm XML + WPF load" ($w.Title -like 'Usage*') $w.Title } catch { Check "$nm XML + WPF load" $false $_.Exception.Message }
}
# Regression: settings saved twice must persist the second value (File.Replace / $null bug)
$sf = Join-Path $Root 'settings.json'
Write-AtomicText $sf '{"x":1}'; Write-AtomicText $sf '{"x":2}'; Write-AtomicText $sf '{"x":3}'
Check 'Write-AtomicText: 3rd save persisted, no .tmp' (([IO.File]::ReadAllText($sf)) -eq '{"x":3}' -and @(Get-ChildItem $Root -Filter 'settings.json.*.tmp').Count -eq 0) ([IO.File]::ReadAllText($sf))
Check 'Pill fits 40px taskbar @125% (<=38px)' ((Get-PillFitHeight 40 1.25) * 1.25 -le 38 -and (Get-PillFitHeight 40 1.25) -ge 24) (Get-PillFitHeight 40 1.25)
Check 'Pill stays 35 DIP on 48px taskbar @100%' ((Get-PillFitHeight 48 1.0) -eq 35) ''
Check 'Pill stays 35 DIP on 60px taskbar @125%' ((Get-PillFitHeight 60 1.25) -eq 35) ''
# install.ps1 reads install-last.log while the task's transcript still holds it open for writing
$iAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Dir 'install.ps1'), [ref]$null, [ref]$null)
$iAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-SharedText' }, $true) | ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
$openLog = Join-Path $env:TEMP ('rs-' + [Guid]::NewGuid().ToString('N') + '.log')
$fsHold = New-Object IO.FileStream($openLog, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read)
$bytes = [Text.Encoding]::UTF8.GetBytes("INSTALLER-EXIT:0`r`n"); $fsHold.Write($bytes, 0, $bytes.Length); $fsHold.Flush()
$rsText = Read-SharedText $openLog
$fsHold.Dispose(); Remove-Item -LiteralPath $openLog -Force
Check 'installer reads its log while the transcript holds it open' ($rsText -match 'INSTALLER-EXIT:0') $rsText
# Installer rollback: the functions run in a scratch folder (the installer itself is never run).
$iAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Backup-PreviousInstall', 'Restore-PreviousInstall', 'Remove-PreviousInstall' }, $true) | ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
$rbDir = Join-Path $Root 'rollback'; [void](New-Item -ItemType Directory -Path $rbDir -Force)
$rbFiles = @('a.ps1', 'b.ps1', 'new.ps1')
[IO.File]::WriteAllText((Join-Path $rbDir 'a.ps1'), 'old a'); [IO.File]::WriteAllText((Join-Path $rbDir 'b.ps1'), 'old b'); [IO.File]::WriteAllText((Join-Path $rbDir 'b.ps1.old'), 'stale')
$rbKept = @(Backup-PreviousInstall $rbDir $rbFiles)
Check 'rollback: the installed files are kept as .old (a stale .old replaced), a file not installed yet is not' ($rbKept.Count -eq 2 -and $rbKept -contains 'a.ps1' -and [IO.File]::ReadAllText((Join-Path $rbDir 'b.ps1.old')) -eq 'old b' -and -not (Test-Path -LiteralPath (Join-Path $rbDir 'new.ps1.old'))) ($rbKept -join ',')
foreach ($f in $rbFiles) { [IO.File]::WriteAllText((Join-Path $rbDir $f), "new $f") }
$rbOk = Restore-PreviousInstall $rbDir $rbFiles $rbKept
Check 'rollback: a failed update puts the previous files back and removes the file it added' ($rbOk -and [IO.File]::ReadAllText((Join-Path $rbDir 'a.ps1')) -eq 'old a' -and [IO.File]::ReadAllText((Join-Path $rbDir 'b.ps1')) -eq 'old b' -and -not (Test-Path -LiteralPath (Join-Path $rbDir 'new.ps1')) -and @(Get-ChildItem -LiteralPath $rbDir -Filter '*.old').Count -eq 0) ((Get-ChildItem -LiteralPath $rbDir).Name -join ',')
$rbKept = @(Backup-PreviousInstall $rbDir $rbFiles)
foreach ($f in $rbFiles) { [IO.File]::WriteAllText((Join-Path $rbDir $f), "new $f") }
Remove-PreviousInstall $rbDir $rbFiles
Check 'rollback: an update that started keeps the new files and removes every .old' ([IO.File]::ReadAllText((Join-Path $rbDir 'a.ps1')) -eq 'new a.ps1' -and (Test-Path -LiteralPath (Join-Path $rbDir 'new.ps1')) -and @(Get-ChildItem -LiteralPath $rbDir -Filter '*.old').Count -eq 0) ''
$rbFirst = Join-Path $Root 'rollback-first'; [void](New-Item -ItemType Directory -Path $rbFirst -Force)
Check 'rollback: a first install keeps nothing, so there is nothing to roll back to' (@(Backup-PreviousInstall $rbFirst $rbFiles).Count -eq 0) ''
$iSrc = [IO.File]::ReadAllText((Join-Path $Dir 'install.ps1'))
Check 'rollback (source check): kept before the copy, undone by every failure after it, dropped once the new widget runs' ($iSrc -match '(?s)Backup-PreviousInstall \$InstallDir \$Package.*foreach \(\$f in \$Package\) \{\s+\$src = Join-Path \$SourceDir \$f\s+\$dst' -and $iSrc -match "(?s)function Stop-Install \{.*?Undo-Install.*?Exit-Install 1" -and $iSrc -match 'trap \{ Stop-Install' -and $iSrc -match "(?s)did not stay running.*Remove-PreviousInstall \`$InstallDir \`$Package" -and $iSrc.Contains("'Your previous version was put back and restarted.'")) ''
# The shared top strip (shared\WidgetStrip.cs): embedded verbatim, compiles, 40 DIP at the top of the primary monitor
Check 'Pill fits the 50px top strip @125% (<=48px)' ((Get-PillFitHeight 50 1.25) * 1.25 -le 48 -and (Get-PillFitHeight 50 1.25) -ge 24) (Get-PillFitHeight 50 1.25)
$stripCs = [IO.File]::ReadAllText((Join-Path (Split-Path $Dir) 'shared\WidgetStrip.cs')).Replace("`r`n", "`n").TrimEnd("`n")
$widgetSrc = [IO.File]::ReadAllText($Widget).Replace("`r`n", "`n")
Check 'WidgetStrip.cs embedded verbatim in the widget' ($widgetSrc.Contains("Add-Type -TypeDefinition @'`n" + $stripCs + "`n'@")) 'run tools\sync.ps1'
if (-not ('SolarityWidgets.Strip' -as [type])) { Add-Type -TypeDefinition $stripCs }
$mon = New-Object SolarityWidgets.Strip+RECT; $mon.Left = 0; $mon.Top = 0; $mon.Right = 1920; $mon.Bottom = 1200
$sw = [SolarityWidgets.Strip]::Wanted($mon, 120)
Check 'Strip is 40 DIP (50px @125%) across the top of the monitor' ($sw.Left -eq 0 -and $sw.Top -eq 0 -and $sw.Right -eq 1920 -and $sw.Bottom -eq 50) "$($sw.Left),$($sw.Top),$($sw.Right),$($sw.Bottom)"
$sw = [SolarityWidgets.Strip]::Wanted($mon, 96)
Check 'Strip is 40px @100%' ($sw.Bottom -eq 40) $sw.Bottom
Check 'Strip widget finds no strip window it did not create' ([SolarityWidgets.Strip]::Hosting -eq $false) ''
# Strip version 2: the strip's host places every pill (pure helpers only: nothing here touches a live strip or HKCU)
$sv = New-Object SolarityWidgets.Strip+RECT; $sv.Left = 0; $sv.Top = 0; $sv.Right = 3840; $sv.Bottom = 90
Check 'strip v3: version 3, gap 6 DIP (14 px on a 90 px strip at 225%, 6 px at 100%)' ([SolarityWidgets.Strip]::Version -eq 3 -and [SolarityWidgets.Strip]::Gap(90) -eq 14 -and [SolarityWidgets.Strip]::Gap(40) -eq 6) ''
$svAt = [SolarityWidgets.Strip]::Pack($sv, [int[]]@(200, 300, 100), [int[]]@(72, 72, 60))
Check 'strip v2: pills packed right to left from the strip''s right edge, 1 gap apart, centred vertically' (('{0},{1}|{2},{3}|{4},{5}' -f $svAt[0][0], $svAt[0][1], $svAt[1][0], $svAt[1][1], $svAt[2][0], $svAt[2][1]) -eq '3626,9|3312,9|3198,15') ''
$svDef = [SolarityWidgets.Strip]::ParseOrder($null); $svOwn = [SolarityWidgets.Strip]::ParseOrder(' CODEX, claude ,,codex,antigravity ')
Check 'strip v2: claude, codex, antigravity sit in that order right to left by default; a saved Order is trimmed, lower case, each id once' ([SolarityWidgets.Strip]::Rank('claude', $svDef) -lt [SolarityWidgets.Strip]::Rank('codex', $svDef) -and [SolarityWidgets.Strip]::Rank('codex', $svDef) -lt [SolarityWidgets.Strip]::Rank('antigravity', $svDef) -and [SolarityWidgets.Strip]::Rank('antigravity', $svDef) -lt $svDef.Length -and ($svOwn -join ',') -eq 'codex,claude,antigravity') ($svDef -join ',')
Check 'strip v2: a handle with no strip host is never managed' (-not [SolarityWidgets.Strip]::Managed([IntPtr]::Zero)) ''
Check 'strip v3: a screenshot overlay (Snipping Tool) never hides the strip, a full-screen app does' ([SolarityWidgets.Strip]::IsScreenshotProcess('SnippingTool') -and [SolarityWidgets.Strip]::IsScreenshotProcess('ScreenClippingHost') -and -not [SolarityWidgets.Strip]::IsScreenshotProcess('vlc')) ''
$now = [DateTime]::SpecifyKind([DateTime]'2026-11-12T12:00:00', 'Utc')
$pw = [pscustomobject]@{ used = 61; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }
Check 'Get-Left / Get-ResetText on Claude shape' ((Get-Left $pw) -eq 39 -and (Get-ResetText $pw.resets_at $now) -eq '3d 0h') ''

# ---- pace model (weekly window, half-way: 84 h elapsed, 84 h left)
$rU = ConvertTo-Unix ([DateTime]::SpecifyKind([DateTime]'2026-11-15T12:00:00', 'Utc'))
$nowP = [DateTime]::SpecifyKind([DateTime]'2026-11-12T00:00:00', 'Utc'); $nU = ConvertTo-Unix $nowP
$wk = [pscustomobject]@{ used = 60; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }
$p = Get-PaceInfo $wk @() $nowP
Check 'pace: even pace 50% by half-way, 10 points ahead' ([Math]::Abs($p.expected_used - 50) -lt 1e-9 -and [Math]::Abs($p.ahead_points - 10) -lt 1e-9) "$($p.expected_used) $($p.ahead_points)"
Check 'pace: average 60/84 %/h = 20% faster than even (100/168)' ($p.basis -eq 'average' -and [Math]::Abs($p.speed_pct - 20) -lt 1e-6) $p.speed_pct
Check 'pace: runs out in 56 h, 28 h before reset' ($p.runs_out -and [Math]::Abs($p.run_out_in_h - 56) -lt 1e-6 -and [Math]::Abs($p.spare_h - 28) -lt 1e-6) "$($p.run_out_in_h) $($p.spare_h)"
Check 'pace: budget 40/84 %/h to last' ([Math]::Abs($p.budget_rate - 40 / 84.0) -lt 1e-9) $p.budget_rate
$samples = @(@{ t = $nU - 4 * 3600; u = 56; r = $rU }, @{ t = $nU - 3600; u = 59.5; r = $rU }, @{ t = $nU - 5 * 3600; u = 10; r = $rU - 604800 }, @{ t = $nU - 604800; u = 45; r = $rU - 604800 })
$p = Get-PaceInfo $wk $samples $nowP
Check 'pace: recent rate from oldest same-window sample 2-6 h old (4 %/4 h)' ($p.basis -eq 'recent' -and [Math]::Abs($p.recent_rate - 1.0) -lt 1e-9 -and [Math]::Abs($p.recent_span_h - 4) -lt 1e-9) "$($p.recent_rate) $($p.recent_span_h)"
Check 'pace: forecast follows recent rate (out in 40 h)' ([Math]::Abs($p.run_out_in_h - 40) -lt 1e-6) $p.run_out_in_h
Check 'pace: last week at this point = 45%' ($p.prev_used -eq 45) $p.prev_used
$v = Get-PaceView $p $null $nowP
Check 'view: title says % faster, red when running out, pill hint' ($v.title -eq 'Pace: runs out 1d 20h before the reset' -and ($v.lines -join ' ') -match 'Speed right now: 68% faster than even\.' -and $v.level -eq 'red' -and $v.pill -eq 'out 1d 16h') "$($v.title) | $($v.level) | $($v.pill)"
Check 'view: lines cover used-vs-even, speed, run-out time, budget, last week' (($v.lines -join "`n") -match 'even pace would be 50% by now \(10 points more than even\)' -and ($v.lines -join ' ') -match 'Speed: 1\.0%/\u2060h over the last 4h 0m' -and ($v.lines -join ' ') -match 'you run out .* \(in 1d 16h\), 1d 20h before the reset' -and ($v.lines -join ' ') -match 'at most 0\.5%/\u2060h \(about 11% a day\)' -and ($v.lines -join ' ') -match 'Last week at this point: 45% used \(15 points less than now\)') ($v.lines -join ' || ')
$slow = Get-PaceInfo ([pscustomobject]@{ used = 10; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP
$vs = Get-PaceView $slow $null $nowP
Check 'pace: slow user lasts until reset with ~80% left' (-not $slow.runs_out -and [Math]::Abs($slow.left_at_reset - 80) -lt 1e-6 -and $vs.title -eq 'Pace: 80% slower than even' -and $vs.level -eq 'green' -and $null -eq $vs.pill) "$($slow.left_at_reset) $($vs.title)"
$early = Get-PaceInfo ([pscustomobject]@{ used = 3; window_seconds = 604800; resets_at = '2026-11-18T23:30:00Z' }) @() $nowP
$fast = Get-PaceInfo ([pscustomobject]@{ used = 88; window_seconds = 604800; resets_at = '2026-11-17T12:00:00Z' }) @() $nowP
Check 'view: >=100% faster also shows the multiplier' (((Get-PaceView $fast $null $nowP).lines -join ' ') -match 'Speed right now: \d+% faster than even \(\d\.\d\u00D7\)\.') (Get-PaceView $fast $null $nowP).title
Check 'pace: first hour of the week -> too early to judge' ((Get-PaceView $early $null $nowP).title -eq 'Pace: too early to judge') (Get-PaceView $early $null $nowP).title
$lim = Get-PaceInfo ([pscustomobject]@{ used = 100; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP
Check 'pace: limit reached view' ($lim.limited -and (Get-PaceView $lim $null $nowP).title -eq 'Limit reached') ''
Check 'pace: past reset or missing data -> no pace' ($null -eq (Get-PaceInfo ([pscustomobject]@{ used = 5; window_seconds = 604800; resets_at = '2026-11-01T00:00:00Z' }) @() $nowP) -and $null -eq (Get-PaceInfo ([pscustomobject]@{ used = $null; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP)) ''
$ses = Get-PaceInfo ([pscustomobject]@{ used = 90; window_seconds = 18000; resets_at = '2026-11-12T02:00:00Z' }) @() $nowP
$vs2 = Get-PaceView $slow $ses $nowP
Check 'pace: 5-hour window running out in 20m is reported' ($ses.runs_out -and [Math]::Abs($ses.run_out_in_h - 1 / 3.0) -lt 1e-6 -and ($vs2.lines -join ' ') -match '5-hour window: 90% used; at this speed it runs out .* \(in 20m\)') ($vs2.lines -join ' || ')


# ---- card v3: pace box, reset lines, row labels
$dotc = [string][char]0x00B7
$sm = Get-PaceSummary $p $nowP
Check 'pace box: running out -> "Too fast" in red, run-out time, used and week gone' ($sm.status -eq 'Too fast' -and $sm.level -eq 'red' -and $sm.text -match "^At this rate it runs out \w{3} \d\d:\d\d $dotc 60% used, 50% of the week gone$" -and [Math]::Abs($sm.fill - 0.6) -lt 1e-9 -and [Math]::Abs($sm.marker - 0.5) -lt 1e-9) $sm.text
$ss = Get-PaceSummary $slow $nowP
Check 'pace box: lasting -> "On pace" and still the finish time at this rate (far off -> with the date)' ($ss.status -eq 'On pace' -and $ss.level -eq 'green' -and $ss.text -match "^At this rate it runs out \w{3} \d{1,2} \w{3}, \d\d:\d\d, after the reset $dotc 10% used, 50% of the week gone$") $ss.text
$cs = Get-PaceSummary (Get-PaceInfo ([pscustomobject]@{ used = 49; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP) $nowP
Check 'pace box: cutting close -> finish time just after the reset (49/84 %/h -> 87.4 h)' ($cs.status -eq 'Cutting close' -and $cs.text -match "^At this rate it runs out \w{3} \d\d:\d\d, after the reset $dotc 49% used, 50% of the week gone$") $cs.text
$idle = Get-PaceInfo $wk @(@{ t = $nU - 4 * 3600; u = 60; r = $rU }) $nowP
Check 'pace box: no use in the last hours -> lasts until the reset, no fake time' ((Get-PaceSummary $idle $nowP).text -like 'No use lately, so it lasts until the reset*') (Get-PaceSummary $idle $nowP).text
$close = Get-PaceInfo ([pscustomobject]@{ used = 49; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP
Check 'pace box: lasts with under 5% to spare -> "Cutting close" (amber)' ((Get-PaceSummary $close $nowP).status -eq 'Cutting close' -and (Get-PaceSummary $close $nowP).level -eq 'amber') (Get-PaceSummary $close $nowP).status
Check 'pace box: first hour -> "Too early to tell" (gray); limit -> "Limit reached" with reset' ((Get-PaceSummary $early $nowP).status -eq 'Too early to tell' -and (Get-PaceSummary $early $nowP).level -eq 'gray' -and (Get-PaceSummary $lim $nowP).status -eq 'Limit reached' -and (Get-PaceSummary $lim $nowP).text -match '^Resets ') ''
Check 'pace box: no pace -> no box' ($null -eq (Get-PaceSummary $null $nowP)) ''
# No 5-hour session running (no reset time, or it passed): the session box still shows, gray, with the share used.
$idleS = Get-IdleSessionSummary ([pscustomobject]@{ used = 0; left = 100; window_seconds = 18000; resets_at = $null }) $nowP
Check 'session box: no session running -> "No session" box, gray, 5-hour label' ($null -ne $idleS -and $idleS.status -eq 'No session' -and $idleS.level -eq 'gray' -and $idleS.label -eq 'PACE THIS 5-HOUR SESSION' -and $idleS.text -like '0% used*next message') $(if ($idleS) { $idleS.text })
$pastS = Get-IdleSessionSummary ([pscustomobject]@{ used = 40; window_seconds = 18000; resets_at = $nowP.AddMinutes(-5).ToString('o') }) $nowP
Check 'session box: reset already passed -> "No session" box' ($null -ne $pastS -and $pastS.status -eq 'No session') ''
Check 'session box: a running session keeps its real pace (no idle box)' ($null -eq (Get-IdleSessionSummary ([pscustomobject]@{ used = 40; window_seconds = 18000; resets_at = $nowP.AddHours(2).ToString('o') }) $nowP) -and $null -eq (Get-IdleSessionSummary $null $nowP)) ''
$srcW = Get-Content -Raw -Encoding UTF8 (Join-Path $Dir 'claude-usage-widget.ps1')
Check 'card falls back to the idle session box when the session has no pace' ($srcW -match 'Get-IdleSessionSummary \$d\.session') ''
Check 'pace box: weekly box is labelled for the week' ($sm.label -eq 'PACE THIS WEEK') $sm.label
# 5-hour session box: 2.5 h of 5 gone, 90% used -> 36 %/h, runs out in 10/36 h (16.7 min), before the reset.
$sesP = Get-PaceInfo ([pscustomobject]@{ used = 90; window_seconds = 18000; resets_at = '2026-11-12T02:30:00Z' }) @() $nowP
$sesS = Get-PaceSummary $sesP $nowP
Check 'session box: "Too fast", labelled 5-hour session, run-out time, session gone' ($sesS.label -eq 'PACE THIS 5-HOUR SESSION' -and $sesS.status -eq 'Too fast' -and $sesS.level -eq 'red' -and $sesP.runs_out -and [Math]::Abs($sesP.run_out_in_h - 10 / 36.0) -lt 1e-6 -and $sesS.text -match "^At this rate it runs out \w{3} \d\d:\d\d $dotc 90% used, 50% of the session gone$") "$($sesS.label) | $($sesS.text)"
$sesSlow = Get-PaceSummary (Get-PaceInfo ([pscustomobject]@{ used = 20; window_seconds = 18000; resets_at = '2026-11-12T02:30:00Z' }) @() $nowP) $nowP
Check 'session box: slow use -> "On pace" and still the finish time after the reset' ($sesSlow.status -eq 'On pace' -and $sesSlow.text -match "^At this rate it runs out \w{3} \d\d:\d\d, after the reset $dotc 20% used, 50% of the session gone$") $sesSlow.text
$rl = Format-ResetLine '2026-11-15T12:00:00Z' $now
$rlDay = ([DateTime]::SpecifyKind([DateTime]'2026-11-15T12:00:00', 'Utc')).ToLocalTime().ToString('ddd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
Check 'reset line: local day name and time, "Resets Sun 12:00 · in 3d 0h" (no break inside the span)' ($rl -eq ("Resets $rlDay $dotc in 3d" + [char]0x00A0 + '0h')) $rl
$rwFar = Format-ResetWhen '2026-11-19T12:00:00Z' $now
Check 'reset time: day name within 6 days, day and date further out, empty if unknown' ((Format-ResetWhen '2026-11-15T12:00:00Z' $now) -eq $rlDay -and $rwFar -match '^\w{3} \d{1,2} \w{3}, \d\d:\d\d$' -and (Format-ResetWhen $null $now) -eq '') $rwFar

# ---- card size rule: exactly 80% x 80% of the full monitor (physical px, round half away from zero), within the
# work area less 16 DIP each side (80% never reaches it on a normal screen), fixed whatever the content; 2 columns from 760
$cl1 = Get-CardLayout 1536 960 1536 872; $cl2 = Get-CardLayout 2560 1440 2560 1352; $cl3 = Get-CardLayout 900 600 900 600; $cl4 = Get-CardLayout 560 400 560 400
Check 'card size: laptop monitor 1536x960 (work area 1536x872) -> exactly 1229 x 768, 2 columns, pace boxes stacked' ($cl1.width -eq 1229 -and $cl1.height -eq 768 -and $cl1.columns -eq 2 -and $cl1.column_width -eq 577 -and $cl1.row_columns -eq 1 -and $cl1.pace_stacked -and $cl1.pace_details -and $cl1.chart_height -eq 170 -and $cl1.chart_min_height -eq 90) "$($cl1.width) x $($cl1.height) $($cl1.columns) $($cl1.column_width)"
Check 'card size: Dell monitor 2560x1440 (work area 2560x1352) -> exactly 2048 x 1152, pace boxes and limit rows side by side' ($cl2.width -eq 2048 -and $cl2.height -eq 1152 -and $cl2.columns -eq 2 -and $cl2.column_width -eq 987 -and $cl2.chart_width -eq 987 -and -not $cl2.pace_stacked -and $cl2.row_columns -eq 2 -and $cl2.pace_details -and $cl2.chart_height -eq 170) "$($cl2.width) x $($cl2.height) $($cl2.columns) $($cl2.column_width)"
$cl80 = @(@(1024, 768), @(1280, 720), @(1366, 768), @(1920, 1080), @(3840, 2160) | Where-Object { $l = Get-CardLayout $_[0] $_[1] $_[0] ($_[1] - 88); $l.width -ne [Math]::Round($_[0] * 0.8, [MidpointRounding]::AwayFromZero) -or $l.height -ne [Math]::Round($_[1] * 0.8, [MidpointRounding]::AwayFromZero) } | ForEach-Object { $_ -join 'x' })
Check 'card size: exactly round(0.8 x monitor) both ways on common screens, no 600 DIP floor, work area less 32 DIP caps it' ($cl80.Count -eq 0 -and $cl3.width -eq 720 -and $cl3.height -eq 480 -and $cl3.columns -eq 1 -and $cl3.row_columns -eq 2 -and -not $cl3.pace_details -and $cl4.width -eq 448 -and $cl4.height -eq 320 -and (Get-CardLayout 40 400 40 400).width -eq 8 -and (Get-CardLayout 1536 960 1536 700).height -eq 668) "off=$($cl80 -join ',') $($cl3.width) $($cl4.width)"
$cl225 = Get-CardLayout 3840 2400 3840 2190 2.25
Check 'card size: 3840x2400 at 225% -> 3072 x 1920 px (1365.3 x 853.3 DIP): rounded in pixels, not in DIP' ([Math]::Round($cl225.width * 2.25) -eq 3072 -and [Math]::Round($cl225.height * 2.25) -eq 1920) "$($cl225.width) x $($cl225.height)"
Check 'card size: 2 columns from 760 DIP (a 950 DIP monitor)' ((Get-CardLayout 949 1000 949 1000).columns -eq 1 -and (Get-CardLayout 950 1000 950 1000).columns -eq 2) ''
Check 'card fit: the chart is never shorter than 90 DIP' ($srcW -match 'if \(\$h -lt \$lay\.chart_min_height\) \{ \$ui\.ChartPanel\.Visibility = ''Collapsed'' \}') ''
Check 'card fit: fixed height (Card.Height, not a cap) and the chart grows into spare height' ($srcW -match '\$ui\.Card\.Height = \$Layout\.height' -and $srcW -match '\$step = \[Math\]::Floor\(-\$over \+ \[Math\]::Max\(0\.0, \$lr\)\)') ''
Check 'card: never clickable (IsHitTestVisible False), so no click area can lie outside it' ($script:CardXaml -match 'IsHitTestVisible="False"' -and $srcW -notmatch 'CardWindow\.IsHitTestVisible\s*=\s*\$true') ''

# ---- accent text: every product accent stays readable on both themes (>= 4.5:1), never pink
$acOk = $true; $acInfo = @()
foreach ($ac in '#D97757', '#6E7BF2', '#3FB68B') {
    foreach ($bg in @(@('#FF2A2A40', $true), @('#FF18182A', $true), @('#FFFFFFFF', $false), @('#FFEEF1F8', $false))) {
        $tx = Get-AccentText $ac $bg[0] $bg[1]
        $cr = Get-ContrastRatio $tx $bg[0]
        if ($cr -lt 4.5) { $acOk = $false }
        $acInfo += ('{0} on {1}: {2} {3:N2}' -f $ac, $bg[0], $tx, $cr)
    }
}
Check 'accent text: Claude, Codex and Antigravity accents >= 4.5:1 on dark and light cards' $acOk ($acInfo -join '; ')
# Section headers: a clearly coloured band, its text >= 4.5:1, and a red accent's tint turned orange (never pink).
$htOk = $true; $htInfo = @()
foreach ($ac in '#D97757', '#6E7BF2', '#3FB68B') {
    foreach ($bg in @(@('#FF2A2A40', $true, 0.18), @('#FFFFFFFF', $false, 0.28))) {
        $ht = Get-HeaderTint $ac $bg[0] $bg[2]
        $tx = Get-AccentText $ac $ht $bg[1] 4.6
        $cr = Get-ContrastRatio $tx $ht
        if ($cr -lt 4.5 -or $ht -eq $bg[0]) { $htOk = $false }
        $htInfo += ('{0} on {1}: tint {2}, text {3} {4:N2}' -f $ac, $bg[0], $ht, $tx, $cr)
    }
}
Check 'section headers: tinted band per accent, text >= 4.5:1 on dark and light' $htOk ($htInfo -join '; ')
$ctl = Get-HeaderTint '#D97757' '#FFFFFFFF' 0.28
$ctR = [Convert]::ToInt32($ctl.Substring(3, 2), 16); $ctG = [Convert]::ToInt32($ctl.Substring(5, 2), 16); $ctB = [Convert]::ToInt32($ctl.Substring(7, 2), 16)
Check 'section headers: the Claude tint is orange (red > green > blue), not pink' ($ctR -gt $ctG -and $ctG -gt $ctB -and ($ctG - $ctB) -ge 10) $ctl
Check 'chart: the reset label sits above the plot, not inside it' ($srcW -match 'ChartReset\.Text = ' -and $srcW -notmatch 'SetLeft\(\$rt') ''
Check 'contrast ratio: white on black is 21:1' ([Math]::Abs((Get-ContrastRatio '#FFFFFF' '#000000') - 21) -lt 1e-9) ''

# ---- limit rows: every per-model limit gets a row with its 24-hour change; nothing is cut
$lrS = @(@{ t = $nU - 20 * 3600; u = 10; r = $rU }, @{ t = $nU - 2 * 3600; u = 15; r = $rU })
$lr = Get-LimitRowModel "Weekly $dotc Opus" ([pscustomobject]@{ used = 21; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) $lrS $nowP
Check 'limit row: label, "21% used", reset line and "+11 pts in 20h"' ($lr.used_text -eq '21% used' -and $lr.level -eq 'green' -and $lr.reset -like 'Resets *' -and $lr.trend -eq ('+11 pts in 20h' -replace ' in 20h', (' in ' + ((Format-Span 20) -replace ' ', [char]0x00A0)))) "$($lr.used_text) | $($lr.reset) | $($lr.trend)"
$lrFlat = Get-LimitRowModel 'x' ([pscustomobject]@{ used = 10.2; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @(@{ t = $nU - 23 * 3600; u = 10; r = $rU }) $nowP
$lrSes = Get-LimitRowModel 'x' ([pscustomobject]@{ used = 50; window_seconds = 18000; resets_at = '2026-11-12T02:00:00Z' }) $lrS $nowP
$lrNone = Get-LimitRowModel 'x' $null @() $nowP
Check 'limit row: "no change in 24h"; no trend for a 5-hour window; no reading -> "no reading yet"' ($lrFlat.trend -eq 'no change in 24h' -and $null -eq $lrSes.trend -and $lrNone.used_text -eq 'no reading yet' -and $lrNone.fraction -eq 0) "$($lrFlat.trend) | $($lrSes.trend) | $($lrNone.used_text)"
$six = @(1..6 | ForEach-Object { Get-LimitRowModel "Weekly $dotc Model $_" ([pscustomobject]@{ used = 10 * $_; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP })
Check 'limit rows: 6 per-model limits -> 6 rows, none cut' ($six.Count -eq 6 -and @($six | Where-Object { $_.used_text -like '*% used' }).Count -eq 6) $six.Count
Check 'card: every scoped limit becomes a row (no "+N more" cut)' ($srcW -match 'foreach \(\$s in @\(\$d\.scoped\)\) \{\s+if \(\$null -eq \$s\) \{ continue \}\s+\$mSamples' -and $srcW -notmatch '\+\{0\} more') ''
Check 'reset line: past -> reset due; unknown -> nothing' ((Format-ResetLine '2026-11-01T00:00:00Z' $now) -like 'Reset due*' -and $null -eq (Format-ResetLine $null $now)) ''
Check 'row labels match the card: weekly / session / per-model' ((Get-WindowLabel 'weekly' $null 604800 'claude') -eq "Weekly $dotc all models" -and (Get-WindowLabel 'weekly' $null 604800 'codex') -eq 'Weekly limit' -and (Get-WindowLabel 'session' $null 18000 'claude') -eq "Current session $dotc 5 hours" -and (Get-WindowLabel 'weekly' 'Fable' 604800 'claude') -eq "Weekly $dotc Fable") ''
Check 'row labels: Antigravity names the Gemini pool, keeps a scoped name that names its window' ((Get-WindowLabel 'weekly' $null 604800 'antigravity') -eq "Gemini $dotc week" -and (Get-WindowLabel 'session' $null 18000 'antigravity') -eq "Gemini $dotc 5 hours" -and (Get-WindowLabel 'weekly' "Claude and GPT $dotc week" 604800 'antigravity') -eq "Claude and GPT $dotc week" -and (Get-WindowLabel 'session' "Claude and GPT $dotc 5 hours" 18000 'antigravity') -eq "Claude and GPT $dotc 5 hours") ''
Check 'used share: "<1%" for a trace, whole numbers otherwise' ((Format-UsedShare 0.3) -eq '<1%' -and (Format-UsedShare 44.5) -eq '45%' -and (Format-UsedShare 0) -eq '0%') ''
# QA-02 / 05 / 07 regressions
$q2now = [DateTime]::SpecifyKind([DateTime]'2026-11-18T03:20:00', 'Utc')
$q2w = [pscustomobject]@{ used = 2; window_seconds = 604800; resets_at = $q2now.AddHours(167.67).ToString('o') }
$q2p = Get-PaceInfo $q2w @() $q2now
Check 'QA-02: no "run out early" alert in the first hour (speed not judged yet)' ($q2p.runs_out -and $null -eq $q2p.speed_pct -and @(Get-AlertsDue ([pscustomobject]@{ stale = $false; weekly = $q2w; session = $null }) $q2p (ConvertTo-Settings $null 60 $q2now) @{} 'Claude' $q2now | Where-Object { $_.title -match 'run out early' }).Count -eq 0) ''
$q5now = [DateTime]::SpecifyKind([DateTime]'2026-11-18T15:00:00', 'Utc'); $q5r = ConvertTo-Unix ([DateTime]::SpecifyKind([DateTime]'2026-11-21T15:00:00', 'Utc'))
$q5b = Get-DailyBudget ([pscustomobject]@{ used = 60; window_seconds = 604800; resets_at = '2026-11-21T15:00:00Z' }) @(@{ t = $q5r - 5 * 86400 + 3600; u = 20; r = $q5r }) $q5now
Check 'QA-05: a reading from days before midnight does not count as today''s use' ($null -eq $q5b -or $q5b.used_today -lt 10) "$($q5b.used_today)"
Check 'QA-07: 99.6% used reads "99%" (matches "<1%" left), 100 reads "100%"' ((Format-UsedShare 99.6) -eq '99%' -and (Format-UsedShare 100) -eq '100%') (Format-UsedShare 99.6)
$wsrc = [IO.File]::ReadAllText($Widget); $usrc = [IO.File]::ReadAllText((Join-Path $Dir 'uninstall.ps1'))
Check 'QA-03 (source check: process start options): uninstall, collector and widget never hold the install folder as working directory' ($wsrc -match "-WorkingDirectory \`$env:USERPROFILE -ArgumentList @\('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File'" -and $wsrc -match '\$psi\.WorkingDirectory = \$env:USERPROFILE' -and $wsrc -match '\[Environment\]::CurrentDirectory = \$env:USERPROFILE' -and $usrc -match '\[Environment\]::CurrentDirectory = \$env:USERPROFILE') ''
$bo = { param($c) [pscustomobject]@{ error = [pscustomobject]@{ code = $c } } }
Check 'QA-06: a click during a 429/5xx backoff does not force a request (#73: behavior)' ((Test-InBackoff (& $bo 'http_429')) -and (Test-InBackoff (& $bo 'http_503')) -and -not (Test-InBackoff (& $bo 'http_401')) -and -not (Test-InBackoff (& $bo 'auth_expired')) -and -not (Test-InBackoff $null) -and -not (Test-InBackoff ([pscustomobject]@{ error = $null })) -and $wsrc.Contains('Start-Refresh (-not (Test-InBackoff $script:Data))')) ''
# Pill/hero show the limit that runs out first
$bn = [DateTime]::SpecifyKind([DateTime]'2026-11-14T12:00:00', 'Utc')
$bw = { param($u) [pscustomobject]@{ used = $u; window_seconds = 604800; resets_at = '2026-11-18T12:00:00Z' } }
$bs = { param($u, $r = '2026-11-14T14:00:00Z') [pscustomobject]@{ used = $u; window_seconds = 18000; resets_at = $r } }
Check 'binding limit: 5-hour session with less left wins' ((Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 45); session = (& $bs 80) }) $bn).kind -eq 'session' -and (Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 45); session = (& $bs 80) }) $bn).left -eq 20) ''
Check 'binding limit: weekly when it has less left, on a tie, or when the session reset passed or is missing' ((Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 70); session = (& $bs 10) }) $bn).kind -eq 'weekly' -and (Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 50); session = (& $bs 50) }) $bn).kind -eq 'weekly' -and (Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 45); session = (& $bs 90 '2026-11-14T11:00:00Z') }) $bn).kind -eq 'weekly' -and (Get-BindingLimit ([pscustomobject]@{ weekly = (& $bw 45); session = $null }) $bn).kind -eq 'weekly') ''
# ---- history
$h = New-History
$d1 = [pscustomobject]@{ stale = $false; fetched_at = '2026-11-12T00:00:00Z'; weekly = $wk; session = $null }
$a1 = Add-HistorySample $h $d1
$a2 = Add-HistorySample $h ([pscustomobject]@{ stale = $false; fetched_at = '2026-11-12T00:02:00Z'; weekly = $wk; session = $null })
$a3 = Add-HistorySample $h ([pscustomobject]@{ stale = $true; fetched_at = '2026-11-12T00:09:00Z'; weekly = $wk; session = $null })
$a4 = Add-HistorySample $h ([pscustomobject]@{ stale = $false; fetched_at = '2026-11-12T00:06:00Z'; weekly = $wk; session = $null })
Check 'history: first kept, <5 min skipped, stale skipped, 5+ min kept' ($a1 -and -not $a2 -and -not $a3 -and $a4 -and $h.w.Count -eq 2 -and $h.s.Count -eq 0) "$a1 $a2 $a3 $a4 count=$($h.w.Count)"
$h3 = New-History
[void](Add-HistorySample $h3 ([pscustomobject]@{ stale = $false; fetched_at = '2026-11-13T00:00:00Z'; weekly = $wk; session = $null }))   # clock a day ahead
$added3 = @(0..11 | Where-Object { Add-HistorySample $h3 ([pscustomobject]@{ stale = $false; fetched_at = ([DateTime]'2026-11-12T00:00:00Z').ToUniversalTime().AddMinutes(5 * $_).ToString('o'); weekly = $wk; session = $null }) }).Count
Check 'QA-03 #91: after a clock ran a day ahead, new 5-minute samples are kept again' ($added3 -eq 12 -and $h3.w.Count -eq 12) "added=$added3 rows=$($h3.w.Count)"
[void]$h.w.Insert(0, @{ t = $nU - 20 * 86400; u = 1; r = $rU - 3 * 604800 })
$hp = Join-Path $Root 'history.json'
[IO.File]::WriteAllText($hp, (ConvertTo-HistoryJson $h $nU))
$h2 = Read-History $hp
Check 'history: JSON round trip keeps rows, prunes >15 days' ($h2.w.Count -eq 2 -and $h2.w[0].u -eq 60 -and $h2.w[0].r -eq $rU) ([IO.File]::ReadAllText($hp))
[IO.File]::WriteAllText($hp, 'not json')
Check 'history: corrupt file -> empty history, no crash' ((Read-History $hp).w.Count -eq 0) ''
Check '#75: corrupt history kept as .corrupt' ((Test-Path -LiteralPath "$hp.corrupt") -and [IO.File]::ReadAllText("$hp.corrupt") -eq 'not json') ''
$jp = Join-Path $Root 'atomic.json'
[IO.File]::WriteAllText($jp, '{broken')
$rj = Read-JsonFile $jp
Write-AtomicText $jp '{"a":1}'; Write-AtomicText $jp '{"a":2}'
Check '#75: unreadable settings kept as .corrupt; atomic write replaces, no BOM, no temp left' ($null -eq $rj -and [IO.File]::ReadAllText("$jp.corrupt") -eq '{broken' -and [IO.File]::ReadAllText($jp) -eq '{"a":2}' -and [IO.File]::ReadAllBytes($jp)[0] -eq 123 -and @(Get-ChildItem -LiteralPath $Root -Filter 'atomic.json.*.tmp').Count -eq 0) ([IO.File]::ReadAllText($jp))

# ---- placement clearance (physical px; tray from 1541, anchor pill 1378-1533)
$tray = [pscustomobject]@{ Left = 1541; Top = 1140; Right = 1920; Bottom = 1200 }
$anc = [pscustomobject]@{ Left = 1378; Top = 1146; Right = 1533; Bottom = 1194 }
Check 'clear: pill over the tray chevron moves left of it' ((Get-ClearX 1445 1146 155 48 $tray $null) -eq (1541 - 8 - 155)) (Get-ClearX 1445 1146 155 48 $tray $null)
Check 'clear: pill already clear is not moved' ((Get-ClearX 900 1146 155 48 $tray $null) -eq 900) ''
Check 'clear: Codex over the Claude pill moves left of it' ((Get-ClearX 1300 1146 155 48 $tray $anc) -eq (1378 - 8 - 155)) (Get-ClearX 1300 1146 155 48 $tray $anc)
Check 'clear: other rows (vertical taskbar etc.) untouched' ((Get-ClearX 1445 100 155 48 $tray $anc) -eq 1445) ''

# ---- /usage text fallback (collector, fake CLI printing Claude Code's /usage text)
$usageTxt = Join-Path $Root 'usage.txt'
[IO.File]::WriteAllText($usageTxt, "You are currently using your subscription`r`n`r`nCurrent session: 35% used - resets 11:39pm (America/Chicago)`r`nCurrent week (all models): 29% used - resets Dec 30, 6:59pm (America/Chicago)`r`nCurrent week (Fable): 2% used - resets Dec 30, 6:59pm (America/Chicago)`r`n`r`nWhat's contributing to your usage?`r`n")
$fakeUsage = Join-Path $Root 'fake-claude-usage.cmd'
[IO.File]::WriteAllText($fakeUsage, "@echo off`r`necho %*>>""$calls""`r`ntype ""$usageTxt""`r`n")
Set-Creds $future
Remove-Item $calls, (Join-Path $Root 'cache\collector-state.json') -Force -ErrorAction SilentlyContinue
$off = Run @('-TestHttpStatus', '-2', '-Force') $cfg $fakeUsage
Check '#34: offline (DNS/connect failure) -> CLI fallback not run, network error' ($off.diag -match 'cli=none' -and -not (Test-Path $calls) -and $off.json.error.code -eq 'network' -and $off.code -ge 2) $off.diag
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force -ErrorAction SilentlyContinue
$u = Run @('-TestHttpStatus', '429', '-Force') $cfg $fakeUsage
Check '/usage fallback on 429: fresh reading from Claude Code, with notice' ($u.code -eq 0 -and $u.json.source -eq 'cli' -and $u.json.stale -eq $false -and $u.json.weekly.used -eq 29 -and $u.json.session.used -eq 35 -and $u.json.notice -match 'rate limiting') "$($u.diag) | $($u.json.notice)"
Check '/usage fallback: per-model limit (Fable) kept as scoped weekly' (@($u.json.scoped).Count -eq 1 -and $u.json.scoped[0].name -eq 'Fable' -and $u.json.scoped[0].kind -eq 'weekly' -and $u.json.scoped[0].used -eq 2) ($u.json.scoped | ConvertTo-Json -Compress)
$exp = [DateTime]::SpecifyKind((New-Object DateTime ((Get-Date).Year, 12, 30, 18, 59, 0)), 'Local').ToUniversalTime()
if ($exp -lt (Get-Date).ToUniversalTime().AddDays(-2)) { $exp = $exp.AddYears(1) }
Check '/usage fallback: reset "Dec 30, 6:59pm" read as local time' ($u.json.weekly.resets_at -eq $exp.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) $u.json.weekly.resets_at
$u2 = Run @('-TestHttpStatus', '429', '-Force') $cfg $fakeUsage
Check '/usage fallback: reading reused for 3 min (CLI not run again)' ($u2.json.source -eq 'cli' -and $u2.diag -match 'cli=reused') $u2.diag
Remove-Item (Join-Path $Root 'cache\collector-state.json') -Force
$u3 = Run @('-TestHttpStatus', '503', '-Force', '-TestNowUnix', ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 400)) $cfg $fakeFail
Check '/usage fallback: unreadable CLI output -> last reading shown stale' ($u3.code -eq 2 -and $u3.json.stale -eq $true -and $u3.diag -match 'cli=unparsed') $u3.diag
# QA-04 regression: during a 5xx backoff the /usage fallback is used, like during a 429 backoff
$q4a = Run @('-TestHttpStatus', '503', '-Force') $cfg $fakeUsage
$q4 = Run @('-TestNowUnix', [string]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 100)) $cfg $fakeUsage   # cache expired, backoff still on
Check 'QA-04: 5xx backoff -> reading from Claude Code /usage, not stale' ($q4.json.source -eq 'cli' -and $q4.json.stale -eq $false -and $q4.diag -match 'backoff' -and $q4.json.notice -match 'unavailable') "$($q4a.diag) || $($q4.diag) | $($q4.json.source)"
$u4 = Run @('-TestHttpStatus', '429', '-Force', '-NoRenew') $cfg $fakeUsage
Check '-NoRenew also disables the /usage fallback' ($u4.json.source -ne 'cli') $u4.diag
# The real .claude.json often holds keys that differ only in case (project paths), which Windows PowerShell's
# ConvertFrom-Json refuses: the account must still be known, so the reading is cached and the next poll has data.
$dupHome = Join-Path $Root 'dup-home'; [void](New-Item -ItemType Directory -Path $dupHome -Force)
Copy-Item (Join-Path $cfg '.credentials.json') $dupHome
[IO.File]::WriteAllText((Join-Path $dupHome '.claude.json'), '{"projects":{"C:/Windows/System32":{},"C:/Windows/system32":{}},"oauthAccount":{"accountUuid":"fixture-acct-A","organizationUuid":"fixture-org"}}', $utf8)
$keepCache = $cache; $cache = Join-Path $Root 'dup-cache\usage-cache.json'
try {
    $dp1 = Run @('-TestHttpStatus', '429', '-Force') $dupHome $fakeUsage
    $dp2 = Run @('-TestHttpStatus', '429', '-Force') $dupHome $fakeFail   # CLI not run again within 3 min
} finally { $cache = $keepCache }
Check 'case-duplicate keys in .claude.json: reading cached, next poll still has data' ($dp1.json.source -eq 'cli' -and (Test-Path (Join-Path $Root 'dup-cache\usage-cache.json')) -and $dp2.json.source -eq 'cli' -and $dp2.json.weekly.used -eq 29) "$($dp1.diag) || $($dp2.diag)"

# ---- settings
$sd = ConvertTo-Settings $null 120
Check 'settings: defaults (2 min, countdown pill, no details, alerts at 25/10, every taskbar)' ($sd.poll -eq 120 -and $sd.pill -eq 'countdown' -and -not $sd.details -and $sd.alerts -and (@($sd.alert_at) -join ',') -eq '25,10' -and $sd.all_taskbars -and -not $sd.compact) ''
$sj = '{"placement":"manual","x":5,"y":6,"poll":7,"pill":"nonsense","compact":true,"alerts":false,"alert_at":[],"alert_runout":false,"all_taskbars":false}' | ConvertFrom-Json
$sv = ConvertTo-Settings $sj 120
Check 'settings: invalid values fall back; empty threshold list stays empty' ($sv.placement -eq 'manual' -and $sv.x -eq 5 -and $sv.poll -eq 120 -and $sv.pill -eq 'countdown' -and $sv.compact -and -not $sv.alerts -and @($sv.alert_at).Count -eq 0 -and -not $sv.all_taskbars) (@($sv.alert_at).Count)

$sm1 = ConvertTo-Settings ('{"pill":"budget","details":true}' | ConvertFrom-Json) 60
$sm2 = ConvertTo-Settings ('{"v":2,"pill":"budget"}' | ConvertFrom-Json) 60
Check 'settings: pre-v2 file moves to the countdown pill; a v2 choice of budget stays; details persists' ($sm1.pill -eq 'countdown' -and $sm1.details -and $sm2.pill -eq 'budget') "$($sm1.pill) $($sm2.pill)"
# QA-01 regression: damaged settings values never stop the widget from starting
$bad = $null; $bs = $null
try { $bs = ConvertTo-Settings ('{"placement":"manual","x":"abc","y":5,"poll":"abc","v":"abc","pill":"budget","alert_at":["abc",25,"10"]}' | ConvertFrom-Json) 60 $nowP } catch { $bad = $_.Exception.Message }
Check 'QA-01: text where numbers belong -> defaults, no exception' ($null -eq $bad -and $bs.placement -eq 'auto' -and $bs.poll -eq 60 -and $bs.pill -eq 'countdown' -and (@($bs.alert_at) -join ',') -eq '25,10') "$bad"
$bad2 = $null; try { $bs2 = ConvertTo-Settings ('{"snooze_until":1e30,"x":1e300,"y":1,"placement":"manual"}' | ConvertFrom-Json) 60 $nowP; [void](Format-SnoozeEnd $bs2.snooze_until $nowP) } catch { $bad2 = $_.Exception.Message }
Check 'QA-01: far-future snooze / huge position -> ignored, no exception' ($null -eq $bad2 -and $bs2.snooze_until -eq 0 -and $bs2.placement -eq 'auto') "$bad2"
Check 'QA-01: JSON that is not an object (array root) -> defaults' ((ConvertTo-Settings ('[1,2]' | ConvertFrom-Json) 60 $nowP).poll -eq 60) ''
# Invoke-Alerts: an alert Windows refused is not marked as shown; it is retried after 15 minutes
function Show-Toast { param($Title, $Text) $script:ToastCalls++; return $script:ToastOk }
function Get-WindowSamples { param($Key) return @() }
function Save-AlertsSent { $script:AlertSaves++ }
$script:Settings = ConvertTo-Settings $null 60; $script:ProductName = 'Claude'; $script:AlertsSent = @{}; $script:AlertRetryAt = @{}
$script:ToastCalls = 0; $script:AlertSaves = 0; $script:ToastOk = $false
$iaData = [pscustomobject]@{ stale = $false; weekly = [pscustomobject]@{ used = 95; window_seconds = 604800; resets_at = [DateTime]::UtcNow.AddHours(30).ToString('o') }; session = $null }
Invoke-Alerts $iaData; $iaFirst = $script:ToastCalls; Invoke-Alerts $iaData
Check 'alerts: a refused toast stays due (not marked shown) and is not retried within 15 min' ($iaFirst -ge 1 -and $script:AlertsSent.Count -eq 0 -and $script:ToastCalls -eq $iaFirst -and $script:AlertSaves -eq 0) "calls=$($script:ToastCalls) sent=$($script:AlertsSent.Count)"
$script:AlertRetryAt = @{}; $script:ToastOk = $true
Invoke-Alerts $iaData
Check 'alerts: once Windows shows it, the alert is recorded and saved' ($script:AlertsSent.Count -ge 1 -and $script:ToastCalls -eq 2 * $iaFirst -and $script:AlertSaves -eq 1) "calls=$($script:ToastCalls) sent=$($script:AlertsSent.Count)"
$src0 = [IO.File]::ReadAllText($Widget)
$fa1 = $(try { Format-AlertAt @(25, 10) } catch { 'missing' }); $fa0 = $(try { Format-AlertAt @() } catch { 'missing' })
Check 'QA-08 #96: alert thresholds are shown as share used' ($fa1 -eq '75%, 90% used' -and $fa0 -eq '' -and $src0.Contains('$at = Format-AlertAt $s.alert_at') -and $src0.Contains('You will be told at {0}{1}.') -and -not $src0.Contains('{0} left{1}')) $fa1
$rf = [regex]::Match($src0, '(?s)function Start-Refresh \{.*?\n\}').Value; $cf = [regex]::Match($src0, '(?s)function Complete-Refresh \{.*?timed out.*?\n    \}').Value
Check 'QA-16 #104: a failed or timed-out manual refresh clears the refreshing flag' (([regex]::Matches($rf, 'ManualRefresh = \$false')).Count -eq 2 -and $cf -match 'ManualRefresh = \$false') ''
# ---- alerts
$aset = ConvertTo-Settings $null 60
$rk = [long][Math]::Round($rU / 3600.0)
$dat = { param($u, $su = $null, [bool]$stale = $false) [pscustomobject]@{ stale = $stale; weekly = [pscustomobject]@{ used = $u; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }; session = $(if ($null -ne $su) { [pscustomobject]@{ used = $su; window_seconds = 18000; resets_at = '2026-11-12T02:00:00Z' } } else { $null }) } }
$sent = @{}
$a1 = @(Get-AlertsDue (& $dat 89) $null $aset $sent 'Claude' $nowP)
Check 'alerts: 11% left -> one alert, marks the 25% threshold' ($a1.Count -eq 1 -and $a1[0].title -eq 'Claude: 89% of the weekly limit used' -and (@($a1[0].keys) -join ',') -eq "w:$rk`:25") "$($a1[0].title) | $($a1[0].keys -join ',')"
foreach ($k in $a1[0].keys) { $sent[$k] = 1 }
Check 'alerts: same level again -> nothing' (@(Get-AlertsDue (& $dat 89.5) $null $aset $sent 'Claude' $nowP).Count -eq 0) ''
$a2 = @(Get-AlertsDue (& $dat 92) $null $aset $sent 'Claude' $nowP)
Check 'alerts: crossing 10% -> one more alert' ($a2.Count -eq 1 -and $a2[0].title -match ': 92% of the weekly limit used' -and (@($a2[0].keys) -contains "w:$rk`:10")) ($a2 | ForEach-Object { $_.title })
$a3 = @(Get-AlertsDue (& $dat 95) $null $aset @{} 'Claude' $nowP)
Check 'alerts: first reading already below 10% -> a single alert, both thresholds marked' ($a3.Count -eq 1 -and @($a3[0].keys).Count -eq 2) ($a3[0].keys -join ',')
$fastP = Get-PaceInfo ([pscustomobject]@{ used = 60; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }) @() $nowP
$a4 = @(Get-AlertsDue (& $dat 60) $fastP $aset @{} 'Claude' $nowP)
Check 'alerts: on track to run out early (28 h before reset) -> run-out alert' ($a4.Count -eq 1 -and $a4[0].title -eq 'Claude: on track to run out early' -and $a4[0].text -match 'about 11% a day') "$($a4[0].title) | $($a4[0].text)"
$a5 = @(Get-AlertsDue (& $dat 20 92) $null $aset @{} 'Claude' $nowP)
Check 'alerts: 5-hour window at 8% left -> alert' ($a5.Count -eq 1 -and $a5[0].title -match '5-hour limit almost used \(92% used\)') ($a5 | ForEach-Object { $_.title })
$aoff = ConvertTo-Settings ('{"alerts":false}' | ConvertFrom-Json) 60
# #36 regression: the reported reset drifting across :30 is still the same window (no second alert)
$datR = { param($u, $reset) [pscustomobject]@{ stale = $false; weekly = [pscustomobject]@{ used = $u; window_seconds = 604800; resets_at = $reset }; session = $null } }
$dr1 = @(Get-AlertsDue (& $datR 89.5 '2026-11-15T12:35:00Z') $null $aset $sent 'Claude' $nowP)
$dr2 = @(Get-AlertsDue (& $datR 89.5 '2026-11-15T11:25:00Z') $null $aset $sent 'Claude' $nowP)
Check '#36: reset drifting 35 min later or earlier -> no repeat alert' ($dr1.Count -eq 0 -and $dr2.Count -eq 0) (($dr1 + $dr2) | ForEach-Object { $_.title })
$dr3 = @(Get-AlertsDue (& $datR 89 '2026-11-22T12:00:00Z') $null $aset $sent 'Claude' $nowP)
Check '#36: the next window still alerts' ($dr3.Count -eq 1) ''
Check '#36: Test-AlertSent matches only the neighbouring hours' ((Test-AlertSent @{ 's:100' = 1 } 's' 101) -and (Test-AlertSent @{ 's:100' = 1 } 's' 99) -and -not (Test-AlertSent @{ 's:100' = 1 } 's' 102) -and -not (Test-AlertSent @{ 'w:100:25' = 1 } 'w' 100 ':10')) ''
# #29 regression: a damaged alerts.json never stops the widget from starting
$script:AlertsPath = Join-Path $Root 'alerts.json'
[IO.File]::WriteAllText($script:AlertsPath, '{"w:1:25":"abc","w:1:10":1795000000,"s:2":null,"s:3":[1,2]}', $utf8)
$as1 = $null; $ase = $null; try { $as1 = Read-AlertsSent } catch { $ase = $_.Exception.Message }
Check '#29: bad values in alerts.json skipped, valid ones kept' ($null -eq $ase -and $as1.Count -eq 1 -and $as1['w:1:10'] -eq 1795000000) "$ase $($as1.Keys -join ',')"
[IO.File]::WriteAllText($script:AlertsPath, '[1,2]', $utf8)
$as2 = $null; $ase = $null; try { $as2 = Read-AlertsSent } catch { $ase = $_.Exception.Message }
Check '#29: alerts.json that is not an object -> empty set, no error' ($null -eq $ase -and $as2 -is [hashtable] -and $as2.Count -eq 0) $ase
# #32 regression: a saved or computed position is pulled back onto its monitor
$cp1 = Get-ClampedPosition 3000 900 160 40 0 0 1920 1080
$cp2 = Get-ClampedPosition -200 -50 160 40 0 0 1920 1080
$cp3 = Get-ClampedPosition 100 200 160 40 0 0 1920 1080
$cp4 = Get-ClampedPosition 5000 5000 160 40 0 0 0 0
Check '#32: off-screen pill clamped onto the monitor; inside or unknown monitor unchanged' ($cp1.x -eq 1760 -and $cp1.y -eq 900 -and $cp2.x -eq 0 -and $cp2.y -eq 0 -and $cp3.x -eq 100 -and $cp3.y -eq 200 -and $cp4.x -eq 5000) "$($cp1.x),$($cp1.y) $($cp2.x),$($cp2.y)"
Check 'alerts: off, or stale data -> nothing' (@(Get-AlertsDue (& $dat 95) $fastP $aoff @{} 'Claude' $nowP).Count -eq 0 -and @(Get-AlertsDue (& $dat 95 95 $true) $fastP $aset @{} 'Claude' $nowP).Count -eq 0) ''

# ---- today's budget (local midnight baseline)
$nowL = (Get-Date).Date.AddHours(15)
$nowB = $nowL.ToUniversalTime()
$resetB = $nowB.AddHours(84)
$rUB = ConvertTo-Unix $resetB
$midUB = ConvertTo-Unix ((Get-Date).Date.ToUniversalTime())
$wb = [pscustomobject]@{ used = 46; window_seconds = 604800; resets_at = $resetB.ToString('o') }
$b1 = Get-DailyBudget $wb @(@{ t = $midUB - 3600; u = 40; r = $rUB }, @{ t = $midUB + 3600; u = 42; r = $rUB }) $nowB
$expBudget = 60 / ((84 + 15) / 24.0)
Check 'budget: 60% left at midnight over 4.1 days = 14.5%/day; 6% used today' ($null -ne $b1 -and [Math]::Abs($b1.budget - $expBudget) -lt 1e-6 -and [Math]::Abs($b1.used_today - 6) -lt 1e-9 -and -not $b1.over) "$($b1.budget) $($b1.used_today)"
Check 'budget: no reading near midnight -> none (pill falls back to the countdown)' ($null -eq (Get-DailyBudget $wb @(@{ t = $midUB + 5 * 3600; u = 44; r = $rUB }) $nowB)) ''
$b2 = Get-DailyBudget ([pscustomobject]@{ used = 80; window_seconds = 604800; resets_at = $resetB.ToString('o') }) @(@{ t = $midUB - 60; u = 40; r = $rUB }) $nowB
Check 'budget: 40% used today -> over budget' ($b2.over) "$($b2.used_today) of $($b2.budget)"
$pvB = Get-PaceView (Get-PaceInfo $wb @() $nowB) $null $nowB $b1
Check 'view: today line in the pace box' (($pvB.lines -join ' ') -match 'Today: 6% used of a 15% daily budget\.') ($pvB.lines -join ' || ')

# ---- chart geometry (286 x 58, half-way through the week, 60% used, running out)
$g = Get-ChartGeometry $wk @(@{ t = $nU - 4 * 3600; u = 56; r = $rU }) $fastP $nowP 286 58
Check 'chart: starts at 0% at the window start, ends at now (x=143, y=23.2)' ($g.actual[0][0] -eq 0 -and $g.actual[0][1] -eq 58 -and $g.now[0] -eq 143 -and $g.now[1] -eq 23.2 -and @($g.actual).Count -eq 3) (($g.actual | ForEach-Object { "($($_[0]),$($_[1]))" }) -join ' ')
Check 'chart: even pace diagonal and a forecast to 100% at run-out' ($g.even[1][0] -eq 286 -and $g.even[1][1] -eq 0 -and $g.forecast[1][1] -eq 0 -and $g.forecast[1][0] -lt 286 -and $g.runs_out) (($g.forecast | ForEach-Object { "($($_[0]),$($_[1]))" }) -join ' ')
$gw = Get-ChartGeometry $wk @(@{ t = $nU - 4 * 3600; u = 56; r = $rU }) $fastP $nowP 722 110
$gTicks = @($gw.day_ticks); $gLabels = @($gw.day_labels)
$tickOk = $gTicks.Count -ge 6 -and $gTicks.Count -le 7 -and @($gTicks | Where-Object { $_ -le 0 -or $_ -ge 722 }).Count -eq 0
for ($ti = 1; $ti -lt $gTicks.Count; $ti++) { if ($gTicks[$ti] -le $gTicks[$ti - 1]) { $tickOk = $false } }
Check 'chart: a day tick at each local midnight, day names under the days, reset marker at the right edge' ($tickOk -and $gLabels.Count -ge 6 -and $gLabels.Count -le 8 -and @($gLabels | Where-Object { $_.text -notmatch '^\w{3}$' }).Count -eq 0 -and $gw.reset_x -eq 722) ("ticks=$($gTicks.Count) labels=" + (($gLabels | ForEach-Object { $_.text }) -join ','))
$gn = Get-ChartGeometry $wk @() $fastP $nowP 70 40
Check 'chart: no day name on a day narrower than 30 DIP' (@($gn.day_labels).Count -eq 0) @($gn.day_labels).Count

# ---- trends (per-model 24 h change, credit spend)
$tr = Get-Trend @(@{ t = $nU - 30 * 3600; u = 5; r = $rU }, @{ t = $nU - 20 * 3600; u = 10; r = $rU }, @{ t = $nU - 2 * 3600; u = 15; r = $rU }) 18 $nU 24 6 $rU
Check 'trend: +8 pts vs the oldest reading 6-24 h old' ([Math]::Abs($tr.delta - 8) -lt 1e-9 -and [Math]::Abs($tr.hours - 20) -lt 1e-9) "$($tr.delta) $($tr.hours)"
$tc = Get-Trend @(@{ t = $nU - 72 * 3600; v = 63750 }, @{ t = $nU - 3600; v = 62600 }) 62500 $nU 168 12
Check 'trend: credits spent over 3 days = -1,250' ($tc.delta -eq -1250) $tc.delta
$hm = New-History
$dm = [pscustomobject]@{ stale = $false; fetched_at = '2026-11-12T00:00:00Z'; weekly = $wk; session = $null; scoped = @([pscustomobject]@{ id = 'seven_day_fable'; name = 'Fable'; used = 2; window_seconds = 604800; resets_at = '2026-11-15T12:00:00Z' }); credits = [pscustomobject]@{ balance = 62500 }; extra_usage = $null }
[void](Add-HistorySample $hm $dm)
$hp2 = Join-Path $Root 'history2.json'
[IO.File]::WriteAllText($hp2, (ConvertTo-HistoryJson $hm $nU))
$hm2 = Read-History $hp2
Check 'history v2: per-model and credit series round-trip' ($hm2.m['seven_day_fable'].Count -eq 1 -and $hm2.m['seven_day_fable'][0].u -eq 2 -and $hm2.c.Count -eq 1 -and $hm2.c[0].v -eq 62500 -and $hm2.w.Count -eq 1) ([IO.File]::ReadAllText($hp2))
Check 'history v1 files still load' ((Read-History $hp).w.Count -ge 0) ''

# ---- alert snooze
$sz = ConvertTo-Settings $null 60
$sz.snooze_until = $nU + 3600
Check 'snooze: due alerts are held while snoozed' (@(Get-AlertsDue (& $dat 95) $fastP $sz @{} 'Claude' $nowP).Count -eq 0 -and (Test-Snoozed $sz $nowP)) ''
$sz.snooze_until = $nU - 1
Check 'snooze: once it ends the held alert shows' (@(Get-AlertsDue (& $dat 95) $fastP $sz @{} 'Claude' $nowP).Count -ge 1 -and -not (Test-Snoozed $sz $nowP)) ''
Check 'snooze: 1 hour = now + 3600 s' ((Get-SnoozeUntil '1h' $null $nowP) -eq $nU + 3600) ''
$mo = [DateTimeOffset]::FromUnixTimeSeconds([long](Get-SnoozeUntil 'morning' $null $nowP)).LocalDateTime
Check 'snooze: "tomorrow morning" ends at 08:00 local, in the future, within 1 day 8 h' ($mo.Hour -eq 8 -and $mo.Minute -eq 0 -and $mo -gt $nowP.ToLocalTime() -and ($mo - $nowP.ToLocalTime()).TotalHours -le 32) $mo
Check 'snooze: "until the weekly reset" = reset time; unknown reset -> not offered' ((Get-SnoozeUntil 'reset' $wk $nowP) -eq $rU -and $null -eq (Get-SnoozeUntil 'reset' $null $nowP)) ''
Check 'snooze: resume = 0' ((Get-SnoozeUntil 'off' $null $nowP) -eq 0) ''
$sj2 = ConvertTo-Settings ('{"snooze_until":1795000000}' | ConvertFrom-Json) 60 $nowP
Check 'snooze: saved end time survives a restart' ($sj2.snooze_until -eq 1795000000) $sj2.snooze_until
# ---- sign in again
$script:ProductKey = 'claude'
$si = Find-SignInCli
$expected = Test-Path (Join-Path $env:USERPROFILE '.local\bin\claude.exe')
Check 'sign in: Claude uses the official CLI "auth login"' ((-not $expected) -or ($si.args -eq 'auth login' -and $si.exe -like '*claude.exe')) "$($si.exe) $($si.args)"
$si2 = Invoke-IsolatedProfile { Find-SignInCli }
Check '#52: sign in falls back to the desktop app''s bundled Claude Code (newest)' (($si2.args -eq 'auth login' -and $si2.exe -like '*2.1.10*claude.exe')) "$($si2.exe)"

# ---- watchdog (#23): a widget that died or hung comes back; never after Exit, Start with Windows off or uninstall
$src = [IO.File]::ReadAllText($Widget)
$wdAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Dir 'watchdog.ps1'), [ref]$tok, [ref]$err)
foreach ($f in $wdAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-WatchdogAction' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$ok = @{ Installed = $true; StartupOn = $true; ExitedByUser = $false; Running = $true; HeartbeatAge = 20; Responding = $true; WasStale = $false }
function Wd($over) { $a = $ok.Clone(); foreach ($k in $over.Keys) { $a[$k] = $over[$k] }; (Get-WatchdogAction @a).action }
Check 'watchdog: widget gone -> start it' ((Wd @{ Running = $false }) -eq 'start') (Wd @{ Running = $false })
Check 'watchdog: healthy widget -> nothing' ((Wd @{}) -eq 'none') (Wd @{})
Check 'watchdog: after Exit -> stays closed' ((Wd @{ Running = $false; ExitedByUser = $true }) -eq 'none') ''
Check 'watchdog: Start with Windows off -> stays closed' ((Wd @{ Running = $false; StartupOn = $false }) -eq 'none') ''
Check 'watchdog: uninstalled -> nothing' ((Wd @{ Running = $false; Installed = $false }) -eq 'none') ''
Check 'watchdog: stale heartbeat once after sleep, responding -> wait (no restart)' ((Wd @{ HeartbeatAge = 3600 }) -eq 'none' -and (& { $a = $ok.Clone(); $a.HeartbeatAge = 3600; (Get-WatchdogAction @a).stale })) ''
Check 'watchdog: stale twice in a row -> replace' ((Wd @{ HeartbeatAge = 600; WasStale = $true }) -eq 'replace') ''
Check 'watchdog: stale and not responding -> replace' ((Wd @{ HeartbeatAge = 600; Responding = $false }) -eq 'replace') ''
Check 'watchdog: not responding but heartbeat fresh -> nothing' ((Wd @{ Responding = $false }) -eq 'none') ''
Check 'widget (source check: WPF wiring): Exit leaves the marker, start clears it, UI writes a heartbeat' ($src -match '(?s)function Stop-Widget \{.*?ExitMarkerPath.*?\n\}' -and $src -match 'Remove-Item -LiteralPath \$script:ExitMarkerPath' -and $src -match '(?s)RenderTimer\.add_Tick\(\{.*?Write-Heartbeat') ''
$pr = { param($exited, $done) @([pscustomobject]@{ HasExited = $exited }, [pscustomobject]@{ IsCompleted = $done }) }
$b1 = & $pr $false $false; $b2 = & $pr $true $false; $b3 = & $pr $true $true
Check 'widget: collector timeout also covers an exited collector whose output pipe is still held (#73: behavior)' ((Test-CollectorBusy $b1[0] $b1[1]) -and (Test-CollectorBusy $b2[0] $b2[1]) -and -not (Test-CollectorBusy $b3[0] $b3[1]) -and $src.Contains('if (Test-CollectorBusy $p $script:ProcOut)')) ''

# ---- collector timeout stops the whole process tree (#23), including children left by an exited collector
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Stop-ProcessTree' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$ps = Join-Path $PSHOME 'powershell.exe'
function Get-Children([int]$id) { @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $id" -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.ProcessId }) }
function Start-Tree([int]$parentSeconds) {
    $p = Start-Process -FilePath $ps -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-Command', "Start-Process -FilePath '$ps' -WindowStyle Hidden -ArgumentList '-NoProfile','-Command','Start-Sleep 90'; Start-Sleep $parentSeconds")
    $kids = @(); $deadline = [DateTime]::UtcNow.AddSeconds(20)
    while ($kids.Count -eq 0 -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 300; $kids = Get-Children $p.Id }
    return @{ root = $p; kids = $kids }
}
$t1 = Start-Tree 90
$n1 = Stop-ProcessTree $t1.root.Id; Start-Sleep -Milliseconds 700
$alive1 = @(@($t1.root.Id) + $t1.kids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
Check 'collector timeout: parent and child both stopped' ($t1.kids.Count -ge 1 -and $n1 -ge 2 -and $alive1.Count -eq 0) "kids=$($t1.kids -join ',') stopped=$n1 alive=$($alive1 -join ',')"
$t2 = Start-Tree 2
[void]$t2.root.WaitForExit(15000)
[void](Stop-ProcessTree $t2.root.Id -SkipRoot); Start-Sleep -Milliseconds 700
$alive2 = @($t2.kids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
Check 'collector timeout: child left by an exited collector stopped' ($t2.kids.Count -ge 1 -and $t2.root.HasExited -and $alive2.Count -eq 0) "kids=$($t2.kids -join ',') alive=$($alive2 -join ',')"
foreach ($id in @($t1.kids + $t2.kids)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
# QA-04 #92: uninstall and reinstall stop the widget's collector too, or it writes its state file back into the removed folder
foreach ($sp in @('uninstall.ps1', 'install.ps1')) {
    $sPath = Join-Path $Dir $sp
    $sAst = [System.Management.Automation.Language.Parser]::ParseFile($sPath, [ref]$tok, [ref]$err)
    $sSrc = [IO.File]::ReadAllText($sPath)
    & {
        foreach ($f in $sAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Stop-ProcessTree' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
        $t4 = Start-Tree 90
        $e4 = ''; try { Stop-ProcessTree $t4.root.Id } catch { $e4 = $_.Exception.Message }
        Start-Sleep -Milliseconds 700
        $alive4 = @(@($t4.root.Id) + $t4.kids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
        foreach ($id in $t4.kids) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
        Check "QA-04 #92: $sp stops the widget and its collector child" ($t4.kids.Count -ge 1 -and $alive4.Count -eq 0 -and -not $e4 -and $sSrc.Contains('try { Stop-ProcessTree ([int]$p.ProcessId)')) "kids=$($t4.kids -join ',') alive=$($alive4 -join ',') $e4"
    }
}

# #35 regression: a collector's CLI timeout ends the CLI and every child it started (Claude and Codex collectors)
foreach ($cp in @($Collector, (Join-Path (Split-Path $Dir) 'codex-usage-widget\codex-usage.ps1'))) {
    $cAst = [System.Management.Automation.Language.Parser]::ParseFile($cp, [ref]$tok, [ref]$err)
    foreach ($f in $cAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-TreeKill' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
    $t3 = Start-Tree 90
    Invoke-TreeKill $t3.root; Start-Sleep -Milliseconds 700
    $alive3 = @(@($t3.root.Id) + $t3.kids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
    Check ('#35: {0} timeout ends the CLI and its children' -f (Split-Path -Leaf $cp)) ($t3.kids.Count -ge 1 -and $alive3.Count -eq 0) "kids=$($t3.kids -join ',') alive=$($alive3 -join ',')"
    foreach ($id in $t3.kids) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    Remove-Item function:Invoke-TreeKill -ErrorAction SilentlyContinue
}

# ---- QA bug hunt 2026-11-16 (#30, #31, #35, #37, #38): code paths that need Windows, checked in the source
$colSrc = [IO.File]::ReadAllText($Collector)
$cxSrc = [IO.File]::ReadAllText((Join-Path (Split-Path $Dir) 'codex-usage-widget\codex-usage.ps1'))
$insSrc = [IO.File]::ReadAllText((Join-Path $Dir 'install.ps1')); $unSrc = [IO.File]::ReadAllText((Join-Path $Dir 'uninstall.ps1')); $wdSrc = [IO.File]::ReadAllText((Join-Path $Dir 'watchdog.ps1'))
Check '#35: collectors end the whole CLI tree on timeout (taskkill /T)' ($colSrc -match 'Invoke-TreeKill \$p' -and $colSrc -match '/T /F /PID' -and $cxSrc -match 'WaitForExit\(3000\)\) \{ Invoke-TreeKill \$p' -and $cxSrc -match '/T /F /PID') ''
Check '#35 (source check: WPF timer wiring): widget tick error stops the collector tree (Reset-Refresh)' ($src -match '(?s)function Reset-Refresh \{.*?Stop-ProcessTree' -and $src -match 'catch \{[^}]*Reset-Refresh') ''
Check '#35: watchdog replace ends each widget tree' ($wdSrc -match '/T /F /PID') ''
Check '#37 (source check: WPF event wiring): lost mouse capture ends a drag (LostMouseCapture -> Complete-Drag)' ($src -match '(?s)add_LostMouseCapture\(\{.*?Complete-Drag') ''
Check '#30: reinstall keeps Start with Windows off' ($insSrc -match '\$HadShortcut\s*=\s*Test-Path' -and $insSrc -match 'if \(\$WasInstalled -and -not \$HadShortcut\)') ''
Check '#31: uninstaller task may start on battery' ($unSrc -match 'Register-ScheduledTask[^\n]*-Settings \$settings' -and $unSrc -match 'AllowStartIfOnBatteries') ''
# #38 regression: a failed process query never starts a second widget
foreach ($f in $wdAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Invoke-Watchdog', 'Write-WatchdogLog' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$saveAppDir = $script:AppDir; $saveLad = $env:LOCALAPPDATA
$wdLad = Join-Path $Root 'wd-lad'; [void](New-Item -ItemType Directory -Path (Join-Path $wdLad 'ClaudeUsageWidget') -Force)
[IO.File]::WriteAllText((Join-Path $wdLad 'ClaudeUsageWidget\claude-usage-widget.ps1'), '#', $utf8)
$script:AppName = 'ClaudeUsageWidget'; $script:WidgetFile = 'claude-usage-widget.ps1'; $script:ProductName = 'Claude'; $script:StaleSeconds = 180
$script:WdStarts = 0
function Get-CimInstance { throw 'WMI is not available (simulated)' }
function Start-Process { $script:WdStarts++ }
try { $env:LOCALAPPDATA = $wdLad; Invoke-Watchdog } finally { $env:LOCALAPPDATA = $saveLad; Remove-Item function:Get-CimInstance, function:Start-Process; $script:AppDir = $saveAppDir }
$wdLog = Join-Path $wdLad 'ClaudeUsageWidget\watchdog.log'
Check '#38: watchdog process query failed -> no start, logged, no state change' ($script:WdStarts -eq 0 -and (Test-Path $wdLog) -and ([IO.File]::ReadAllText($wdLog) -match 'skipped this check') -and -not (Test-Path (Join-Path $wdLad 'ClaudeUsageWidget\watchdog-state'))) "starts=$($script:WdStarts)"

# ---- pills stay visible over shell overlays (#24)
foreach ($fn in 'Initialize-Native') { foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fn }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) } }
Initialize-Native
Check 'full screen: Start, Search, Task View, Alt+Tab and the screenshot overlay never hide the pills' ([UsageWidget.Native]::IsShellSurface('Windows.UI.Core.CoreWindow', 'SearchHost') -and [UsageWidget.Native]::IsShellSurface('Windows.UI.Core.CoreWindow', 'StartMenuExperienceHost') -and [UsageWidget.Native]::IsShellSurface('XamlExplorerHostIslandWindow', 'explorer') -and [UsageWidget.Native]::IsShellSurface('XamlWindow', 'SnippingTool') -and [UsageWidget.Native]::IsShellSurface('MultitaskingViewFrame', '')) ''
$pillR = New-Object UsageWidget.RECT; $pillR.Left = 1130; $pillR.Top = 822; $pillR.Right = 1251; $pillR.Bottom = 857
$barR = New-Object UsageWidget.RECT; $barR.Left = 0; $barR.Top = 816; $barR.Right = 1536; $barR.Bottom = 864
$menuR = New-Object UsageWidget.RECT; $menuR.Left = 1000; $menuR.Top = 500; $menuR.Right = 1300; $menuR.Bottom = 850
$otherR = New-Object UsageWidget.RECT; $otherR.Left = 1536; $otherR.Top = 816; $otherR.Right = 3072; $otherR.Bottom = 864
Check 'taskbar click: a taskbar raised over a pill is detected' ([UsageWidget.Native]::TaskbarCovers([string[]]@('#32768', 'Shell_TrayWnd'), [UsageWidget.RECT[]]@($menuR, $barR), $pillR)) ''
Check 'taskbar click: menus over a pill and other monitors'' taskbars are left alone' (-not [UsageWidget.Native]::TaskbarCovers([string[]]@('#32768', 'Shell_SecondaryTrayWnd'), [UsageWidget.RECT[]]@($menuR, $otherR), $pillR)) ''
Check 'full screen: a game, video or the lock screen still hides them' (-not [UsageWidget.Native]::IsShellSurface('UnityWndClass', 'game') -and -not [UsageWidget.Native]::IsShellSurface('Chrome_WidgetWin_1', 'chrome') -and -not [UsageWidget.Native]::IsShellSurface('Windows.UI.Core.CoreWindow', 'LockApp')) ''
$inR = New-Object UsageWidget.RECT; $inR.Left = 1100; $inR.Top = 400; $inR.Right = 1400; $inR.Bottom = 857
Check 'pinned card: a click outside the pills and the card closes it' ([UsageWidget.Native]::ClickClosesCard(200, 300, [UsageWidget.RECT[]]@($pillR, $inR), $false)) ''
Check 'pinned card: a click on a pill or the card keeps it; while the menu is open or just closed none counts' (-not [UsageWidget.Native]::ClickClosesCard(1200, 840, [UsageWidget.RECT[]]@($pillR, $inR), $false) -and -not [UsageWidget.Native]::ClickClosesCard(1200, 500, [UsageWidget.RECT[]]@($pillR, $inR), $false) -and -not [UsageWidget.Native]::ClickClosesCard(200, 300, [UsageWidget.RECT[]]@($pillR, $inR), $true)) ''
# Strip version 2 placement: managed (main pill on a version 2 strip) -> Strip.Keep, never its own slot code;
# otherwise the old placement. Get-KeptPosition and Get-TargetPosition are stubs here (no live strip is touched).
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Get-PillSpot', 'Test-PillManaged' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$script:KeepCalls = 0; $script:TargetCalls = 0; $script:OnStrip = $true
function Get-KeptPosition { param($P, [int]$W, [int]$H) $script:KeepCalls++; return @{ x = 3000; y = 20; mode = 'strip'; note = $null } }
function Get-TargetPosition { param($P, [int]$W, [int]$H) $script:TargetCalls++; return @{ x = 1200; y = 830; mode = 'tray'; note = $null } }
function Test-StripBar { param([IntPtr]$Bar) return $script:OnStrip }
$psM = Get-PillSpot @{ Managed = $true; Primary = $true; Hwnd = [IntPtr]::Zero } 160 48
$kc = $script:KeepCalls; $tc = $script:TargetCalls
Check 'strip v2: a managed pill asks Strip.Keep for its spot and never runs its own slot code' ($kc -eq 1 -and $tc -eq 0 -and $psM.mode -eq 'strip' -and $psM.x -eq 3000) "keep=$kc target=$tc"
$psU = Get-PillSpot @{ Managed = $false; Primary = $true; Hwnd = [IntPtr]::Zero } 160 48
Check 'strip v2: a pill that is not managed keeps its own placement (taskbar, v1 strip)' ($script:KeepCalls -eq 1 -and $script:TargetCalls -eq 1 -and $psU.mode -eq 'tray') "keep=$($script:KeepCalls) target=$($script:TargetCalls)"
$tm1 = Test-PillManaged @{ Primary = $false; Bar = [IntPtr]1 }
$script:OnStrip = $false; $tm2 = Test-PillManaged @{ Primary = $true; Bar = [IntPtr]1 }
$script:OnStrip = $true; $tm3 = Test-PillManaged @{ Primary = $true; Bar = [IntPtr]::Zero }
Check 'strip v2: pills on other taskbars, on the taskbar, or without a version 2 host are not managed' (-not $tm1 -and -not $tm2 -and -not $tm3) "$tm1 $tm2 $tm3"
Remove-Item function:Get-KeptPosition, function:Get-TargetPosition, function:Test-StripBar
$upSrc = ($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Update-PillPlacement', 'Complete-Drag', 'Remove-Pill', 'Stop-Widget', 'New-Pill' }, $true) | ForEach-Object { $_.Extent.Text }) -join "`n"
Check 'strip v2: the main pill joins with its product id, leaves otherwise; managed it is only raised (NOMOVE), never moved to its own slot' ($upSrc -match 'Strip\]::Join\(\$P\.Hwnd, \$script:ProductKey\) \} else \{ \[SolarityWidgets\.Strip\]::Leave\(\$P\.Hwnd\)' -and $upSrc -match '\$t = Get-PillSpot \$P \$w \$h' -and $upSrc -match 'SetWindowPos\(\$P\.Hwnd, \[IntPtr\]\(-1\), 0, 0, 0, 0, 0x13\)') ''
Check 'strip v2: a drag tells the host (Dragging), a managed drop saves the order (Dropped) and no position' ($upSrc -match 'pill\.Managed\) \{ \[SolarityWidgets\.Strip\]::Dragging\(' -and $upSrc -match '(?s)if \(\$P\.Managed\) \{\s+\[SolarityWidgets\.Strip\]::Dropped\(\$P\.Hwnd\).*?return\s+\}\s+\$r = Get-WinRect \$P\.Hwnd\s+\$script:Settings\.placement = ''manual''') ''
Check 'strip v2: a removed pill and Exit leave the host''s layout' ($upSrc -match 'Remove-Pill[\s\S]*Strip\]::Leave\(\$P\.Hwnd\)' -and $upSrc -match 'foreach \(\$p in @\(\$script:Pills\)\) \{ try \{ \[SolarityWidgets\.Strip\]::Leave\(\$p\.Hwnd\)') ''
$syncSrc = [IO.File]::ReadAllText((Join-Path (Split-Path $Dir) 'tools\sync.ps1'))
Check 'strip v2: the 3 widgets join as claude, codex and antigravity (their ProductKey)' ($src1 -match "\`$script:ProductKey\s+=\s+'claude'" -and $syncSrc -match "\`$script:ProductKey\s+=\s+'codex'" -and $syncSrc -match "\`$script:ProductKey\s+=\s+'antigravity'") ''

# ---- no reading: the pill says why and that it retries, never a bare "unavailable"
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-NoReadingText' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$nr = @{
    'http_429' = (Get-NoReadingText ([pscustomobject]@{ error = [pscustomobject]@{ code = 'http_429' } }) $null)
    'auth_expired' = (Get-NoReadingText ([pscustomobject]@{ error = [pscustomobject]@{ code = 'auth_expired' } }) $null)
    'http_503' = (Get-NoReadingText ([pscustomobject]@{ error = [pscustomobject]@{ code = 'http_503' } }) $null)
    'network' = (Get-NoReadingText ([pscustomobject]@{ error = [pscustomobject]@{ code = 'network' } }) $null)
    'timeout' = (Get-NoReadingText $null 'The local collector timed out.')
    'none' = (Get-NoReadingText $null $null)
    'antigravity_closed' = (Get-NoReadingText ([pscustomobject]@{ error = [pscustomobject]@{ code = 'antigravity_closed' } }) $null) }
Check 'no reading: rate limit, sign-in, outage, offline and timeout each named; none says unavailable' ($nr['http_429'] -match 'rate limited' -and $nr['auth_expired'] -match 'sign in' -and $nr['http_503'] -match 'retrying' -and $nr['network'] -match 'offline' -and $nr['timeout'] -match 'retrying' -and $nr['antigravity_closed'] -eq 'open Antigravity' -and @($nr.Values | Where-Object { $_ -match 'unavailable' -or -not $_ }).Count -eq 0) (($nr.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '; ')

# ---- settings.json reloads live: a hand edit applies at the next refresh; a broken edit keeps the last good settings
foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Get-SettingsStamp', 'Read-SettingsFile', 'Update-SettingsFromFile', 'Save-Settings' }, $true)) { . ([scriptblock]::Create($f.Extent.Text)) }
$rlDir = Join-Path $Root 'reload'; [void](New-Item -ItemType Directory -Path $rlDir -Force)
$saveAppDir = $script:AppDir; $script:AppDir = $rlDir; $script:LogPath = Join-Path $rlDir 'widget.log'
$script:SettingsPath = Join-Path $rlDir 'settings.json'; $script:DefaultPollSeconds = 120; $script:Pills = @()
$script:Placed = 0; function Update-Placement { $script:Placed++ }
$script:PollTimer = [pscustomobject]@{ Interval = [TimeSpan]::FromSeconds(120) }
$rlAt = [DateTime]::UtcNow.AddMinutes(-10)
function Set-RlFile([string]$Text) { [IO.File]::WriteAllText($script:SettingsPath, $Text, $utf8); $script:rlAt = $script:rlAt.AddSeconds(5); [IO.File]::SetLastWriteTimeUtc($script:SettingsPath, $script:rlAt) }
Set-RlFile '{"v":2,"poll":120}'
$script:Settings = ConvertTo-Settings (Read-JsonFile $script:SettingsPath) 120; $script:SettingsStamp = Get-SettingsStamp $script:SettingsPath; $script:SettingsError = ''
$rl0 = Update-SettingsFromFile
Set-RlFile '{"v":2,"poll":300,"compact":true}'
$rl1 = Update-SettingsFromFile
Check 'reload: an unchanged settings.json is not read again' (-not $rl0) "changed=$rl0"
Check 'reload: a hand edit applies at the next refresh (poll timer, compact pill placed again)' ($rl1 -and $script:Settings.poll -eq 300 -and $script:Settings.compact -and $script:PollTimer.Interval.TotalSeconds -eq 300 -and $script:Placed -eq 1) "poll=$($script:Settings.poll) compact=$($script:Settings.compact) placed=$($script:Placed)"
Set-RlFile '{"v":2,"poll":'
$rl2 = Update-SettingsFromFile
$rl3 = Update-SettingsFromFile
Check 'reload: a broken edit keeps the last good settings and says why, file left as is' ($rl2 -and $script:Settings.poll -eq 300 -and $script:SettingsError -match '^settings\.json could not be read: .*still using the last good settings' -and [IO.File]::ReadAllText($script:SettingsPath) -eq '{"v":2,"poll":' -and -not (Test-Path ($script:SettingsPath + '.corrupt'))) $script:SettingsError
Check 'reload: a broken file is read again next round, logged once' (-not $rl3 -and $script:SettingsStamp -eq [DateTime]::MaxValue -and @(Get-Content (Join-Path $rlDir 'widget.log') -ErrorAction SilentlyContinue | Where-Object { $_ -match 'could not be read' }).Count -eq 1) "again=$rl3"
Set-RlFile '{"v":2,"poll":60}'
$rl4 = Update-SettingsFromFile
Check 'reload: fixing the file clears the message and applies it' ($rl4 -and $script:SettingsError -eq '' -and $script:Settings.poll -eq 60 -and $script:PollTimer.Interval.TotalSeconds -eq 60) "err=$($script:SettingsError)"
Set-RlFile '{oops'
[void](Update-SettingsFromFile)
Save-Settings
$rl5 = Update-SettingsFromFile
Check 'reload: a menu change over a broken file keeps it as .corrupt and is not reloaded as an edit' ((Test-Path ($script:SettingsPath + '.corrupt')) -and $script:SettingsError -eq '' -and -not $rl5 -and ((Get-Content $script:SettingsPath -Raw | ConvertFrom-Json).poll -eq 60)) "reloaded=$rl5"
$script:AppDir = $saveAppDir; $script:LogPath = Join-Path $Root 'widget.log'
Remove-Item function:Update-Placement

# ---- --render: PNGs of every fixture, nothing written to the real widget folder
$rdOut = Join-Path $Root 'render'; $rdLad = Join-Path $Root 'render-lad'; [void](New-Item -ItemType Directory -Path $rdLad -Force)
$saveLad = $env:LOCALAPPDATA
try { $env:LOCALAPPDATA = $rdLad; $rdText = & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $Widget --render $rdOut --scales 100,125 2>&1; $rdExit = $LASTEXITCODE } finally { $env:LOCALAPPDATA = $saveLad }
$rdPngs = @(Get-ChildItem -Path $rdOut -Filter *.png -ErrorAction SilentlyContinue)
$rdTxt = $(if (Test-Path (Join-Path $rdOut 'render.txt')) { (Get-Content (Join-Path $rdOut 'render.txt') -Raw).Trim() } else { '' })
Check '--render --scales 100,125: 72 PNGs (pill x3 scales and card x2 scales per fixture, both themes) and render.txt' ($rdExit -eq 0 -and $rdPngs.Count -eq 72 -and $rdTxt -eq '72 images') "exit=$rdExit pngs=$($rdPngs.Count) txt=$rdTxt $rdText"
Add-Type -AssemblyName System.Drawing
$rdDims = @{}
foreach ($n in 'pill-dark-sample-100.png', 'pill-light-heavy-200.png', 'card-dark-details-125.png', 'card-light-sample-100.png', 'pill-dark-compact-100.png') {
    $pth = Join-Path $rdOut $n
    if (Test-Path $pth) { $im = [Drawing.Image]::FromFile($pth); try { $rdDims[$n] = @($im.Width, $im.Height) } finally { $im.Dispose() } }
}
$okDims = $rdDims.Count -eq 5 -and $rdDims['pill-dark-sample-100.png'][1] -eq 48 -and $rdDims['pill-light-heavy-200.png'][1] -eq 96 -and $rdDims['card-light-sample-100.png'][0] - 40 -eq 1229 -and $rdDims['card-light-sample-100.png'][1] - 40 -eq 768 -and $rdDims['card-dark-details-125.png'][0] -in 1586, 1587 -and $rdDims['pill-dark-compact-100.png'][0] -lt $rdDims['pill-dark-sample-100.png'][0]
Check '--render: pill strip 48 px tall at 100% and 96 at 200%, card 1229 x 768 DIP at 100% (80% x 80% of a 1536x960 monitor; the PNG adds 28 shadow + 12 wallpaper) and 1587 px at 125%, compact pill narrower' $okDims (($rdDims.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value -join 'x')" }) -join '; ')
$rdSizes = $(if (Test-Path (Join-Path $rdOut 'card-sizes.txt')) { @(Get-Content (Join-Path $rdOut 'card-sizes.txt')) } else { @() })
Check '--render: card-sizes.txt lists 16 cards, every one exactly 1229 x 768 DIP (short and long content alike), none clipped' ($rdSizes.Count -eq 16 -and @($rdSizes | Where-Object { $_ -match ': 1229 x 768 DIP,' }).Count -eq 16 -and @($rdSizes | Where-Object { $_ -match 'CLIPPED' }).Count -eq 0) ($rdSizes -join '; ')
$rdWide = Join-Path $Root 'render-wide'
try { $env:LOCALAPPDATA = $rdLad; [void](& powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $Widget --render $rdWide --monitor 2560x1440 --work-area 2560x1352 --scales 100,150 2>&1) } finally { $env:LOCALAPPDATA = $saveLad }
$rdW = @(Get-Content (Join-Path $rdWide 'card-sizes.txt') -ErrorAction SilentlyContinue)
$rdWpx = @(foreach ($n in 'card-dark-sample-100.png', 'card-dark-sample-150.png') { $pth = Join-Path $rdWide $n; $(if (Test-Path $pth) { $im = [Drawing.Image]::FromFile($pth); try { $im.Width } finally { $im.Dispose() } } else { 0 }) })
Check '--render --monitor 2560x1440 --scales 100,150: 2048 x 1152 DIP (80% x 80%) on all 16 cards, 2 columns, 3132 px at 150%, none clipped' ((Test-Path (Join-Path $rdWide 'card-light-stale-100.png')) -and $rdWpx[0] - 40 -eq 2048 -and $rdWpx[1] -eq 3132 -and @($rdW | Where-Object { $_ -match '2048 x 1152 DIP, 2 column' }).Count -eq 16 -and @($rdW | Where-Object { $_ -match 'CLIPPED' }).Count -eq 0) "px=$($rdWpx -join ','); $($rdW -join '; ')"
# Pace breakdown: a blank line between rows (the next row starts at least 1.8 lines below the previous row's last
# line), still shown on the laptop card for the fixtures that have one, and no text cut with an ellipsis.
$rdAll = @($rdSizes) + @($rdW)
$rdGapBad = @($rdAll | Where-Object { $_ -match 'closest ([\d.]+) x line height' -and [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) -lt 1.8 })
$rdGapN = @($rdAll | Where-Object { $_ -match 'closest [\d.]+ x line height' }).Count
Check '--render: pace breakdown rows 1 blank line apart (>= 1.8 x line height top to top) at 1536x960 and 2560x1440' ($rdAll.Count -eq 32 -and $rdGapN -ge 16 -and $rdGapBad.Count -eq 0) "rows checked on $rdGapN cards; bad: $($rdGapBad -join '; ')"
$rdShown = @(foreach ($k in 'sample', 'heavy', 'details', 'snoozed') { foreach ($th in 'dark', 'light') { @($rdSizes | Where-Object { $_ -match "^card-$th-$k`: .*pace rows ([2-9]|\d\d)" }).Count } })
Check 'TC-280 --render: the laptop card (1536x960, 768 DIP tall) still shows the pace breakdown for sample, heavy, details and snoozed (the chart gives way first)' (@($rdShown | Where-Object { $_ -ne 1 }).Count -eq 0) ($rdSizes -join '; ')
$rdTrim = @($rdAll | Where-Object { $_ -match 'TRIMMED' })
Check '--render: no text on the card cut with an ellipsis at 1536x960 or 2560x1440' ($rdTrim.Count -eq 0) ($rdTrim -join '; ')
# The big share-used number: WPF draws nothing above 48 px in Display text mode, so the 56 px hero must use Ideal;
# count its colour (the sample's green, 42% used) in the card's top band, above the progress bars.
Add-Type -AssemblyName System.Drawing
$rdHeroBmp = [Drawing.Bitmap]::FromFile((Join-Path $rdOut 'card-dark-sample-100.png')); $rdHeroInk = 0
try { for ($y = 40; $y -lt 170; $y++) { for ($x = 20; $x -lt 400; $x++) { $c = $rdHeroBmp.GetPixel($x, $y); if ([Math]::Abs($c.R - 0x34) -lt 25 -and [Math]::Abs($c.G - 0xD3) -lt 25 -and [Math]::Abs($c.B - 0x99) -lt 25) { $rdHeroInk++ } } } } finally { $rdHeroBmp.Dispose() }
Check '--render: the big share-used number is drawn on the card (hero colour in its top band)' ($rdHeroInk -ge 300) "hero pixels=$rdHeroInk"
# No pink, magenta or rose anywhere (the owner's rule): every colour in the widget and the GNOME palette has a hue
# outside 285-355 degrees, or is nearly grey (saturation 0.2 or less). #FF8FA3, #BE123C and #F43F5E count as pink.
$pinkOf = { param($h) $c = [Drawing.ColorTranslator]::FromHtml('#' + $h.Substring($h.Length - 6)); $c.GetSaturation() -gt 0.2 -and $c.GetHue() -ge 285 -and $c.GetHue() -lt 355 }
$pinkSrc = $src1 + (Get-Content (Join-Path (Split-Path -Parent $Dir) 'linux\gnome-extension\aiusage@solarity-ai\model.js') -Raw)
$pinkHits = @([regex]::Matches($pinkSrc, "#(?:[0-9A-Fa-f]{2})?[0-9A-Fa-f]{6}(?![0-9A-Fa-f])") | ForEach-Object { $_.Value } | Sort-Object -Unique | Where-Object { & $pinkOf $_ })
Check 'no pink, magenta or rose colour in the widget or the GNOME palette (the samples #FF8FA3 and #BE123C are caught)' ($pinkHits.Count -eq 0 -and (& $pinkOf '#FF8FA3') -and (& $pinkOf '#BE123C')) ($pinkHits -join ', ')
Check '--render: nothing written to the widget folder in LOCALAPPDATA' (@(Get-ChildItem -Path $rdLad -Force).Count -eq 0) ''

# ---- --probe: 1 collector run with its diagnostics, as JSON
$pbDir = Join-Path $Root 'probe'; [void](New-Item -ItemType Directory -Path $pbDir -Force)
Copy-Item -LiteralPath $Widget -Destination (Join-Path $pbDir 'claude-usage-widget.ps1')
$fakeCollector = @'
param([switch]$Force, [switch]$Diagnostics)
$r = (Get-Date).ToUniversalTime().AddDays(2).ToString('yyyy-MM-ddTHH:mm:ssZ')
[Console]::Out.Write((ConvertTo-Json -Depth 5 -InputObject ([ordered]@{ schema_version = 1; status = 'ok'; source = 'live'; stale = $false; plan = 'pro'; fetched_at = $r
    weekly = [ordered]@{ used = 42.0; left = 58.0; window_seconds = 604800; resets_at = $r }; session = $null; scoped = @(); error = $null })))
[Console]::Error.WriteLine('warn: cache not saved: disk full')
if ($Diagnostics) { [Console]::Error.WriteLine('diag: http_calls=1 cache=miss source=live status=ok exit=0') }
exit ([int]$env:PROBE_FAKE_EXIT)
'@
[IO.File]::WriteAllText((Join-Path $pbDir 'claude-usage.ps1'), $fakeCollector, (New-Object Text.UTF8Encoding($true)))
$pbLad = Join-Path $Root 'probe-lad'; [void](New-Item -ItemType Directory -Path (Join-Path $pbLad 'ClaudeUsageWidget') -Force)
[IO.File]::WriteAllText((Join-Path $pbLad 'ClaudeUsageWidget\settings.json'), '{"poll":', $utf8)
$pbOut = Join-Path $pbDir 'probe.json'
try {
    $env:LOCALAPPDATA = $pbLad; $env:PROBE_FAKE_EXIT = '0'
    [void](& powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $pbDir 'claude-usage-widget.ps1') --probe $pbOut 2>&1); $pbExit = $LASTEXITCODE
    $env:PROBE_FAKE_EXIT = '3'
    $pbStdout = (& powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $pbDir 'claude-usage-widget.ps1') --probe 2>&1) -join "`n"; $pbExit2 = $LASTEXITCODE
} finally { $env:LOCALAPPDATA = $saveLad; Remove-Item Env:\PROBE_FAKE_EXIT -ErrorAction SilentlyContinue }
$pb = $null; try { $pb = Get-Content $pbOut -Raw | ConvertFrom-Json } catch { }
Check '--probe: reading, exit code, time, diag: and warn: lines in the JSON, exit 0' ($pbExit -eq 0 -and $null -ne $pb -and $pb.product -eq 'claude' -and $pb.collector_exit -eq 0 -and $null -ne $pb.collector_seconds -and $pb.weekly.used -eq 42 -and $pb.weekly.resets_in_seconds -gt 0 -and $pb.diagnostics.http_calls -eq '1' -and @($pb.warnings).Count -eq 1 -and $pb.status -eq 'ok') "exit=$pbExit json=$(if ($pb) { ($pb | ConvertTo-Json -Compress -Depth 4).Substring(0, 200) })"
Check '--probe: a broken settings.json is reported, never renamed' ($null -ne $pb -and $pb.settings_error -match 'could not be read' -and -not (Test-Path (Join-Path $pbLad 'ClaudeUsageWidget\settings.json.corrupt'))) "$($pb.settings_error)"
Check '--probe: a failed collector exits 5 and the report goes to stdout without a file' ($pbExit2 -eq 5 -and $pbStdout -match '"collector_exit":\s*3') "exit=$pbExit2"

# ---- start-up smoke: the real widget starts as install.ps1 starts it, logs "started v" and stays running.
# v1.9.0 + #184 died at once (Get-CardLayout called with 2 of its 4 sizes threw before the first log line); the
# function tests and --render never run Start-Widget. Own app name (mutex, folder) so an installed widget can't
# collide, the fake collector from --probe, a fake LOCALAPPDATA.
$suDir = Join-Path $Root 'startup'; [void](New-Item -ItemType Directory -Path $suDir -Force)
$suSrc = [IO.File]::ReadAllText($Widget) -replace "(?m)^(\`$script:AppName\s*=\s*)'[^']+'", "`$1'ClaudeUsageWidgetSmokeTest'"
[IO.File]::WriteAllText((Join-Path $suDir 'claude-usage-widget.ps1'), $suSrc, (New-Object Text.UTF8Encoding($true)))
[IO.File]::WriteAllText((Join-Path $suDir 'claude-usage.ps1'), $fakeCollector, (New-Object Text.UTF8Encoding($true)))
$suLad = Join-Path $Root 'startup-lad'; [void](New-Item -ItemType Directory -Path $suLad -Force)
$suLog = Join-Path $suLad 'ClaudeUsageWidgetSmokeTest\widget.log'
$suProc = $null; $suStarted = $false; $suAlive = $false; $suLines = ''
try {
    $env:LOCALAPPDATA = $suLad; $env:PROBE_FAKE_EXIT = '0'
    $suProc = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -WindowStyle Hidden -PassThru -WorkingDirectory $suDir -ArgumentList @(
        '-NoProfile', '-STA', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f (Join-Path $suDir 'claude-usage-widget.ps1')))
    $env:LOCALAPPDATA = $saveLad; Remove-Item Env:\PROBE_FAKE_EXIT -ErrorAction SilentlyContinue
    $suDeadline = [DateTime]::UtcNow.AddSeconds(45)
    while ([DateTime]::UtcNow -lt $suDeadline -and -not $suProc.HasExited) {
        Start-Sleep -Milliseconds 500
        if ((Test-Path -LiteralPath $suLog) -and (Get-Content -LiteralPath $suLog -Raw) -match 'started v\d') { $suStarted = $true; break }
    }
    if ($suStarted) { Start-Sleep -Seconds 5 }
    $suAlive = -not $suProc.HasExited
} finally {
    $env:LOCALAPPDATA = $saveLad; Remove-Item Env:\PROBE_FAKE_EXIT -ErrorAction SilentlyContinue
    if ($null -ne $suProc -and -not $suProc.HasExited) {
        foreach ($c in @(Get-CimInstance Win32_Process -Filter ('ParentProcessId={0}' -f $suProc.Id) -ErrorAction SilentlyContinue)) { Stop-Process -Id $c.ProcessId -Force -ErrorAction SilentlyContinue }
        Stop-Process -Id $suProc.Id -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $suLog) { $suLines = (@(Get-Content -LiteralPath $suLog) | Select-Object -Last 4) -join ' | ' }
}
Check 'start-up: the widget logs "started v" within 45 s and is still running 5 s later (no fatal start error)' ($suStarted -and $suAlive -and $suLines -notmatch 'fatal:') "started=$suStarted alive=$suAlive exit=$(if ($suProc -and $suProc.HasExited) { $suProc.ExitCode }) log: $suLines"

$results | Format-Table -AutoSize -Wrap | Out-String -Width 220
"PASS={0} FAIL={1}" -f @($results | Where-Object Result -eq 'PASS').Count, @($results | Where-Object Result -eq 'FAIL').Count
