# Intent: require Line's docker-gc lifetime at creation and remind for Compose and builds.
# Status: local hook. Next: supervisor installs and smoke-tests. Blockers: none. Confidence: high.
try {
    $request = [Console]::In.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
    if ($request.tool_name -notin @('Bash', 'PowerShell')) { exit 0 }
    $command = $request.tool_input.command
    if ($command -isnot [string] -or $command -notmatch 'docker') { exit 0 }

    # Keep quoted text in one argument, including --label="...". Only unquoted
    # operators start a new command. A comment consumes the rest of its line.
    $tokenPattern = @'
#[^\r\n]*|[;&|(){}\r\n]|(?:[^\s;&|(){}"']+|"[^"]*"|'[^']*')+
'@
    $quotes = '"([^"]*)"|''([^'']*)'''
    $tokens = [regex]::Matches("`n" + $command, $tokenPattern)
    $reminder = $null
    $reason = $null
    for ($start = 1; $start -lt $tokens.Count; $start++) {
        if ($tokens[$start - 1].Value -notmatch '^[;&|({\r\n]') { continue }
        $exe = $tokens[$start].Value -replace $quotes, '$1$2'
        if ($exe -notmatch '^(?:.*[\\/])?docker(?<compose>-compose)?(?:\.exe)?$') { continue }
        $compose = $Matches.compose
        # Parentheses and braces can introduce another invocation but also occur
        # inside arguments such as $(pwd) and ${PWD}. Keep scanning for labels.
        $statement = [Collections.Generic.List[string]]::new()
        for ($j = $start + 1; $j -lt $tokens.Count; $j++) {
            $word = $tokens[$j].Value
            if ($word -match '^[#;&|\r\n]') { break }
            $statement.Add(($word -replace $quotes, '$1$2'))
        }
        $i = 0
        while ($i -lt $statement.Count) {
            if ($statement[$i] -cmatch '^(?:--context|-c|--host|-H|--config|--log-level|-l)(=.*)?$') {
                if ($statement[$i] -notlike '*=*') { $i++ }
            } elseif ($statement[$i] -cnotin @('-D', '--debug', '--tls', '--tlsverify')) {
                break
            }
            $i++
        }
        if ($i -ge $statement.Count) { continue }
        # Global option values are not subcommands or run flags.
        $statement.RemoveRange(0, $i)
        $i = 0
        $verb = $statement[$i]
        if ($verb -in @('container', 'volume', 'buildx', 'image')) {
            $i++
            $verb += ' ' + $statement[$i]
        }

        if ($compose -or $verb -eq 'compose' -or $verb -in @('build', 'buildx build', 'image build')) {
            if ($reminder -or $statement -cmatch 'line\.lifetime') { continue }
            if ($compose -or $verb -eq 'compose') {
                if ($statement -match '^(up|run|create)$') {
                    $reminder = 'Add labels: {line.lifetime: once|keep|until=YYYY-MM-DD} to Compose services and named volumes.'
                }
            } else {
                $reminder = 'Add --label line.lifetime=keep to the build. Image labels mark keep only. once/until on images never delete them.'
            }
            continue
        }
        if ($verb -notin @('run', 'create', 'container run', 'container create', 'volume create')) { continue }
        if ($statement -ccontains '--help') { continue }

        $hasLifetime = $false
        $invalid = $false
        for ($i++; $i -lt $statement.Count; $i++) {
            if ($statement[$i] -cin @('--label', '-l')) {
                $i++
                $label = $statement[$i]
            } elseif ($statement[$i] -cmatch '^(?:--label|-l)=(.*)$') {
                $label = $Matches[1]
            } else { continue }
            if ($label -cnotmatch '^line\.lifetime(?:=|$)') { continue }
            $hasLifetime = $true
            if ($label -cin @('line.lifetime=keep', 'line.lifetime=once')) { continue }
            $day = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($label, "'line.lifetime=until='yyyy-MM-dd",
                    [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$day)) {
                $invalid = $true
                break
            }
        }
        if ($hasLifetime -and -not $invalid) { continue }
        if (-not $hasLifetime -and $verb -in @('run', 'container run') -and $statement -ccontains '--rm') { continue }
        $reason = "docker $verb requires a valid --label line.lifetime value. " +
            'keep = never auto-deleted, once = deleted 1 day after last use, until=YYYY-MM-DD = deleted after that UTC day. ' +
            'Examples: docker run --label line.lifetime=once ... or docker volume create --label line.lifetime=keep <name>. ' +
            'Optional: --label line.owner=<repo or task>. For existing objects: ~/.claude/bin/docker-gc.ps1 -Keep "volume:<name>"'
        break
    }
    if ($reason) {
        $output = @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = $reason } }
    } elseif ($reminder) {
        $output = @{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; additionalContext = $reminder } }
    } else { exit 0 }
    [Console]::Out.WriteLine(($output | ConvertTo-Json -Compress -Depth 4))
} catch {}
exit 0
