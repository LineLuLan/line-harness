. (Join-Path $PSScriptRoot 'hook-test-lib.ps1')
$hooks = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\hooks'))
$combined = Join-Path $hooks 'shell-guards.ps1'
if (-not (Test-Path -LiteralPath $combined)) { throw 'shell-guards.ps1 is missing' }
$temp = New-TestFolder

function New-PushPayload([string]$Id, [string]$Tool = 'PowerShell', [switch]$Denied) {
    $payload = @{
        session_id = 'session-1'
        transcript_path = 'D:\sessions\session-1.jsonl'
        cwd = 'D:\repo'
        permission_mode = 'auto'
        hook_event_name = 'PreToolUse'
        tool_name = $Tool
        tool_input = @{ command = 'git push origin main'; description = 'Push the approved commit' }
        tool_use_id = $Id
    }
    if ($Denied) {
        $payload.hook_event_name = 'PermissionDenied'
        $payload.reason = 'This is not a judgement against PowerShell. Repeat the identical PowerShell call once now'
    }
    return $payload | ConvertTo-Json -Compress -Depth 5
}

function Test-PushClaims {
    $restore = Join-Path $hooks 'push-claim-restore.ps1'
    $profile = Join-Path $temp 'push-claims'
    $state = Join-Path $profile '.claude\state'
    [void][IO.Directory]::CreateDirectory($state)
    $flag = Join-Path $state 'allow-push-once'
    $claims = Join-Path $state 'push-claims'
    function Get-TestClaimPath([string]$Id) {
        $stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Id))
        try { $hex = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant() }
        finally { $stream.Dispose() }
        return Join-Path $claims "$hex.claim"
    }
    $claimA = Get-TestClaimPath 'toolu_A'
    $claimB = Get-TestClaimPath 'toolu_B'
    $log = Join-Path $state 'permission-denied.log'
    $pushA = New-PushPayload 'toolu_A'
    $deniedA = New-PushPayload 'toolu_A' -Denied

    function Assert-PushRow($Name, $Payload, $Decision, [switch]$FlagPresent, [string[]]$Claim = @()) {
        $isRestore = $Decision -in @('restored', 'ignored')
        $hook = if ($isRestore) { $restore } else { $combined }
        $before = if ([IO.File]::Exists($log)) { [IO.File]::ReadAllLines($log).Length } else { 0 }
        $result = Invoke-TestHook $hook $Payload $profile
        $ok = $result.ExitCode -eq 0
        if ($Decision -eq 'deny') { $ok = $ok -and (Get-HookDecision $result) -like 'deny|*' }
        else { $ok = $ok -and -not $result.Output }
        Assert-True $ok "$Name - $Decision, exit zero"
        Assert-True ([IO.File]::Exists($flag) -eq $FlagPresent.IsPresent -and
            [IO.Directory]::GetFiles($state, 'allow-push-once*').Length -eq [int]$FlagPresent.IsPresent) "$Name - flag state"
        $files = if ([IO.Directory]::Exists($claims)) { [IO.Directory]::GetFiles($claims, '*.claim') }
        $expected = foreach ($id in $Claim) { Get-TestClaimPath $id }
        Assert-True ((($files | Sort-Object) -join ',') -ceq (($expected | Sort-Object) -join ',')) "$Name - exact claims"
        $lines = @()
        if ([IO.File]::Exists($log)) { $lines = [IO.File]::ReadAllLines($log) }
        $logged = $lines.Length -eq ($before + [int]$isRestore)
        if ($isRestore -and $logged) {
            $entry = $lines[-1] | ConvertFrom-Json
            $logged = $entry.restored -is [bool] -and $entry.restored -eq ($Decision -eq 'restored')
        }
        Assert-True $logged "$Name - denial log"
    }

    # Unchanged before and after: absent/invalid IDs spend once, missing/locked flags deny.
    [IO.File]::WriteAllText($flag, '')
    Assert-PushRow 'flag, no ID' (New-ShellPayload 'git push') allow
    [IO.File]::WriteAllText($flag, '')
    Assert-PushRow 'flag, invalid ID' (New-PushPayload '../x') allow
    Assert-True (-not [IO.File]::Exists((Join-Path $state 'x.claim'))) 'invalid ID creates no outside claim'
    Assert-PushRow 'no flag, push A' $pushA deny
    [IO.File]::WriteAllText($flag, 'original')
    $lock = [IO.File]::Open($flag, 'Open', 'ReadWrite', 'None')
    try { Assert-PushRow 'locked flag, push A' $pushA deny -FlagPresent }
    finally { $lock.Dispose() }

    # Changed: retaining claims, restoring/logging denials and pruning stale claims fail before the fix.
    [IO.File]::SetLastWriteTimeUtc($flag, [datetime]::UtcNow.AddMinutes(-20))
    Assert-PushRow 'older approval, push A starts a fresh claim' $pushA allow -Claim toolu_A
    $age = [datetime]::UtcNow - [IO.File]::GetLastWriteTimeUtc($claimA)
    Assert-True ([IO.File]::Exists($claimA) -and [Math]::Abs($age.TotalSeconds) -le 60) '20-minute-old flag becomes a fresh claim that survives pruning'
    Assert-PushRow 'claim A, real-shaped PowerShell denial A' $deniedA restored -FlagPresent
    if ([IO.File]::Exists($log)) {
        $entry = [IO.File]::ReadAllLines($log)[0] | ConvertFrom-Json
        Assert-True ($entry.at -match 'Z$' -and $entry.session_id -ceq 'session-1' -and
            $entry.tool -ceq 'PowerShell' -and $entry.tool_use_id -ceq 'toolu_A' -and
            $entry.is_push -is [bool] -and $entry.is_push -and
            $entry.PSObject.Properties.Name -notcontains 'command' -and
            $entry.reason -ceq ($deniedA | ConvertFrom-Json).reason) 'denial log records the exact call and UTC time'
    }
    Assert-PushRow 'restored flag, repeat B' (New-PushPayload 'toolu_B') allow -Claim toolu_B
    Assert-PushRow 'claim B alone cannot approve another push' $pushA deny -Claim toolu_B
    [void][IO.Directory]::CreateDirectory($claims)
    [IO.File]::WriteAllText($claimB, '')
    [IO.File]::SetLastWriteTimeUtc($claimB, [datetime]::UtcNow.AddMinutes(-16))
    Assert-PushRow 'stale claim B, no flag, push A' $pushA deny

    [IO.File]::WriteAllText($claimA, 'original')
    Assert-PushRow 'claim A, PreToolUse is not a denial' $pushA ignored -Claim toolu_A
    Assert-PushRow 'claim A, denial X' (New-PushPayload 'toolu_X' -Denied) ignored -Claim toolu_A
    Assert-PushRow 'claim A, different case' (New-PushPayload 'toolu_a' -Denied) ignored -Claim toolu_A
    Assert-PushRow 'claim A, Read denial' (New-PushPayload 'toolu_A' Read -Denied) ignored -Claim toolu_A
    $arrayEvent = $deniedA | ConvertFrom-Json
    $arrayEvent.hook_event_name = @('PreToolUse', 'PermissionDenied')
    Assert-PushRow 'claim A, array event name' ($arrayEvent | ConvertTo-Json -Compress -Depth 5) ignored -Claim toolu_A
    Assert-PushRow 'claim A, malformed JSON' '{invalid' ignored -Claim toolu_A
    Assert-PushRow 'claim A, empty stdin' '' ignored -Claim toolu_A
    $long = $deniedA | ConvertFrom-Json
    $long.reason = ('r' * 300) + 'end'
    $long.tool_input.command = ('c' * 120) + 'end'
    $lock = [IO.File]::Open($claimA, 'Open', 'ReadWrite', 'None')
    try {
        Assert-PushRow 'locked claim A, long denial' ($long | ConvertTo-Json -Compress) ignored -Claim toolu_A
    } finally { $lock.Dispose() }
    if ([IO.File]::Exists($log)) {
        $entry = [IO.File]::ReadAllLines($log)[-1] | ConvertFrom-Json
        Assert-True ($entry.reason -ceq ('r' * 300) -and $entry.is_push -is [bool] -and -not $entry.is_push) 'denial log limits the reason and marks a non-push'
    }
    $sensitive = New-PushPayload 'toolu_X' -Denied | ConvertFrom-Json
    $sensitive.tool_input.command = 'echo tok-x1 PuShMarker'
    Assert-PushRow 'claim A, denial X with dummy token' ($sensitive | ConvertTo-Json -Compress) ignored -Claim toolu_A
    $line = [IO.File]::ReadAllLines($log)[-1]
    $entry = $line | ConvertFrom-Json
    Assert-True ($line -notmatch 'tok-x1|PuShMarker' -and $entry.PSObject.Properties.Name -notcontains 'command' -and
        $entry.is_push -is [bool] -and $entry.is_push) 'log records a case-insensitive push substring without command text'
    Assert-PushRow 'claim A, first Bash denial' (New-PushPayload 'toolu_A' Bash -Denied) restored -FlagPresent
    Assert-PushRow 'no claim, duplicate denial' (New-PushPayload 'toolu_A' Bash -Denied) ignored -FlagPresent

    [IO.File]::WriteAllText($flag, 'new approval')
    [IO.File]::WriteAllText($claimA, 'original')
    Assert-PushRow 'new flag and claim A, denial A' $deniedA ignored -FlagPresent -Claim toolu_A
    Assert-True ([IO.File]::ReadAllText($flag) -ceq 'new approval' -and
        [IO.File]::ReadAllText($claimA) -ceq 'original') 'competing approvals are both untouched'
    Assert-PushRow 'new flag and claim A, duplicate push ID' $pushA deny -FlagPresent -Claim toolu_A
    [IO.File]::Delete($flag)
    [IO.File]::SetLastWriteTimeUtc($claimA, [datetime]::UtcNow.AddMinutes(-16))
    Assert-PushRow 'stale claim A, denial A' $deniedA ignored -Claim toolu_A
    $lock = [IO.File]::Open($claimA, 'Open', 'ReadWrite', 'None')
    try { Assert-PushRow 'locked stale claim A, no flag' $pushA deny -Claim toolu_A }
    finally { $lock.Dispose() }
    [IO.File]::WriteAllText($flag, '')
    Assert-PushRow 'stale claim A, approved push without ID' (New-ShellPayload 'git push') allow
    $outside = Join-Path $state 'x.claim'
    [IO.File]::WriteAllText($outside, 'outside')
    Assert-PushRow 'outside claim, traversal denial' (New-PushPayload '../x' -Denied) ignored
    Assert-True ([IO.File]::Exists($outside)) 'invalid ID leaves the outside file untouched'

    # Case-distinct IDs must coexist even on case-insensitive NTFS.
    [IO.File]::WriteAllText($flag, 'first approval')
    Assert-PushRow 'flag, push toolu_A' $pushA allow -Claim toolu_A
    Assert-PushRow 'real claim toolu_A, denial toolu_a' (New-PushPayload 'toolu_a' -Denied) ignored -Claim toolu_A
    [IO.File]::WriteAllText($flag, 'second approval')
    Assert-PushRow 'claim toolu_A and new flag, push toolu_a' (New-PushPayload 'toolu_a') allow -Claim toolu_A,toolu_a
}

$cases = @(
    @{ Name = 'plain PowerShell'; Command = 'Write-Host hello' },
    @{ Name = 'plain Windows payload'; Raw = '{"tool_name":"PowerShell","cwd":"D:\\repo","tool_input":{"command":"Write-Host hello"}}' },
    @{ Name = 'plain Bash'; Command = 'ls -la'; Tool = 'Bash' },
    @{ Name = 'push denied'; Command = 'git push origin main'; Deny = $true },
    @{ Name = 'push approved'; Command = 'git push origin main'; Flag = $true },
    @{ Name = 'Bash push denied'; Command = 'git push origin main'; Tool = 'Bash'; Deny = $true },
    @{ Name = 'Bash push approved'; Command = 'git push origin main'; Tool = 'Bash'; Flag = $true },
    @{ Name = 'git options'; Command = 'git -C repo --no-pager push origin main'; Deny = $true },
    @{ Name = 'Bash chain'; Command = 'echo ok && git -C repo push'; Tool = 'Bash'; Deny = $true },
    @{ Name = 'PowerShell quoted push'; Command = '& git "push"'; Deny = $true },
    @{ Name = 'PowerShell escaped push'; Command = 'git p`u`sh'; Deny = $true },
    @{ Name = 'push text'; Command = 'Write-Host "git push origin main"' },
    @{ Name = 'Bash quoted push text'; Command = 'echo "git push origin main"'; Tool = 'Bash' },
    @{ Name = 'Bash push comment'; Command = '# git push origin main'; Tool = 'Bash' },
    @{ Name = 'openrouter denied'; Command = 'curl https://openrouter.ai -d openai/gpt-6-astra'; Deny = $true },
    @{ Name = 'openrouter override'; Command = 'OPENROUTER_GUARD_OVERRIDE=1 curl https://openrouter.ai -d openai/gpt-6-astra' },
    @{ Name = 'openrouter allowed model'; Command = 'curl https://openrouter.ai -d openai/gpt-6-luna' },
    @{ Name = 'openrouter read'; Command = 'curl https://openrouter.ai/api/v1/models' },
    @{ Name = 'judge trigger without openrouter'; Command = 'node label-judges.mjs'; Deny = $true },
    @{ Name = 'judge dry run'; Command = 'node label-judges.mjs --dry-run' },
    @{ Name = 'panel trigger without openrouter'; Command = 'powershell -File run-panel.ps1'; Deny = $true },
    @{ Name = 'heredoc Bash'; Command = "cat <<'EOF'`nhello`nEOF"; Tool = 'Bash'; Deny = $true },
    @{ Name = 'heredoc PowerShell'; Command = "Write-Host '<<EOF'" },
    @{ Name = 'Bash here string'; Command = 'cat <<< hello'; Tool = 'Bash' },
    @{ Name = 'commit heredoc exemption'; Command = 'git commit -m "$(cat <<EOF)"'; Tool = 'Bash' },
    @{ Name = 'push before other denials'; Command = 'git push; node run-panel.ps1'; Deny = $true },
    @{ Name = 'approved push then denied panel'; Command = 'git push; node run-panel.ps1'; Flag = $true; Deny = $true },
    @{ Name = 'panel before heredoc'; Command = 'run-panel.ps1 <<EOF'; Tool = 'Bash'; Deny = $true },
    @{ Name = 'Docker denied'; Command = 'DOCKER.EXE run x'; Deny = $true },
    @{ Name = 'Docker Bash denied'; Command = 'docker volume create data'; Tool = 'Bash'; Deny = $true },
    @{ Name = 'Docker labeled'; Command = 'docker run --label line.lifetime=once x' },
    @{ Name = 'Docker reminder'; Command = 'docker compose up'; Context = 'line.lifetime' },
    @{ Name = 'heredoc before Docker'; Command = 'docker build .; cat <<EOF'; Tool = 'Bash'; Deny = $true },
    @{ Name = 'dispatcher mention'; Command = 'Write-Host codex-do.ps1' },
    @{ Name = 'malformed plain'; Raw = '{invalid' },
    @{ Name = 'malformed trigger'; Raw = '{invalid push openrouter <<' },
    @{ Name = 'escaped push'; Raw = '{"tool_name":"PowerShell","tool_input":{"command":"git p\u0075sh"}}'; Deny = $true },
    @{ Name = 'escaped heredoc'; Raw = '{"tool_name":"Bash","tool_input":{"command":"cat \u003c\u003cEOF"}}'; Deny = $true },
    @{ Name = 'other tool'; Command = 'git push'; Tool = 'Read' },
    @{ Name = 'missing command'; Raw = '{"tool_name":"Bash","tool_input":{}}' }
)
foreach ($command in @('git pu"s"h', "git pu''sh", 'g"i"t pu"s"h')) {
    $cases += @{ Name = "split token denied: $command"; Command = $command; Deny = $true }
    $cases += @{ Name = "split token approved: $command"; Command = $command; Flag = $true }
}
$cases += @(
    @{ Name = 'split OpenRouter raw match unchanged'; Command = 'curl https://open"router".ai -d openai/gpt-6-astra' },
    @{ Name = 'split heredoc raw match unchanged'; Command = 'cat <""<EOF'; Tool = 'Bash' }
)
try {
    $index = 0
    foreach ($case in $cases) {
        $index++
        $tool = 'PowerShell'
        if ($case.Tool) { $tool = $case.Tool }
        $payload = if ($case.ContainsKey('Raw')) { $case.Raw } else { New-ShellPayload $case.Command $tool }
        $results = @()
        $flags = @()
        foreach ($variant in @('old', 'new')) {
            $profile = Join-Path $temp "$index-$variant"
            $state = Join-Path $profile '.claude\state'
            [void][IO.Directory]::CreateDirectory($state)
            $flag = Join-Path $state 'allow-push-once'
            if ($case.Flag) { [IO.File]::WriteAllText($flag, '') }
            $scripts = @('shell-guards.ps1')
            if ($variant -eq 'old') {
                $scripts = @('git-push-guard.ps1', 'openrouter-model-guard.ps1')
                if ($tool -eq 'Bash' -or $case.Raw) { $scripts += 'bash-heredoc-guard.ps1' }
                $scripts += 'docker-lifetime-guard.ps1'
            }
            foreach ($script in $scripts) {
                $result = Invoke-TestHook (Join-Path $hooks $script) $payload $profile
                # Existing malformed JSON can emit stderr; its allow/deny contract is unchanged.
                if ((Get-HookDecision $result) -ne 'allow|' -or $result.ExitCode -ne 0) { break }
            }
            $results += $result
            $flags += [IO.File]::Exists($flag)
            if ($case.Flag) { Assert-True (-not (Test-Path -LiteralPath $flag)) "$($case.Name): $variant consumes flag" }
        }
        Assert-True ($flags[0] -eq $flags[1]) "$($case.Name): identical flag consumption"
        Assert-True ($results[0].ExitCode -eq $results[1].ExitCode -and
            (Get-HookDecision $results[0]) -ceq (Get-HookDecision $results[1])) "$($case.Name): identical exit, decision, reason"
        Assert-True (((Get-HookDecision $results[1]) -like 'deny|*') -eq [bool]$case.Deny) "$($case.Name): expected decision"
        Assert-True ($results[1].ExitCode -eq 0) "$($case.Name): hook exits zero"
        if ($case.Context) {
            $context = ($results[1].Output | ConvertFrom-Json).hookSpecificOutput.additionalContext
            Assert-True ($context.Contains($case.Context) -and $results[0].Output -ceq $results[1].Output) "$($case.Name): identical reminder"
        }
    }
    # One-use approval, including a failure to claim a locked flag, stays fail-closed.
    $profile = Join-Path $temp 'one-use'
    $state = Join-Path $profile '.claude\state'
    [void][IO.Directory]::CreateDirectory($state)
    $flag = Join-Path $state 'allow-push-once'
    [IO.File]::WriteAllText($flag, '')
    $payload = New-ShellPayload 'git push'
    Assert-True ((Get-HookDecision (Invoke-TestHook $combined $payload $profile)) -eq 'allow|') 'first push consumes approval'
    Assert-True ((Get-HookDecision (Invoke-TestHook $combined $payload $profile)) -like 'deny|*') 'second push denied'
    [IO.File]::WriteAllText($flag, '')
    $lock = [IO.File]::Open($flag, 'Open', 'ReadWrite', 'None')
    try {
        $old = Invoke-TestHook (Join-Path $hooks 'git-push-guard.ps1') $payload $profile
        $new = Invoke-TestHook $combined $payload $profile
        Assert-True ((Get-HookDecision $old) -ceq (Get-HookDecision $new) -and (Get-HookDecision $new) -like 'deny|*') 'locked approval fails closed identically'
    } finally { $lock.Dispose() }
    # A poisoned sibling guard proves plain commands exit before calling any guard.
    $fastDir = Join-Path $temp 'fast-path'
    [void][IO.Directory]::CreateDirectory($fastDir)
    [IO.File]::Copy($combined, (Join-Path $fastDir 'shell-guards.ps1'))
    [IO.File]::WriteAllText((Join-Path $fastDir 'git-push-guard.ps1'), '[Console]::Out.WriteLine("unexpected guard call")')
    $plain = Invoke-TestHook (Join-Path $fastDir 'shell-guards.ps1') (New-ShellPayload 'ls -la' 'Bash') $temp
    Assert-True ($plain.ExitCode -eq 0 -and -not $plain.Output -and -not $plain.Error) 'plain Bash command takes fast path'
    Test-PushClaims
} finally { Remove-TestFolder $temp }
Complete-Tests
