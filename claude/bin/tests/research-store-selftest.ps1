# Intent: exercise the public writer and finder against disposable stores.
# Status: executable regression suite. Next: run after store or schema changes.
# Blockers: none. Confidence: checks disk bytes, process exits and joined hits.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$bin = Split-Path $PSScriptRoot
$writer = Join-Path $bin 'research-add.ps1'
$finder = Join-Path $bin 'research-find.ps1'
$engine = Join-Path $PSHOME 'powershell.exe'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $tempRoot ('research selftest ' + [guid]::NewGuid().ToString('N'))
$oldStore = $env:RESEARCH_STORE
$oldEncoding = [Console]::OutputEncoding
$passed = 0
$total = 0
$qid = ''
$sids = @('','')

function Check($name, [scriptblock]$body) {
    $script:total++
    try { & $body; $script:passed++; "PASS $name" }
    catch { "FAIL $name - $($_.Exception.Message)" }
}
function Assert($ok, $message) { if (-not $ok) { throw $message } }
function Run-Child($scriptPath, $arguments, $expected = 0) {
    $ErrorActionPreference = 'Continue' # Native stderr is captured for negative cases.
    $output = & $engine -NoProfile -NonInteractive -File $scriptPath @arguments 2>&1
    $code = $LASTEXITCODE
    $message = ($output | Out-String).Trim()
    Assert ($code -eq $expected) "expected exit $expected, got $code ($message)"
    return $message
}
function Save-Batch($rows, $file) {
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $rows -Compress -Depth 5), $utf8)
}
function Reject($rows, $reason) {
    $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($env:RESEARCH_STORE))
    Save-Batch $rows $batch
    $message = Run-Child $writer @('-File', $batch) 2
    Assert ($message -match $reason) "unexpected rejection ($message)"
    $after = [Convert]::ToBase64String([IO.File]::ReadAllBytes($env:RESEARCH_STORE))
    Assert ($before -ceq $after) 'a rejected batch changed store bytes'
}

try {
    [void][IO.Directory]::CreateDirectory($work)
    $env:RESEARCH_STORE = Join-Path $work 'store.jsonl'
    [Console]::OutputEncoding = $utf8
    $batch = Join-Path $work 'batch.json'
    Check 'empty store lookup in a separate process' {
        Assert ((Run-Child $finder @('-Query','anything')) -ceq 'no prior research') 'unexpected empty output'
        Assert (-not [IO.File]::Exists($env:RESEARCH_STORE)) 'lookup created a store'
    }
    $word = 'quy' + [char]0x1ebf + 't'
    $tag = [string][char]0x0111 + [char]0x1ecb + 'nh'
    $question = @{kind='question'; text="$word policy"; decision='Choose a policy'; tags=@($tag); status='open'}
    Check 'named add then unaccented lookup in separate processes' {
        $script:qid = Run-Child $writer @('-Kind','question','-Text',$question.text,'-Decision',$question.decision,'-Tags',$tag,'-Status','open')
        Assert ($qid -cmatch '^[0-9a-f]{12}$') 'invalid question id'
        $hit = (Run-Child $finder @('-Query','DINH quyET','-Tag','dinh','-Json') | ConvertFrom-Json)
        Assert ($hit.id -ceq $qid -and $hit.question.id -ceq $qid -and $hit.text -ceq $question.text) 'question join or fold failed'
    }
    $source = @{kind='source'; questionId=$qid; path='notes.txt'; title='Notes'; published=$null; label='located'}
    $cited = $source.Clone()
    $cited.Remove('path')
    $cited.url = 'https://example.invalid/evidence'
    $cited.label = 'cited'
    $cited.published = '2026-09-01'
    Check 'path and URL sources, nullable publication and ordered batch IDs' {
        Save-Batch @($source,$cited) $batch
        $script:sids = @((Run-Child $writer @('-File',$batch)) -split '\r?\n')
        Assert ($sids.Count -eq 2 -and $sids[0] -cne $sids[1]) 'expected two distinct IDs'
    }
    $claim = @{kind='claim'; questionId=$qid; text="$word evidence"; sourceIds=$sids; confidence='high'; checked='2026-09-01'}
    $fresh = $claim.Clone()
    $fresh.checked = '2026-11-20'
    Check 'fixed-date stale and fresh claims with joined question and labeled sources' {
        Save-Batch @($claim,$fresh) $batch
        $ids = (Run-Child $writer @('-File',$batch)) -split '\r?\n'
        function Get-Date { [datetime]::new(2026,12,4,12,0,0,[DateTimeKind]::Utc) }
        $hits = ConvertFrom-Json (& $finder -Query 'evidence dinh' -Tag 'dinh' -Json)
        Assert ($hits.Count -eq 2 -and $hits[0].id -ceq $ids[0] -and $hits[1].id -ceq $ids[1]) 'claim search/order failed'
        Assert ($hits[0].stale -eq $true -and $hits[1].stale -eq $false) 'incorrect age decision'
        Assert ($hits[0].question.id -ceq $qid -and $hits[0].sources[0].label -ceq 'located' -and $hits[0].sources[1].id -ceq $sids[1]) 'incorrect evidence join'
        $plain = (& $finder -Query 'evidence') -join "`n"
        Assert (([regex]::Matches($plain,'\bSTALE\b')).Count -eq 1 -and $plain.Contains($qid) -and $plain.Contains('cited')) 'incomplete text output'
    }
    Check 'question lists both sources and filters require every word and the tag' {
        $hit = Run-Child $finder @('-Query','policy','-Json') | ConvertFrom-Json
        Assert ($hit.sources.Count -eq 2 -and $hit.sources[0].id -ceq $sids[0]) 'question sources missing'
        foreach ($argsList in @(@('-Query','policy absent'),@('-Query','policy','-Tag','other'))) {
            Assert ((Run-Child $finder $argsList) -ceq 'no prior research') 'unexpected match'
        }
    }
    Check 'strict UTF-8, no BOM, JSONL and reproducible hash IDs' {
        $bytes = [IO.File]::ReadAllBytes($env:RESEARCH_STORE)
        Assert ($bytes[0] -eq 123 -and $bytes[-1] -eq 10) 'invalid JSONL framing'
        $lines = $utf8.GetString($bytes).TrimEnd() -split '\r?\n'
        Assert ($lines.Count -eq 5) 'expected five records'
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            foreach ($line in $lines) {
                $row = ConvertFrom-Json $line
                $key = if ($row.kind -ne 'source') { $row.text } elseif ($row.PSObject.Properties['url']) { $row.url } else { $row.path }
                $digest = [BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($row.kind + $key + $row.utc))).Replace('-','').ToLowerInvariant()
                Assert ($digest.Substring(0,12) -ceq $row.id) 'hash mismatch'
            }
        } finally { $sha.Dispose() }
    }
    Check 'separate-process comma lists for SourceIds and Tags' {
        $cid = Run-Child $writer @('-Kind','claim','-QuestionId',$qid,'-Text','comma list claim','-SourceIds',($sids -join ','),'-Confidence','low','-Checked','2026-12-04')
        $qid2 = Run-Child $writer @('-Kind','question','-Text','comma tags','-Decision','d','-Tags','alpha, beta','-Status','dropped')
        $rows = @([IO.File]::ReadAllLines($env:RESEARCH_STORE, $utf8) | ForEach-Object { ConvertFrom-Json $_ })
        $c = $rows | Where-Object id -ceq $cid; $q2 = $rows | Where-Object id -ceq $qid2
        Assert ($c.sourceIds.Count -eq 2 -and $c.sourceIds[1] -ceq $sids[1]) 'comma SourceIds not split'
        Assert ($q2.tags.Count -eq 2 -and $q2.tags[1] -ceq 'beta') 'comma Tags not split'
    }
    foreach ($template in @($question,$source,$claim)) {
        foreach ($field in $template.Keys) {
            Check "reject missing $($template.kind).$field" {
                $bad = $template.Clone()
                $bad.Remove($field)
                Reject @($bad) $field
            }
        }
    }
    foreach ($case in @(
        @($question,'kind','unknown'), @($question,'status','pending'), @($question,'text',' '),
        @($question,'tags','scalar'), @($question,'tags',@('')), @($source,'label','seen'),
        @($source,'published','2026-02-30'), @($source,'questionId',$sids[0]), @($source,'url','both'),
        @($claim,'confidence','certain'), @($claim,'checked','2026-9-1'), @($claim,'questionId','missing'),
        @($claim,'sourceIds',@()), @($claim,'sourceIds',$sids[1]), @($claim,'sourceIds',@($sids[1],$qid))
    )) {
        Check "reject invalid $($case[0].kind).$($case[1]) [$($case[2])]" {
            $bad = $case[0].Clone()
            $bad[$case[1]] = $case[2]
            Reject @($bad) $case[1]
        }
    }
    Check 'located-only evidence rejects the entire mixed batch' {
        $bad = $claim.Clone()
        $bad.sourceIds = @($sids[0])
        Reject @($question,$bad) 'located'
    }
    Check 'batch input must be a JSON array' { Reject $question 'array' }
    Check 'null array entry rejects every record' { Reject @($question,$null) 'kind' }
    Check 'named source and claim accept one evidence ID and the exact age boundary' {
        $id = & $writer -Kind source -QuestionId $qid -Title 'Report' -Path 'report.txt' -Label read -Published $null
        Assert ($LASTEXITCODE -eq 0 -and $id -cmatch '^[0-9a-f]{12}$') 'named source failed'
        $rule = (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $bin '../ontology/harness.ontology.json')))).objects.research.staleAfterDays
        $checked = [datetime]::new(2026,12,4).AddDays(-$rule).ToString('yyyy-MM-dd')
        $claimId = & $writer -Kind claim -QuestionId $qid -Text 'boundary' -SourceIds $id -Confidence medium -Checked $checked
        Assert ($LASTEXITCODE -eq 0) 'named claim failed'
        function Get-Date { [datetime]::new(2026,12,4,12,0,0,[DateTimeKind]::Utc) }
        $hit = ConvertFrom-Json (& $finder -Query 'boundary' -Json)
        Assert ($hit[0].id -ceq $claimId -and $hit[0].stale -eq $false -and $hit[0].sources.Count -eq 1) 'incorrect boundary'
    }
    $status = @{kind='status'; questionId=$qid; status='answered'}
    Check 'named status appends one record and preserves the existing lines' {
        $before = [IO.File]::ReadAllText($env:RESEARCH_STORE,$utf8)
        $id = Run-Child $writer @('-Kind','status','-QuestionId',$qid,'-Status','answered')
        $after = [IO.File]::ReadAllText($env:RESEARCH_STORE,$utf8)
        Assert ($after.StartsWith($before,[StringComparison]::Ordinal)) 'prior records changed'
        $row = ConvertFrom-Json $after.Substring($before.Length)
        Assert (($row.PSObject.Properties.Name -join ',') -ceq 'kind,questionId,status,utc,id') 'unexpected status fields'
        Assert ($row.kind -ceq 'status' -and $row.questionId -ceq $qid -and $row.status -ceq 'answered' -and
            $row.id -ceq $id -and $id -cmatch '^[0-9a-f]{12}$') 'incorrect status record or ID'
    }
    Check 'claim hits show current status and unrelated questions keep their own status' {
        $hits = Run-Child $finder @('-Query','evidence','-Json') | ConvertFrom-Json
        Assert ($hits.Count -eq 2 -and $hits[0].question.status -ceq 'answered' -and
            $hits[1].question.status -ceq 'answered') 'missing status on claim hits'
        $hit = Run-Child $finder @('-Query','comma tags','-Json') | ConvertFrom-Json
        Assert ($hit.question.status -ceq 'dropped') 'incorrect fallback status'
    }
    foreach ($case in @(
        @('status','pending','Invalid status'), @('questionId',$sids[0],'existing question'),
        @('questionId','missing','existing question'), @('text','extra','Unexpected status field')
    )) {
        Check "reject status with $($case[0]) = $($case[1])" {
            $bad = $status.Clone()
            $bad[$case[0]] = $case[1]
            Reject @($bad) $case[2]
        }
    }
    $local = $status.Clone()
    $local.questionId = '@1'
    Check 'batch status resolves an earlier question to its stored ID' {
        Save-Batch @($question,$local) $batch
        $ids = (Run-Child $writer @('-File',$batch)) -split '\r?\n'
        $rows = @([IO.File]::ReadLines($env:RESEARCH_STORE,$utf8) | Select-Object -Last 2 | ForEach-Object { ConvertFrom-Json $_ })
        Assert ($ids.Count -eq 2 -and $rows[0].id -ceq $ids[0] -and $rows[1].id -ceq $ids[1] -and
            $rows[1].questionId -ceq $ids[0] -and $rows[1].status -ceq 'answered') 'incorrect batch reference'
    }
    Check 'batch status rejects a source row reference' { Reject @($source,$local) 'existing question' }
    Check 'batch status rejects a forward reference' {
        $bad = $local.Clone()
        $bad.questionId = '@2'
        Reject @($bad,$question) 'existing question'
    }
    $env:RESEARCH_STORE = Join-Path $work 'ordering.jsonl'
    $q = $question.Clone()
    $q.id = $qid; $q.utc = '2026-12-04T10:00:00Z'; $q.text = 'ordering'
    $answer = $status.Clone()
    $answer.id = '000000000001'; $answer.utc = '2026-12-04T11:00:00Z'
    $drop = $answer.Clone()
    $drop.id = '000000000002'; $drop.status = 'dropped'; $drop.utc = '2026-12-04T10:30:00Z'
    $fixture = @($q,$answer,$drop) | ForEach-Object { ConvertTo-Json $_ -Compress }
    [IO.File]::WriteAllLines($env:RESEARCH_STORE,[string[]]$fixture,$utf8)
    Check 'text shows the newest status when an older change was appended last' {
        $plain = Run-Child $finder @('-Query','ordering')
        Assert (($plain -split '\r?\n') -ccontains "  question $qid [answered]  ordering") 'incorrect question line'
    }
    Check 'JSON shows the newest status without rewriting the question' {
        $hit = Run-Child $finder @('-Query','ordering','-Json') | ConvertFrom-Json
        Assert ($hit.question.status -ceq 'answered') 'incorrect current status'
        Assert ([IO.File]::ReadAllLines($env:RESEARCH_STORE,$utf8)[0] -ceq $fixture[0]) 'question changed on disk'
    }
    Check 'a status word alone produces no hit' {
        Assert ((Run-Child $finder @('-Query','answered')) -ceq 'no prior research') 'matched a status'
    }
    Check 'later line wins an equal status timestamp' {
        $drop.id = '000000000003'; $drop.utc = $answer.utc
        [IO.File]::AppendAllText($env:RESEARCH_STORE,(ConvertTo-Json $drop -Compress) + [char]10,$utf8)
        $hit = Run-Child $finder @('-Query','ordering','-Json') | ConvertFrom-Json
        Assert ($hit.question.status -ceq 'dropped') 'incorrect tie break'
    }
    Check 'concurrent batches yield 40 intact, distinct records in batch order' {
        $env:RESEARCH_STORE = Join-Path $work 'parallel.jsonl'
        $jobs = @()
        try {
            foreach ($prefix in @('a','b')) {
                $rows = @(1..20 | ForEach-Object { $r = $question.Clone(); $r.text = "$prefix$_"; $r })
                $inputFile = Join-Path $work "$prefix.json"
                Save-Batch $rows $inputFile
                $start = [Diagnostics.ProcessStartInfo]::new($engine, ('-NoProfile -NonInteractive -File "{0}" -File "{1}"' -f $writer,$inputFile))
                $start.UseShellExecute = $false
                $start.CreateNoWindow = $true
                $start.RedirectStandardOutput = $true
                $jobs += [Diagnostics.Process]::Start($start)
            }
            foreach ($job in $jobs) {
                $ids = $job.StandardOutput.ReadToEnd().TrimEnd() -split '\r?\n'
                $job.WaitForExit()
                Assert ($job.ExitCode -eq 0 -and $ids.Count -eq 20) "writer exit $($job.ExitCode), IDs $($ids.Count)"
            }
            $stored = @([IO.File]::ReadAllLines($env:RESEARCH_STORE,$utf8) | ForEach-Object { ConvertFrom-Json $_ })
            Assert ($stored.Count -eq 40 -and @($stored.id | Sort-Object -Unique).Count -eq 40) 'lost or duplicate records'
            $expected = foreach ($prefix in @($stored[0].text[0],$stored[20].text[0])) { 1..20 | ForEach-Object { "$prefix$_" } }
            Assert (($stored.text -join ',') -ceq ($expected -join ',') -and $stored[0].text[0] -ne $stored[20].text[0]) 'interleaved or reordered batches'
        } finally { foreach ($job in $jobs) { $job.WaitForExit(); $job.Dispose() } }
    }
} finally {
    $env:RESEARCH_STORE = $oldStore
    [Console]::OutputEncoding = $oldEncoding
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($work)) -eq $tempRoot.TrimEnd('\') -and (Test-Path -LiteralPath $work)) {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
"$passed/$total"
if ($passed -ne $total) { exit 1 }
exit 0
