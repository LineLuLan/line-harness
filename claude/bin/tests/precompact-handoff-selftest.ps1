# Intent: verify summary instructions through the hook process. Status: isolated fixtures. Next: none. Blockers: none. Confidence: timed runs.
$ErrorActionPreference = 'Stop'
$hook = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'hooks\precompact-handoff.ps1'
$savedProfile = $env:USERPROFILE
$savedProject = $env:CLAUDE_PROJECT_DIR
$fixtureRoot = Join-Path $env:TEMP ('precompact-handoff-selftest-' + [guid]::NewGuid().ToString('N'))

function Assert-Summary($label, $expectedPath, $excludedPath) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $output = @('{}' | powershell -NoProfile -ExecutionPolicy Bypass -File $hook 2>&1) -join "`n"
    $timer.Stop()
    if ($LASTEXITCODE -ne 0) { throw "$label hook exit $LASTEXITCODE" }
    if ($timer.ElapsedMilliseconds -ge 2000) { throw "$label took $($timer.ElapsedMilliseconds) ms" }
    foreach ($term in @('current task', 'next step', 'runId', 'packet path', 'worktree path', 'decisions', 'Line', '.handoff', 'commits', 'rules')) {
        if (-not $output.Contains($term)) { throw "$label missing summary instruction: $term" }
    }
    if ($expectedPath -and -not $output.Contains($expectedPath)) { throw "$label missing $expectedPath" }
    if ($excludedPath -and $output.Contains($excludedPath)) { throw "$label included $excludedPath" }
    Write-Output "PASS: $label ($($timer.ElapsedMilliseconds) ms including startup)"
}

$null = New-Item -ItemType Directory -Path $fixtureRoot
try {
    $env:USERPROFILE = Join-Path $fixtureRoot 'profile'
    $env:CLAUDE_PROJECT_DIR = Join-Path $fixtureRoot 'repo'
    $nested = New-Item -ItemType Directory -Path (Join-Path $env:CLAUDE_PROJECT_DIR 'src') -Force
    Push-Location -LiteralPath $nested.FullName
    try {
        Assert-Summary 'missing handoff directories' '' ''
        $globalDir = New-Item -ItemType Directory -Path (Join-Path $env:USERPROFILE '.handoff') -Force
        $localDir = New-Item -ItemType Directory -Path (Join-Path $env:CLAUDE_PROJECT_DIR '.handoff')
        $globalFile = New-Item -ItemType File -Path (Join-Path $globalDir.FullName 'latest handoff.md')
        $localFile = New-Item -ItemType File -Path (Join-Path $localDir.FullName 'task.md')
        $null = New-Item -ItemType File -Path (Join-Path $localDir.FullName 'ignore.txt')
        $localFile.LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-2)
        Assert-Summary 'newest handoff in profile' $globalFile.FullName $localFile.FullName
        $globalFile.LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-3)
        Assert-Summary 'newest handoff in project' $localFile.FullName $globalFile.FullName
    }
    finally { Pop-Location }
}
finally {
    $env:USERPROFILE = $savedProfile
    $env:CLAUDE_PROJECT_DIR = $savedProject
    $resolved = (Resolve-Path -LiteralPath $fixtureRoot).ProviderPath
    if ((Split-Path -Parent $resolved) -ne [IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') -or
        (Split-Path -Leaf $resolved) -notlike 'precompact-handoff-selftest-*') { throw "Unsafe fixture cleanup path: $resolved" }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
