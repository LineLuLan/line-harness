# Intent: return Line's approval only when auto mode refused the exact claimed call.
# Status: PermissionDenied checks the case-sensitive ID's SHA-256 and logs no command text.
# Next: supervisor registers PermissionDenied and checks a live refusal. Blockers: none.
# Confidence: high for local moves, live classifier check pending.

$restored = $false
$hookInput = $null
try {
    $state = Join-Path $env:USERPROFILE '.claude\state'
    [void][IO.Directory]::CreateDirectory($state)
    $hookInput = [Console]::In.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
    $id = $hookInput.tool_use_id
    $flag = Join-Path $state 'allow-push-once'
    # Scalar checks first: -ceq and -cin filter arrays instead of failing closed.
    if ($hookInput.hook_event_name -is [string] -and $hookInput.hook_event_name -ceq 'PermissionDenied' -and
        $hookInput.tool_name -is [string] -and $hookInput.tool_name -cin @('Bash', 'PowerShell') -and
        $id -is [string] -and $id -cmatch '\A[A-Za-z0-9_-]{1,128}\z' -and
        -not (Test-Path -LiteralPath $flag -ErrorAction Stop)) {
        $claims = Join-Path $state 'push-claims'
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try { $digest = $sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($id)) }
        finally { $sha256.Dispose() }
        $hex = [BitConverter]::ToString($digest).Replace('-', '').ToLowerInvariant()
        $claimPath = Join-Path $claims "$hex.claim"
        if ([IO.File]::Exists($claimPath) -and
            [IO.File]::GetLastWriteTimeUtc($claimPath) -ge [datetime]::UtcNow.AddMinutes(-15)) {
            Move-Item -LiteralPath $claimPath -Destination $flag -ErrorAction Stop
            $restored = $true
        }
    }
} catch {}

try {
    $reason = [string]$hookInput.reason
    $line = [ordered]@{
        at = [datetime]::UtcNow.ToString('o')
        session_id = [string]$hookInput.session_id
        tool = [string]$hookInput.tool_name
        tool_use_id = [string]$hookInput.tool_use_id
        reason = $reason.Substring(0, [Math]::Min(300, $reason.Length))
        is_push = [string]$hookInput.tool_input.command -imatch 'push'
        restored = $restored
    } | ConvertTo-Json -Compress
    # AppendAllText rejects concurrent writers. Serialize only the log append.
    $mutex = [Threading.Mutex]::new($false, 'Local\ClaudePushClaimDenialLog')
    try {
        try { [void]$mutex.WaitOne() } catch [Threading.AbandonedMutexException] {}
        try {
            [IO.File]::AppendAllText((Join-Path $state 'permission-denied.log'), $line + [Environment]::NewLine)
        } finally { $mutex.ReleaseMutex() }
    } finally { $mutex.Dispose() }
} catch {}

exit 0
