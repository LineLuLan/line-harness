# Intent: verify Claude Agent routing in standalone PowerShell processes.
# Status: fixture-based. Next: run after routing changes. Blockers: none. Confidence: timed process checks.
$ErrorActionPreference = 'Stop'
$hook = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'hooks\agent-route-guard.ps1'
$fixturePrefix = 'agent-route-guard-selftest-'
$fixtureRoot = Join-Path $env:TEMP ($fixturePrefix + [guid]::NewGuid().ToString('N'))
$savedEnv = @{}
foreach ($name in @('CODEX_USAGE_FILE', 'AGENT_GUARD_LOG_DIR', 'AGENT_GUARD_CODEX_PCT', 'CLAUDE_CODE_SESSION_ID')) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
$script:maxElapsed = 0

function New-AgentJson($agentInput) {
    @{ tool_name = 'Agent'; tool_input = $agentInput } | ConvertTo-Json -Compress
}

function New-UsageJson($usedPercent = 7, $ageHours = 0) {
    @{
        weekly = @{ usedPercent = $usedPercent }
        dataTs = [DateTime]::UtcNow.AddHours(-$ageHours).ToString('o')
    } | ConvertTo-Json -Compress
}

function Set-Fixture($id, $usage) {
    $env:CODEX_USAGE_FILE = Join-Path $fixtureRoot ($id + '-usage.json')
    $env:AGENT_GUARD_LOG_DIR = Join-Path $fixtureRoot ($id + '-logs')
    if ($usage) { [IO.File]::WriteAllText($env:CODEX_USAGE_FILE, $usage) }
}

function Assert-ProcessResult($label, $exitCode, $elapsed) {
    if ($exitCode -ne 0) { throw "$label hook exit $exitCode" }
    if ($elapsed -ge 1500) { throw "$label took $elapsed ms" }
    $script:maxElapsed = [Math]::Max($script:maxElapsed, $elapsed)
}

function Assert-Deny($label, $output, $rule, $expectedPct = 7) {
    if ($output.Count -ne 1 -or $output[0] -isnot [string]) { throw "$label expected one JSON line: $output" }
    $result = ($output[0] | ConvertFrom-Json).hookSpecificOutput
    if ($result.hookEventName -cne 'PreToolUse' -or $result.permissionDecision -cne 'deny') {
        throw "$label expected PreToolUse deny: $output"
    }
    $reason = $result.permissionDecisionReason
    if ($reason.Length -gt 700) { throw "$label reason exceeds 700 characters" }
    foreach ($term in @(
        $rule, "Codex weekly usage is $expectedPct%.",
        'powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\codex-review.ps1 -Dir <repo root> -SpecFile <packet>',
        'powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\codex-do.ps1 -Dir <repo root> -SpecFile <packet> -Sandbox read-only -Model gpt-6.2-astra',
        'FABLE-OK: critical-final|astra-fail|root-cause|line-asked|council|hard-impl', 'CLAUDE-OK: <reason>',
        "hard-impl needs a LINE-OK: <Line's approval> line."
    )) {
        if (-not $reason.Contains($term)) { throw "$label reason missing $term" }
    }
}

function Assert-LogLine($label, $line, $expected) {
    $timestamp, $decision = $line -split ' ', 2
    $parsedTime = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParseExact($timestamp, 'o', [Globalization.CultureInfo]::InvariantCulture, 0, [ref]$parsedTime) -or
        $decision -cne "$expected session=agent-guard-selftest") {
        throw "$label unexpected log line: $line"
    }
}

function Assert-GuardCase($label, $request, $expectedLog, $denyRule, $usage = (New-UsageJson), $expectedPct = 7) {
    Set-Fixture $label $usage
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $output = @($request | powershell -NoProfile -ExecutionPolicy Bypass -File $hook 2>&1)
    $timer.Stop()
    Assert-ProcessResult $label $LASTEXITCODE $timer.ElapsedMilliseconds
    if ($denyRule) { Assert-Deny $label $output $denyRule $expectedPct }
    elseif ($output.Count -ne 0) { throw "$label expected silence: $output" }

    $log = Join-Path $env:AGENT_GUARD_LOG_DIR 'agent-guard.log'
    if ($expectedLog) {
        $lines = [IO.File]::ReadAllLines($log)
        if ($lines.Length -ne 1) { throw "$label expected one log entry, got $($lines.Length)" }
        Assert-LogLine $label $lines[0] $expectedLog
    }
    elseif ([IO.File]::Exists($log)) { throw "$label unexpectedly logged a decision" }
    Write-Output "PASS: $label ($($timer.ElapsedMilliseconds) ms including startup)"
}

$null = New-Item -ItemType Directory -Path $fixtureRoot
try {
    $env:AGENT_GUARD_CODEX_PCT = $null
    $env:CLAUDE_CODE_SESSION_ID = 'agent-guard-selftest'
    $fable = New-AgentJson @{ model = 'fable'; subagent_type = 'general-purpose'; prompt = 'Check the changes' }
    $reviewPrompt = 'You are an independent layer-2 reviewer...'
    $review = New-AgentJson @{ prompt = $reviewPrompt }

    foreach ($reason in @('critical-final', 'astra-fail', 'root-cause', 'line-asked', 'council')) {
        Assert-GuardCase "Fable marker $reason" (New-AgentJson @{ model = 'fable'; prompt = "FABLE-OK: $reason" }) `
            'allow-marker rule=fable model=fable type=none codex=10' -Usage (New-UsageJson 10)
    }
    $hardImpl = 'FABLE-OK: hard-impl'
    $unapproved = New-AgentJson @{ model = 'fable'; prompt = $hardImpl }
    $approved = New-AgentJson @{ model = 'fable'; prompt = "$hardImpl`nLINE-OK: Line 2026-12-04 `"ok fable lam`"" }
    Assert-GuardCase 'Approved hard-impl' $approved 'allow-marker rule=fable model=fable type=none codex=10' -Usage (New-UsageJson 10)
    Assert-GuardCase 'Unapproved hard-impl low usage' $unapproved 'deny rule=fable model=fable type=none codex=10' 'fable' `
        -Usage (New-UsageJson 10) -ExpectedPct 10
    Assert-GuardCase 'Unapproved hard-impl high usage' $unapproved 'deny rule=fable model=fable type=none codex=90' 'fable' `
        -Usage (New-UsageJson 90) -ExpectedPct 90
    Assert-GuardCase 'Unapproved hard-impl missing usage' $unapproved 'deny rule=fable model=fable type=none codex=na' 'fable' `
        -Usage '' -ExpectedPct 'na'
    Assert-GuardCase 'Unapproved hard-impl stale usage' $unapproved 'deny rule=fable model=fable type=none codex=na' 'fable' `
        -Usage (New-UsageJson 90 7) -ExpectedPct 'na'
    $blankApproval = New-AgentJson @{ model = 'fable'; prompt = "$hardImpl`nLINE-OK:`nunrelated text`nFABLE-OK: root-cause" }
    Assert-GuardCase 'Blank approval with later override' $blankApproval 'deny rule=fable model=fable type=none codex=10' 'fable' `
        -Usage (New-UsageJson 10) -ExpectedPct 10
    $earlierOverride = New-AgentJson @{ model = 'fable'; prompt = "FABLE-OK: council`r`n$hardImpl`r`nLINE-OK: `t" }
    Assert-GuardCase 'Blank approval with earlier override' $earlierOverride 'deny rule=fable model=fable type=none codex=10' 'fable' `
        -Usage (New-UsageJson 10) -ExpectedPct 10
    # Touch-up 2026-12-04 (Astra r1 P1): a reason on the line after a bare marker is not a marker.
    $splitCouncil = New-AgentJson @{ model = 'fable'; prompt = "FABLE-OK:`ncouncil meeting notes" }
    Assert-GuardCase 'Split-line council is no marker' $splitCouncil 'deny rule=fable model=fable type=none codex=10' 'fable' `
        -Usage (New-UsageJson 10) -ExpectedPct 10
    $splitHardImpl = New-AgentJson @{ model = 'fable'; prompt = "FABLE-OK: root-cause`nFABLE-OK:`nhard-impl later" }
    Assert-GuardCase 'Split-line hard-impl keeps root-cause' $splitHardImpl 'allow-marker rule=fable model=fable type=none codex=10' `
        -Usage (New-UsageJson 10)
    $legacySplit = New-AgentJson @{ model = 'fable'; prompt = "FABLE-OK:`nroot-cause" }
    Assert-GuardCase 'Legacy split-line old reason still allowed' $legacySplit 'allow-marker rule=fable model=fable type=none codex=10' `
        -Usage (New-UsageJson 10)
    $upperHardImpl = New-AgentJson @{ model = 'fable'; prompt = 'FABLE-OK: HARD-IMPL' }
    Assert-GuardCase 'Uppercase hard-impl still needs LINE-OK' $upperHardImpl 'deny rule=fable model=fable type=none codex=10' 'fable' `
        -Usage (New-UsageJson 10) -ExpectedPct 10

    Assert-GuardCase 'a. Bash is silent' '{"tool_name":"Bash"}'
    Assert-GuardCase 'b. Fable denied' $fable 'deny rule=fable model=fable type=general-purpose codex=7' 'fable'
    Assert-GuardCase 'c. Fable override' (New-AgentJson @{ model = 'FABLE'; prompt = "Check the changes`n  fable-ok: critical-final" }) `
        'allow-marker rule=fable model=FABLE type=none codex=7'
    Assert-GuardCase 'd. Fable invalid override' (New-AgentJson @{ model = 'fable'; prompt = 'FABLE-OK: because' }) `
        'deny rule=fable model=fable type=none codex=7' 'fable'
    Assert-GuardCase 'e. Fable high usage' $fable 'allow-codex-high rule=fable model=fable type=general-purpose codex=90' -Usage (New-UsageJson 90)
    Assert-GuardCase 'f. Claude reviewer denied' $review 'deny rule=claude-review model=none type=none codex=7' 'claude-review'
    Assert-GuardCase 'g. Claude override' (New-AgentJson @{ prompt = "$reviewPrompt`nCLAUDE-OK: astra down" }) `
        'allow-marker rule=claude-review model=none type=none codex=7'
    Assert-GuardCase 'h. Explore is exempt' (New-AgentJson @{ subagent_type = 'Explore'; prompt = 'code review' }) `
        'allow rule=none model=none type=Explore codex=7'
    Assert-GuardCase 'i. General Agent call' (New-AgentJson @{ prompt = 'Find where X is defined' }) `
        'allow rule=none model=none type=none codex=7'
    Assert-GuardCase 'j. Missing quota' $fable 'allow-nodata rule=fable model=fable type=general-purpose codex=na' -Usage ''
    Assert-GuardCase 'k. Stale quota' $fable 'allow-nodata rule=fable model=fable type=general-purpose codex=na' -Usage (New-UsageJson 7 7)
    Assert-GuardCase 'l. Invalid hook JSON' '{invalid'
    $env:AGENT_GUARD_CODEX_PCT = '5'
    Assert-GuardCase 'm. Lower threshold' $fable 'allow-codex-high rule=fable model=fable type=general-purpose codex=7'
    $env:AGENT_GUARD_CODEX_PCT = 'invalid'

    Assert-GuardCase 'p. Description and default threshold' (New-AgentJson @{ model = 'sonnet'; description = 'Design task' }) `
        'deny rule=claude-review model=sonnet type=none codex=7' 'claude-review'
    Assert-GuardCase 'q. Missing weekly percentage' $fable 'allow-nodata rule=fable model=fable type=general-purpose codex=na' `
        -Usage ('{{"weekly":{{}},"dataTs":"{0:o}"}}' -f [DateTime]::UtcNow)

    Set-Fixture 'concurrent' (New-UsageJson)
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = (Get-Command powershell -CommandType Application).Source
    $startInfo.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $hook
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $processes = @()
    try {
        $processes += [Diagnostics.Process]::Start($startInfo)
        $processes += [Diagnostics.Process]::Start($startInfo)
        foreach ($process in $processes) {
            $process.StandardInput.WriteLine($fable)
            $process.StandardInput.Close()
        }
        foreach ($process in $processes) {
            $output = $process.StandardOutput.ReadToEnd().TrimEnd("`r", "`n") -split '\r?\n'
            $errors = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            $elapsed = [Math]::Round(($process.ExitTime - $process.StartTime).TotalMilliseconds)
            Assert-ProcessResult 'concurrent append' $process.ExitCode $elapsed
            if ($errors) { throw "concurrent append wrote stderr: $errors" }
            Assert-Deny 'concurrent append' $output 'fable'
        }
        $lines = [IO.File]::ReadAllLines((Join-Path $env:AGENT_GUARD_LOG_DIR 'agent-guard.log'))
        if ($lines.Length -ne 2) { throw "concurrent append got $($lines.Length) log entries" }
        foreach ($line in $lines) {
            Assert-LogLine 'concurrent append' $line 'deny rule=fable model=fable type=general-purpose codex=7'
        }
        Write-Output "PASS: concurrent append ($($lines.Length) log entries)"
    }
    finally {
        foreach ($process in $processes) {
            $process.StandardInput.Close()
            $process.WaitForExit()
            $process.Dispose()
        }
    }
    Write-Output 'PASS: n. All denials are valid JSON with a reason of at most 700 characters'
    Write-Output "PASS: o. Every hook exited 0 in under 1500 ms (slowest $script:maxElapsed ms including startup)"
}
finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name], 'Process') }
    $resolved = (Resolve-Path -LiteralPath $fixtureRoot).ProviderPath
    if ((Split-Path -Parent $resolved) -ne [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') -or
        (Split-Path -Leaf $resolved) -notlike "$fixturePrefix*") { throw "Unsafe fixture cleanup path: $resolved" }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
