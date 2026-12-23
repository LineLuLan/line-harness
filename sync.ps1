# Intent: Refresh Line's public Claude backup. Status: writes gated on a clean scan. Confidence: tests\sync-selftest.ps1.
param(
    [string]$LiveClaude = "$env:USERPROFILE\.claude",
    [string]$MemoryDir = "$env:USERPROFILE\.claude\projects\C--Users-ADMIN\memory",
    [string]$RepoRoot = $PSScriptRoot,
    [string]$Replacements = 'D:\Backups\pii-clean-2026-11-15\replacements.txt',
    [string]$ManifestPath = "$env:USERPROFILE\.claude\state\sync-manifest.json",
    [switch]$DryRun
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Replacements -PathType Leaf)) {
    Write-Output 'replacements file not found'
    exit 4
}

$utf8 = New-Object System.Text.UTF8Encoding($false, $true)
$ruleFile = (Resolve-Path -LiteralPath $Replacements).ProviderPath
$rules = @(foreach ($line in [IO.File]::ReadAllLines($ruleFile, $utf8)) {
    $delimiter = $line.IndexOf('==>', [StringComparison]::Ordinal)
    if ($delimiter -lt 0) { continue }
    $left = $line.Substring(0, $delimiter)
    $right = $line.Substring($delimiter + 3)
    $regex = $null
    if ($left.StartsWith('regex:', [StringComparison]::Ordinal)) {
        try { $regex = [regex]::new($left.Substring(6)) }
        catch { throw 'Invalid regex in replacements file' }
    } elseif ($left.Length -eq 0) {
        throw 'Empty literal in replacements file'
    }
    [pscustomobject]@{ Left = $left; Right = $right; Regex = $regex }
})

$extensions = '.ps1', '.psm1', '.js', '.mjs', '.cjs', '.ts', '.tsx', '.json', '.md', '.txt', '.cmd', '.bat', '.toml', '.yml', '.yaml'
$topFiles = 'CLAUDE.md', 'settings.json', 'statusline-ultrathink.js'
$folders = 'bin', 'hooks', 'docs', 'ontology', 'mods', 'commands', 'tests', 'judge'
$allowedDomains = 'anthropic.com', 'users.noreply.github.com', 'example.com', 'example.org', 'openai.com'
$email = [regex]'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
$secrets = [ordered]@{
    'ghp'         = [regex]'ghp_[A-Za-z0-9]{20,}'
    'github_pat'  = [regex]'github_pat_[A-Za-z0-9_]{20,}'
    'sk'          = [regex]'sk-[A-Za-z0-9_-]{20,}'
    'xai'         = [regex]'xai-[A-Za-z0-9]{20,}'
    'AKIA'        = [regex]'AKIA[0-9A-Z]{16}'
    'private-key' = [regex]'-----BEGIN [A-Z ]*PRIVATE KEY-----'
}

# Index names without reading contents. Walking directories explicitly avoids following junctions.
function Get-MirrorIndex($base, $memory, [switch]$Source) {
    $index = @{}
    if (-not $Source) {
        foreach ($root in @($RepoRoot, $base)) {
            if ((Test-Path -LiteralPath $root) -and
                ((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $linkedDirectories[$root] = $true
                return $index
            }
        }
    }
    foreach ($name in $topFiles) {
        $path = Join-Path $base $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $index["claude\$name"] = Get-Item -LiteralPath $path -Force
        }
    }
    foreach ($name in ($folders + 'memory')) {
        $dir = if ($name -eq 'memory') { $memory } else { Join-Path $base $name }
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            if ($Source) { Write-Host "INFO missing source folder $name" }
            continue
        }
        $first = Get-Item -LiteralPath $dir -Force
        $pending = New-Object 'System.Collections.Generic.Stack[System.IO.DirectoryInfo]'
        $pending.Push($first)
        while ($pending.Count) {
            $directory = $pending.Pop()
            if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                if ($Source) {
                    Write-Host 'INFO skipping linked source directory'
                } else {
                    $linkedDirectories[$directory.FullName] = $true
                }
                continue
            }
            foreach ($item in (Get-ChildItem -LiteralPath $directory.FullName -Force)) {
                if ($item.PSIsContainer) {
                    if (-not $Source -or $name -ne 'memory') { $pending.Push($item) }
                } elseif (-not $Source -or $name -ne 'memory' -or $item.Extension -eq '.md') {
                    $relative = $item.FullName.Substring($first.FullName.TrimEnd('\').Length + 1)
                    $index["claude\$name\$relative"] = $item
                }
            }
        }
    }
    return $index
}

function Get-RedactedText([string]$value, [ref]$ruleHit) {
    foreach ($rule in $rules) {
        if ($null -eq $rule.Regex) {
            if ($ruleHit -and $value.Contains($rule.Left)) { $ruleHit.Value = $true }
            $value = $value.Replace($rule.Left, $rule.Right)
        } else {
            try {
                if ($ruleHit -and $rule.Regex.IsMatch($value)) { $ruleHit.Value = $true }
                $value = $rule.Regex.Replace($value, $rule.Right)
            } catch { throw 'Regex replacement failed' }
        }
    }
    return $value
}

function Find-Leaks([string]$value, [string]$path, [switch]$KindsOnly) {
    $number = 0
    foreach ($line in [regex]::Split($value, '\r\n|\r|\n')) {
        $number++
        if ($line.Contains('@')) {
            foreach ($hit in $email.Matches($line)) {
                $address = $hit.Value
                $domain = $address.Substring($address.IndexOf('@') + 1)
                if ($domain -in $allowedDomains -or $address -eq 'git@github.com') { continue }
                if ($KindsOnly) { 'email'; continue }
                # A hostname can itself contain a token. Mask that token in the diagnostic too.
                foreach ($pattern in $secrets.Values) { $domain = $pattern.Replace($domain, '***') }
                "LEAK email ${path}:$number $($address[0])***@$domain"
            }
        }
        foreach ($pattern in $secrets.GetEnumerator()) {
            foreach ($hit in $pattern.Value.Matches($line)) {
                if ($KindsOnly) { 'secret'; continue }
                "LEAK secret ${path}:$number $($pattern.Key)"
            }
        }
    }
}

function Get-PathLeakKinds([string]$path) {
    $matched = $false
    $redacted = Get-RedactedText $path ([ref]$matched)
    if ($matched) { 'rule' }
    Find-Leaks $path -KindsOnly
    if (-not [string]::Equals($path, $redacted, [StringComparison]::Ordinal)) {
        Find-Leaks $redacted -KindsOnly
    }
}

function Assert-TargetParents([string]$target) {
    $parent = [IO.Directory]::GetParent($target)
    while ($null -ne $parent) {
        if ($linkedDirectories.ContainsKey($parent.FullName) -or
            ($parent.Exists -and ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw 'Linked directory on destination path'
        }
        if ($parent.FullName.TrimEnd('\') -eq $RepoRoot.TrimEnd('\')) { return }
        $parent = $parent.Parent
    }
    throw 'Target outside repository'
}

function Write-AtomicFile([string]$target, [byte[]]$bytes, [bool]$replace) {
    $parent = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    # Create an exclusive sibling. Replacing the directory entry preserves other hard links.
    $temp = Join-Path $parent.FullName ([IO.Path]::GetRandomFileName())
    $stream = [IO.File]::Open($temp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        try { $stream.Write($bytes, 0, $bytes.Length) }
        finally { $stream.Dispose() }
        if ($replace) { [IO.File]::Replace($temp, $target, [NullString]::Value) }
        else { [IO.File]::Move($temp, $target) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

$RepoRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RepoRoot)
$mirror = Join-Path $RepoRoot 'claude'
$linkedDirectories = @{}
$source = Get-MirrorIndex $LiveClaude $MemoryDir -Source
$destination = Get-MirrorIndex $mirror (Join-Path $mirror 'memory')
$changes = New-Object 'System.Collections.Generic.List[object]'
$hashes = [ordered]@{}
$new = 0
$updated = 0
$unchanged = 0
$skipped = 0
$leakExit = 0
$index = 0
foreach ($path in ($source.Keys | Sort-Object)) {
    $index++
    $file = $source[$path]
    if ($file.Length -gt 2MB) {
        if (Get-PathLeakKinds $path) { Write-Output 'SKIPPED-LARGE [redacted]' }
        else { Write-Output "SKIPPED-LARGE $path" }
        $skipped++
        continue
    }
    if ($file.Extension -notin $extensions -or $file.Name -match '(\.bak|\.log$|\.tmp$|^\.env|credential|^auth\.json$)' -or
        $path -match '\\(node_modules|__pycache__|\.claude-plugin\\types)\\' -or
        # Work-repo ontology snapshots describe private company code; they never go public (2026-12-24).
        $path -match '^claude\\ontology\\repos\\' -or
        ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        $skipped++
        continue
    }

    try { $bytes = [IO.File]::ReadAllBytes($file.FullName) }
    catch { throw "Could not read source file $index" }
    # Record the exact live bytes before BOM handling, redaction and the unchanged-file shortcut.
    if (-not $DryRun) {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = $sha.ComputeHash($bytes) }
        finally { $sha.Dispose() }
        $hashes[$path] = -join ($h | ForEach-Object { $_.ToString('x2') })
    }
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xef -and $bytes[1] -eq 0xbb -and $bytes[2] -eq 0xbf) { $offset = 3 }
    $value = $utf8.GetString($bytes, $offset, $bytes.Length - $offset)
    $value = Get-RedactedText $value
    # Reserve the original prefix length so even an empty BOM-bearing file round-trips.
    $final = New-Object byte[] ($offset + $utf8.GetByteCount($value))
    [Array]::Copy($bytes, $final, $offset)
    [void]$utf8.GetBytes($value, 0, $value.Length, $final, $offset)
    $exists = $destination.ContainsKey($path)
    if ($exists) {
        $dest = $destination[$path]
        if ($dest.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked destination for source file $index" }
        try { $same = $dest.Length -eq $final.Length -and [Linq.Enumerable]::SequenceEqual($final, [IO.File]::ReadAllBytes($dest.FullName)) }
        catch { throw "Could not compare destination for source file $index" }
        if ($same) {
            $unchanged++
            continue
        }
        $updated++
        $action = 'UPDATED'
    } else {
        $new++
        $action = 'NEW'
    }
    $kinds = @(Get-PathLeakKinds $path | Select-Object -Unique)
    $display = $path
    if ($kinds.Count) {
        $display = "file $index"
        foreach ($kind in $kinds) {
            Write-Output "LEAK path $kind $index"
            if ($kind -eq 'secret') { $leakExit = 3 }
            elseif ($leakExit -eq 0) { $leakExit = 2 }
        }
    } else {
        Write-Output "$action $path"
    }
    foreach ($hit in (Find-Leaks $value $display)) {
        Write-Output $hit
        if ($hit.StartsWith('LEAK secret ')) { $leakExit = 3 }
        elseif ($leakExit -eq 0) { $leakExit = 2 }
    }
    if ($leakExit -eq 0) {
        $target = Join-Path $RepoRoot $path
        if ($DryRun) { $final = $null }
        $changes.Add([pscustomobject]@{ Target = $target; Bytes = $final; Updated = $exists })
    }
}

if ($leakExit -eq 0) {
    foreach ($change in $changes) { Assert-TargetParents $change.Target }
}
if (-not $DryRun -and $leakExit -eq 0) {
    foreach ($change in $changes) {
        Assert-TargetParents $change.Target
        Write-AtomicFile $change.Target $change.Bytes $change.Updated
    }
    # Publish the DRIFT baseline only after all mirror writes succeed, including a no-change sync.
    $ManifestPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ManifestPath)
    $manifest = [ordered]@{
        version = 1
        syncedAt = [datetime]::UtcNow.ToString('o')
        files = $hashes
    } | ConvertTo-Json -Depth 4
    Write-AtomicFile $ManifestPath ($utf8.GetBytes($manifest)) ([IO.File]::Exists($ManifestPath))
}
$only = @($destination.Keys | Where-Object { -not $source.ContainsKey($_) } | Sort-Object)
Write-Output "sync: new=$new updated=$updated unchanged=$unchanged skipped=$skipped only-in-repo=$($only.Count) dryrun=$($DryRun.IsPresent.ToString().ToLowerInvariant())"
foreach ($path in $only) {
    if (Get-PathLeakKinds $path) { Write-Output 'ONLY-IN-REPO [redacted]' }
    else { Write-Output "ONLY-IN-REPO $path" }
}
exit $leakExit
