# Intent: exercise Line's lifetime policy through the real hook without running Docker.
# Status: local fixtures. Next: host smoke test. Blockers: none. Confidence: high.
. (Join-Path $PSScriptRoot 'hook-test-lib.ps1')
$hook = Join-Path $PSScriptRoot '..\hooks\docker-lifetime-guard.ps1'
if (-not (Test-Path -LiteralPath $hook)) { throw 'docker-lifetime-guard.ps1 is missing' }

$deny = @(
    'docker run x'
    'docker.exe create x'
    'docker container run x'
    'docker container create --rm x'
    'docker volume create data'
    'docker run --rm --label line.lifetime=bad x'
    'docker run --rm -l line.lifetime= x'
    'docker run --label line.lifetime=until=tomorrow x'
    'docker run --label line.lifetime=until=2027-02-29 x'
    'docker run --label ''line.lifetime="keep"'' x'
    'docker run --label line.lifetime=once-more x'
    'docker run --label line.lifetime=KEEP x'
    'docker run -l line.lifetime=keep --label=line.lifetime=bad x'
    'docker run --label line.owner=once x'
    'docker run -e line.lifetime=once x'
    'docker run x # --label line.lifetime=keep'
    'docker run x "--label line.lifetime=once"'
    'docker --context x run x'
    'docker --config "--rm" run demo'
    'docker -c=x --host tcp://host -H=y --config "my dir" -l debug --log-level=info -D --debug --tls --tlsverify run x'
    '& "C:\Program Files\Docker\Docker\resources\bin\docker.exe" run x'
    '/usr/local/bin/docker run x'
    'echo ok && docker run x'
    'echo ok || docker run x'
    'echo ok | docker run x'
    'echo ok & docker run x'
    '(docker run x)'
    'if ($ok) { docker run x }'
    "# docker ps`r`ndocker run x"
    'docker run x; docker run --label line.lifetime=once y'
    'docker run x && echo --label line.lifetime=once'
    'docker run x || echo --help'
    'docker run x | echo --rm'
    "docker run x`necho --rm"
    'docker run --rm x; docker volume create data'
    'docker compose up; docker run x'
)
$allow = @(
    'docker run --label line.lifetime=once x'
    'docker run --label=line.lifetime=keep x'
    'docker run -l line.lifetime=until=2027-01-31 x'
    'docker run --label line.lifetime=until=2028-02-29 x'
    'docker run -v ${PWD}:/work --label line.lifetime=keep x'
    'docker run -v $(pwd):/work --label line.lifetime=once x'
    'docker run --label="line.lifetime=once" x'
    'docker container create --label ''line.lifetime=keep'' x'
    'docker create "--label" "line.lifetime=once" x'
    'docker run --rm x'
    'docker container run --rm --label line.owner=test x'
    'docker volume create --label line.lifetime=keep data'
    'docker ps'
    'docker volume ls'
    'docker run --help'
    'echo "docker run"'
    'grep "docker run" file'
    '# docker run'
    'echo "text; docker run x" # && docker create'
    'docker compose up --label line.lifetime=once'
    'docker build --label line.lifetime=keep .'
    'docker compose down'
    'docker --context run compose ps'
    'docker buildx ls'
)
$cases = @(
    @{ Command = 'docker run x'; Tool = 'Bash'; Expect = 'deny' }
    @{ Command = 'docker run x; docker volume create data'; Expect = 'deny'; First = 'docker run' }
    @{ Command = 'docker run x'; Tool = 'Read'; Expect = 'allow' }
    @{ Raw = '{invalid docker run'; Expect = 'allow' }
    @{ Raw = '{"tool_name":"Bash","tool_input":{"command":["docker run x"]}}'; Expect = 'allow' }
    @{ Raw = '{"tool_name":"PowerShell","tool_input":{}}'; Expect = 'allow' }
)
foreach ($command in $deny) { $cases += @{ Command = $command; Expect = 'deny' } }
foreach ($command in $allow) { $cases += @{ Command = $command; Expect = 'allow' } }
foreach ($command in @('docker compose up', 'docker-compose run x', 'docker compose -f app.yml create', 'docker compose up; docker build .')) {
    $cases += @{ Command = $command; Expect = 'compose' }
}
foreach ($command in @('docker build .', 'docker buildx build .', 'docker image build .', 'docker build . && docker compose up')) {
    $cases += @{ Command = $command; Expect = 'build' }
}
$temp = New-TestFolder
try {
    foreach ($case in $cases) {
        $tool = 'PowerShell'
        if ($case.Tool) { $tool = $case.Tool }
        $payload = if ($case.Raw) { $case.Raw } else { New-ShellPayload $case.Command $tool }
        $result = Invoke-TestHook $hook $payload $temp
        Assert-True ($result.ExitCode -eq 0 -and -not $result.Error) "clean exit for $payload $($result.Error)"
        if ($case.Expect -eq 'allow') {
            Assert-True (-not $result.Output) "silent allow for $payload"
            continue
        }
        $output = ($result.Output | ConvertFrom-Json).hookSpecificOutput
        Assert-True ($output.hookEventName -ceq 'PreToolUse') "event for $payload"
        if ($case.Expect -eq 'deny') {
            Assert-True ((Get-HookDecision $result) -clike 'deny|*' -and -not $output.additionalContext) "deny for $payload"
            $reason = $output.permissionDecisionReason
            Assert-True ($reason -notmatch '[^\x00-\x7F]') 'ASCII denial'
            if ($case.First) { Assert-True ($reason.StartsWith($case.First)) 'first denial wins' }
            foreach ($part in @('keep = never auto-deleted', 'once = deleted 1 day after last use',
                'until=YYYY-MM-DD = deleted after that UTC day', 'docker run --label line.lifetime=once ...',
                'docker volume create --label line.lifetime=keep <name>', '--label line.owner=<repo or task>',
                '~/.claude/bin/docker-gc.ps1 -Keep "volume:<name>"')) {
                Assert-True ($reason.Contains($part)) "denial includes $part"
            }
        } else {
            Assert-True (-not $output.permissionDecision) "reminder only for $payload"
            $context = $output.additionalContext
            if ($case.Expect -eq 'compose') {
                Assert-True ($context.Contains('labels: {line.lifetime: once|keep|until=YYYY-MM-DD}') -and
                    $context -match 'services' -and $context -match 'named volumes') "compose reminder for $payload"
            } else {
                Assert-True ($context.Contains('--label line.lifetime=') -and $context -match 'keep only' -and
                    $context -match 'once/until on images never delete') "build reminder for $payload"
            }
        }
    }
} finally { Remove-TestFolder $temp }
Complete-Tests
