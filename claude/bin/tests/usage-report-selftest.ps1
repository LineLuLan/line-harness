# Intent: exercise Line's usage accounting against isolated, reproducible sources.
# Status: offline integration checks. Next: compare the same report with host logs.
# Blockers: none for fixtures. Confidence: assertions cover totals and missing data.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$report = Join-Path (Split-Path $PSScriptRoot) 'usage-report.ps1'
$hook = Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'hooks/usage-review-due.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('usage-report-' + [guid]::NewGuid())
$utf8 = New-Object Text.UTF8Encoding($false)
$cases = 0
$passed = 0

function Put($relative, [string[]]$lines) {
    $path = Join-Path $root $relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllLines($path, $lines, $utf8)
}
function Row($object) { ConvertTo-Json -InputObject $object -Depth 8 -Compress }
function Stamp($local) { ([datetime]::ParseExact($local,'yyyy-MM-ddTHH:mm:ss',[cultureinfo]::InvariantCulture)).ToUniversalTime().ToString('o') }
function Case($name, [scriptblock]$check) {
    $script:cases++
    try {
        if (-not (& $check)) { throw 'assertion failed' }
        $script:passed++
        "PASS $name"
    } catch { "FAIL $name" }
}
function Token($inputCount, $cached, $output, $total) {
    Row @{type='event_msg';payload=@{type='token_count';info=@{total_token_usage=@{
        input_tokens=$inputCount;cached_input_tokens=$cached;output_tokens=$output;total_tokens=$total}}}}
}
function Assistant($id,$amount,$model='fable-test',$stamp='2025-01-07T14:00:00') {
    Row @{type='assistant';timestamp=(Stamp $stamp);message=@{id=$id;model=$model;usage=@{
        input_tokens=2;cache_creation_input_tokens=3;cache_read_input_tokens=4;output_tokens=$amount}}}
}
function RunFixture($id,$packet,$mode,$sid,$stamp='2025-01-07T00:00:00') {
    Put "runs/$id/run.json" (Row @{runId=$id;startedUtc=(Stamp $stamp);specFile=(Join-Path $root $packet)
        accountHome=(Join-Path $root 'main');sandboxMode=$mode})
    if ($sid) { Put "runs/$id/session.txt" $sid }
}
$envBefore = $env:CODEX_DO_STATE_DIR
$writer = $null
try {
    $a='00000000-0000-4000-a000-000000000001'
    $b='00000000-0000-4000-a000-000000000002'
    $packet="TIER: Standard-B`nTYPE: other`nFEATURE: meter`nGOAL: private-sentinel`n"
    $block="KNOWN PITFALLS:`n- private-sentinel`n"
    Put 'packet.txt' ($packet+$block+'DONE WHEN: finished')
    Put 'plain.txt' 'GOAL: private-sentinel'
    RunFixture 'one' 'packet.txt' 'read-only' $a
    RunFixture 'two' 'gone.txt' 'workspace-write' ''
    RunFixture 'three' 'plain.txt' 'workspace-write' ''
    RunFixture 'old' 'plain.txt' 'read-only' $b '2025-01-06T23:59:59'
    $roll="main/sessions/2025/01/07/rollout-2025-01-07T00-00-00-$a.jsonl"
    Put $roll @((Token 80 0 20 100),'{"type":"event_msg","payload":{"type":"token_count","info":null}}',(Token 200 150 50 250),'{')
    Put "second/sessions/2025/01/08/rollout-2025-01-08T00-00-00-$b.jsonl" (Token 2000 10 2 2002)
    Put "second/sessions/2025/01/06/rollout-old-$b.jsonl" '{'
    # The writer stays open during both JSON and Markdown reports.
    $writer=[IO.File]::Open((Join-Path $root $roll),'Open','Write','ReadWrite')
    $agents='projects/proj/session/subagents'
    Put "$agents/agent-a.jsonl" @((Row @{type='user';message=@{content=@(@{text='private-sentinel'},@{text='  FABLE-OK: verify'})}}),
        (Row @{type='user';message=@{content='CLAUDE-OK: ignore'}}),
        (Assistant m1 10),(Assistant m1 30),(Assistant m2 5))
    Put "$agents/agent-b.jsonl" @((Row @{type='user';message=@{content="private-sentinel`nCLAUDE-OK: audit"}}),(Assistant b 7))
    Put "$agents/agent-c.jsonl" (Assistant c 8)
    Put "$agents/agent-d.jsonl" @((Assistant x 5 'opus' '2025-01-06T23:00:00'),(Assistant d 4 'opus'))
    Put "$agents/agent-old.jsonl" (Assistant e 77 'opus' '2025-01-09T00:00:00')
    $from = Stamp '2025-01-07T00:00:00'
    $through = Stamp '2025-01-08T23:59:59'
    Put 'judge.jsonl' @((Row @{utc=$from;mode='review';tier='Important';tokens=@{input=5;cached=3;output=2}}),
        (Row @{utc=$through;mode='review';tier='Important'}))
    Put 'ontology.json' '{"lessons":[{"category":"logic","status":"certified"},{"category":"other","status":"draft"}]}'
    $findings = @(foreach ($day in 5,7) {
        $specs = if ($day -eq 5) {2} else {3}
        foreach ($i in 1..$specs) {
            foreach ($j in 1..2) {Row @{utc=(Stamp "2025-01-0${day}T12:00:00");category='logic';specFile="s$i"}}
        }
    })
    Put 'findings.jsonl' ($findings+(Row @{utc=$from;category='logic';specFile='s4';kind='note'}))
    Put 'reviews.jsonl' @((Row @{utc=$from;gates=@{test='PASS';lint='WARN'}}),
        (Row @{utc=$through;gates=@{test='FAIL';lint='SKIP';extra='custom'}}),'{')
    $p=@{Since='2025-01-07';Until='2025-01-08';RunsDir=(Join-Path $root runs)
        CodexHomes=@((Join-Path $root main),(Join-Path $root second));ClaudeProjectsDir=(Join-Path $root projects)
        JudgeRunsFile=(Join-Path $root judge.jsonl);ReviewsFile=(Join-Path $root reviews.jsonl)
        FindingsFile=(Join-Path $root findings.jsonl);Ontology=(Join-Path $root ontology.json)}
    $raw = & $report @p -Json
    $r = $raw | ConvertFrom-Json
    Case 'worker last total, packet headers and sandbox' {
        $g=$r.workerRuns | Where-Object feature -eq meter
        $g.tier -eq 'Standard-B' -and $g.type -eq 'other' -and $g.sandbox -eq 'read-only' -and
        $g.runs -eq 1 -and $g.withTokens -eq 1 -and $g.input -eq 200 -and $g.cached -eq 150 -and $g.output -eq 50 -and $g.total -eq 250
    }
    Case 'missing packet, optional feature and missing sessions' {
        $g=$r.workerRuns | Where-Object feature -eq '(none)'
        $g.sandbox -eq 'write' -and $g.runs -eq 2 -and $g.noSession -eq 2 -and $g.withTokens -eq 0
    }
    Case 'folder date window and worker share across accounts' {
        $r.allSessions[0].total -eq 250 -and $r.allSessions[1].total -eq 2002 -and $r.allSessions[2].total -eq 2252
    }
    Case 'subagent last message usage and routing reasons' {
        $g=$r.subagents | Where-Object reason -eq 'fable:verify'
        $g.subagents -eq 1 -and $g.input -eq 4 -and $g.cacheWrite -eq 6 -and $g.cacheRead -eq 8 -and $g.output -eq 35 -and
        ($r.subagents | Where-Object reason -eq 'claude:audit').output -eq 7 -and
        ($r.subagents | Where-Object reason -eq 'fable:unmarked').output -eq 8 -and ($r.subagents | Where-Object reason -eq other).output -eq 9
    }
    Case 'judge rows with and without tokens' {
        $g=$r.judges[0]
        $g.mode -eq 'review' -and $g.tier -eq 'Important' -and $g.runs -eq 2 -and $g.withTokens -eq 1 -and $g.input -eq 5 -and $g.cached -eq 3 -and $g.output -eq 2
    }
    Case 'packet block boundary and estimate' {
        $g=$r.ontology
        $g.packets -eq 2 -and $g.withBlock -eq 1 -and $g.chars -eq $block.Length -and $g.estimate -eq [math]::Ceiling($block.Length/4)
    }
    Case 'certified findings per distinct spec in equal windows' {
        $g=$r.ontology.categories[0]
        $r.ontology.categories.Count -eq 1 -and $g.currentFindings -eq 6 -and $g.currentSpecs -eq 3 -and $g.previousFindings -eq 4 -and
        $g.previousSpecs -eq 2 -and $g.currentRate -eq 2 -and $g.previousRate -eq 2 -and $g.changePercent -eq 0
    }
    Case 'review counts for named gates and unknown status' {
        $g=$r.reviews.gates | Where-Object gate -eq test
        $l=$r.reviews.gates | Where-Object gate -eq lint
        $r.reviews.count -eq 2 -and $g.PASS -eq 1 -and $g.FAIL -eq 1 -and $l.WARN -eq 1 -and $l.SKIP -eq 1 -and
        ($r.reviews.gates | Where-Object gate -eq extra).other -eq 1
    }
    Case 'malformed and partial JSONL counted once' {$r.malformed -eq 2}
    $out=Join-Path $root result.md
    $null=& $report @p -OutFile $out
    $md=[IO.File]::ReadAllText($out)
    Case 'six Markdown tables, invariant numbers and no message text' {
        [regex]::Matches($md,'(?m)^## ').Count -eq 6 -and $md.Contains('2,252') -and $md.Contains('|') -and
        -not $md.Contains('private-sentinel') -and -not ($raw -match 'private-sentinel')
    }
    $null=& $report @p -OutFile $out -Json
    Case 'JSON replaces prior report in the requested file' {
        $LASTEXITCODE -eq 0 -and ([IO.File]::ReadAllText($out) | ConvertFrom-Json).allSessions[2].total -eq 2252
    }
    $p.JudgeRunsFile=Join-Path $root missing.jsonl
    $lock=[IO.File]::Open($p.ReviewsFile,'Open','Read','None')
    try { $partial=(& $report @p) -join "`n"; $partialExit=$LASTEXITCODE } finally { $lock.Dispose() }
    Case 'missing and unreadable sources preserve remaining sections' {
        $partialExit -eq 0 -and $partial.Contains("source missing: $($p.JudgeRunsFile)") -and $partial.Contains("unreadable: $($p.ReviewsFile)") -and $partial.Contains('fable:verify')
    }
    $env:CODEX_DO_STATE_DIR=$root
    $line=@(& $hook)
    Case 'hook ignores missing marker' {$LASTEXITCODE -eq 0 -and $line.Count -eq 0}
    foreach ($days in 0,-1,1) {
        $due=[datetime]::Today.AddDays($days).ToString('yyyy-MM-dd')
        Put 'usage-review.due' "$due|measure"
        $line=@(& $hook)
        Case "hook date offset $days" {
            $LASTEXITCODE -eq 0 -and $(if ($days -gt 0) {$line.Count -eq 0} else {
                $line.Count -eq 1 -and $line[0] -ceq "[usage-review] due since ${due}: run measure, review with Line, then delete $(Join-Path $root usage-review.due)"
            })
        }
    }
    Put 'usage-review.due' 'bad|measure'
    $line=@(& $hook)
    Case 'hook ignores malformed date' {$LASTEXITCODE -eq 0 -and $line.Count -eq 0}
} catch {
    $cases++
    "FAIL fixture execution at line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"
} finally {
    if ($writer) { $writer.Dispose() }
    $env:CODEX_DO_STATE_DIR=$envBefore
    if ([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($root) -match '^usage-report-[0-9a-f-]{36}$' -and [IO.Directory]::Exists($root)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
"$passed/$cases"
if ($passed -ne $cases) { exit 1 }
exit 0
