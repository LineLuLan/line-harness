# Intent: prove the offline gate and run isolation without a Docker daemon.
# Status: slice A. Next: Line's host oracle. Blocker: live Docker is host only.
# Confidence: real filesystem, tar and TCP probes, simulated Git, pnpm and Docker.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\skills\th-backend-verify\verify-backend.ps1') -Worktree $PSScriptRoot

$root = Join-Path $env:TEMP ('thv test ' + [guid]::NewGuid().ToString('N'))
$tree = "$root\work tree"
$script:DockerConfigPath = "$root\config.json"
$unicode = 'tests/renamed ' + [char]0x0E01 + '.tsx'
$normal = @('package.json','.node-version','src/a/b.ts',$unicode,'src/env.ts','docs/dotenv.md',
  '.env','.env.local','src/.env.test','.envrc-notes.md','node_modules/x','.git/config','src/deleted.ts')
$good = '{"results":{"loopback":"OPEN","internet":"DENIED","host":"DENIED","gateway":"DENIED","dns":"DENIED","files":"DENIED","env":"DENIED"}}'
$runnerId = 'a' * 64
$copyId = 'b' * 64
$script:passed = 0
$scenario = 'fixture'
$script:volumes = @{}
$script:containers = @{}

$script:manifest = $normal

function Assert-True($Condition, $Message) {
  if (!$Condition) { throw "[$scenario] $Message" }
}

function Reply([string]$Text = '', [int]$Code = 0) {
  [pscustomobject]@{Text=$Text; Code=$Code; Errors=''}
}

function Invoke-Git([string[]]$Arguments) {
  $script:gitCalls += ,$Arguments
  $files = @()
  if ($Arguments -contains '-co') { $files = $script:manifest }
  elseif ($scenario -eq 'unknown base') { return Reply '' 128 }
  elseif ($scenario -eq 'single') { $files = @($unicode) }
  elseif ($scenario -like 'large*') { $files = $script:large }
  elseif ($scenario -ne 'empty') {
    if ($Arguments -contains 'ls-files') { $files = @('src/env.ts','.env.local') }
    elseif ($Arguments -contains 'HEAD') { $files = @('src/a/b.ts','src/deleted.ts','docs/dotenv.md') }
    else { $files = @($unicode,'src/a/b.ts') }
  }
  if ($files.Count) { return Reply (($files -join [char]0) + [char]0) }
  Reply
}


$nativeHostPnpm = ${function:Invoke-HostPnpm}
function Invoke-HostPnpm($Directory,$NodeOptions,[string[]]$Arguments) {
  $script:hostCalls += ,$Arguments
  $script:hostOptions += $NodeOptions
  Assert-True ($Directory -eq $tree -and $Arguments[0] -eq 'exec' -and $Arguments[1] -in 'tsc','eslint') 'host scope'
  if ($Arguments[1] -eq 'tsc' -and $scenario -like 'precedence*') { return Reply 'static failure' 2 }
  if ($Arguments[1] -eq 'eslint' -and $scenario -eq 'large failure' -and $script:hostCalls.Count -eq 3) { return Reply 'lint failed' 1 }
  if ($Arguments[1] -eq 'tsc' -and $scenario -eq 'type error') {
    $script:config = $Arguments[-1]
    $json = [io.file]::ReadAllText($script:config) | ConvertFrom-Json
    $script:source = $json.files[0]
    Assert-True ($Arguments -contains '--project' -and $json.extends -eq "$tree\tsconfig.json" -and
      $script:config -like "$env:TEMP\*\tsconfig.thv.json" -and $script:source -like "$env:TEMP\*\*.ts" -and
      [io.file]::ReadAllText($script:source) -ceq 'const x: number = "a"') 'temporary type error project'
    return Reply ("undefined" + [char]10 + ((1..35) -join [char]10) + [char]10 + 'ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL wrapper') 2
  }
  Reply
}

# Only replace external destinations and the /work path. Use the actual
# control server, TCP client, file walk, JSON emitter and refusal decision.
function Test-LocalProbe($ScriptText) {
  $loop = [net.ipaddress]::Loopback
  $listener = [net.sockets.tcplistener]::new($loop,0)
  $closed = [net.sockets.socket]::new('InterNetwork','Stream','Tcp')
  try {
    $listener.Start()
    $closed.Bind([net.ipendpoint]::new($loop,0))
    $port = $closed.LocalEndPoint.Port
    $target = if ($scenario -eq 'real open') { $listener.LocalEndpoint.Port } else { $port }
    $local = $ScriptText.Replace("'1.1.1.1',443","'127.0.0.1',$target").Replace("'host.docker.internal',5433","'127.0.0.1',$port").Replace("'172.17.0.1',5433","'127.0.0.1',$port")
    Assert-True ($local -notmatch '1\.1\.1\.1|host\.docker\.internal|172\.17\.0\.1') 'external probe target'
    $local = $local.Replace("'/work'",("'" + $probeDir.Replace('\','/') + "'"))
    $setup = "process.env = {HOME:'/tmp'}; require('node:dns').promises.lookup = async () => { throw {code:'ENOTFOUND'} };"
    $reply = Invoke-NativeTool node.exe @('--eval',($setup + [char]10 + $local))
    $script:actualProbe = $reply.Text | ConvertFrom-Json
    return $reply
  } finally { $listener.Stop(); $closed.Dispose() }
}

function Invoke-Docker([string[]]$Arguments) {
  $script:calls += ,$Arguments
  $a = $Arguments
  if ($a[0] -eq '--context') { $a = $a[2..($a.Length-1)] }
  $last = $a[-1]
  $label = @($a | Where-Object { $_ -like 'thv.run=*' })
  $filter = @($a | Where-Object { $_ -like 'label=thv.run=*' })
  switch ($a[0]) {
    info { return Reply '3580420096' }
    context {
      if ($scenario -eq 'endpoint' -or ($scenario -eq 'pinned endpoint' -and $Arguments[0] -eq '--context')) { return Reply 'tcp://other' }
      return Reply 'npipe:////./pipe/dockerDesktopLinuxEngine'
    }
    volume {
      switch ($a[1]) {
        ls {
          foreach ($arg in $a) { if ($arg -like 'name=thv-*-work') { $script:workName = $arg.Substring(5) } }
          $rows = @($script:volumes.Keys)
          if ($filter.Count) { $rows = @($rows | Where-Object { "label=$($script:volumes[$_])" -eq $filter[0] }) }
          elseif ($scenario -eq 'collision' -and $script:workName) { $rows += $script:workName }
          return Reply ($rows -join [char]10)
        }
        create { $script:volumes[$last] = $label[0]; return Reply $last }
        inspect {
          $v = @{Driver='local';Options=$null;Labels=@{'line.owner'='th-backend-verify';'thv.run'=$script:volumes[$last].Substring(8)}}
          if ($last -eq 'thv-cache') {
            switch ($scenario) {
              'cache driver' { $v.Driver='other' }
              'cache options' { $v.Options=@{device='elsewhere'} }
              'cache owner' { $v.Labels['line.owner']='other' }
              'cache run' { $v.Labels['thv.run']='other' }
            }
          }
          return Reply ($v | ConvertTo-Json -Compress)
        }
        rm { if ($scenario -in 'cleanup','precedence cleanup','precedence refused') { return Reply '' 1 }; $script:volumes.Remove($last); return Reply }
      }
    }
    run {
      if ($scenario -eq 'missing image') { return Reply '' 125 }
      $name = $a[[array]::IndexOf($a,'--name')+1]
      if ($a -contains '--env-file') {
        $path = $a[[array]::IndexOf($a,'--env-file')+1]
        $script:envFiles[$path] = [io.file]::ReadAllText($path)
      }
      if ($a -contains 'bridge') {
        if ($scenario -eq 'interrupted') { $script:containers['interrupted'] = $label[0]; throw 'install interrupted' }
        return Reply
      }
      $id = if ($name -like '*-runner') { $runnerId } else { $copyId }
      $script:containers[$id] = $label[0]
      return Reply $id
    }
    cp {
      $script:archive = $a[1]
      $script:listFile = [io.path]::ChangeExtension($a[1],'list')
      $script:listed = [io.file]::ReadAllText($script:listFile).Split([char]0)
      if ($scenario -eq 'cold') {
        $out = "$root\unpacked"
        [void][io.directory]::CreateDirectory($out)
        $extract = Invoke-NativeTool (Get-TarPath) @('--force-local','-xf',$a[1],'-C',$out.Replace('\','/'))
        $script:roundtrip = $extract.Code -eq 0 -and [io.file]::Exists("$out\$unicode")
      }
      return Reply
    }
    inspect {
      if ($a -contains '{{.State.Running}}') {
        if ($scenario -like 'copy lost *') {
          Assert-True ($last -eq $copyId) 'inspect wrong copy container'
          $script:stateChecks++
          return Reply 'false'
        }
        Assert-True ($last -eq $runnerId) 'inspect wrong runner'
        $script:stateChecks++
        if ($scenario -eq 'inspect failure') { return Reply '' 1 }
        if ($scenario -in 'lost','probe lost') { return Reply 'false' }
        return Reply 'true'
      }
      $config = @{NetworkMode='none';PortBindings=@{}}
      $mounts = @(@{Type='volume';Name=$script:workName;Destination='/work'},@{Type='volume';Name='thv-cache';Destination='/cache'})
      switch ($scenario) {
        'network' { $config.NetworkMode='bridge' }
        'port' { $config.PortBindings=@{'80/tcp'=@()} }
        'bind' { $mounts[0].Type='bind' }
        'extra mount' { $mounts += $mounts[0] }
        'wrong volume' { $mounts[0].Name='wrong' }
      }
      return Reply (ConvertTo-Json -InputObject @($config,$mounts) -Depth 5 -Compress)
    }
    exec {
      if (($scenario -eq 'copy lost version' -and $a -contains '--version') -or
          ($scenario -eq 'copy lost extraction' -and $a -contains 'tar') -or
          ($scenario -eq 'copy lost sentinel' -and $last -like '*thv-sentinel*')) { return Reply '' 1 }
      if ($a -contains '--version') {
        if ($scenario -in 'version','ignored version') { return Reply 'v16' }
        return Reply 'v22.23.4'
      }
      if ($a -contains '--eval') {
        $script:probe = $last
        if ($scenario -like 'real *') { return Test-LocalProbe $last }
        if ($scenario -in 'failed probe','probe lost') { return Reply '' 1 }
        return Reply $probeOutput
      }
      if ($a -contains 'vitest') {
        $script:vitestCount++
        if ($scenario -in 'no file message','unreadable report','bad report message' -or
            ($scenario -eq 'large' -and $script:vitestCount -ne 2)) { return Reply 'No test files found, exiting with code 0' }
        if ($scenario -eq 'one line report') { return Reply 'JSON report written to /tmp/thv-vitest.json' }
        if ($scenario -eq 'ordered output') {
          $sh = Join-Path (Split-Path -Parent (Get-TarPath)) 'sh.exe'
          $prefix = $a[3..5]
          Assert-True ($a[2] -eq 'sh' -and $a[3] -eq '-c' -and $a[6] -eq 'corepack') 'missing source merge'
          $emit = 'i=1; while [ $i -le 20 ]; do echo out-$i; echo err-$i >&2; i=$((i+1)); done; exit 1'
          return Invoke-NativeTool $sh ($prefix + @('/usr/bin/sh','-c',$emit))
        }
        if ($scenario -eq 'oom') {
          $oom = Reply '' 134
          $oom.Errors = 'JavaScript heap out of memory'
          return $oom
        }
        if ($scenario -in 'lost','inspect failure','vitest failure' -or ($scenario -eq 'large failure' -and $script:vitestCount -eq 2)) {
          return Reply 'failed test' 1
        }
        return Reply 'one suite reports 0 tests'
      }
      if ($a -contains 'test') {
        Assert-True ("$a" -like '*test ! -e /tmp/thv-vitest.json') 'missing report test'
        if ($scenario -eq 'unreadable report') { return Reply '' 1 }
        return Reply
      }
      if ($a -contains 'cat') {
        if ($scenario -in 'no file message','unreadable report' -or ($scenario -eq 'large' -and $script:vitestCount -ne 2)) { return Reply '' 1 }
        if ($scenario -eq 'one line report') { return Reply '{"numTotalTests":7}' }
        if ($scenario -in 'bad report message','precedence report') { return Reply '{' }
        if ($scenario -eq 'no count') { return Reply '{}' }
        if ($scenario -eq 'missing report') { return Reply '' 1 }
        if ($scenario -eq 'malformed report') { return Reply '{' }
        if ($scenario -eq 'wrong count') { return Reply '{"numTotalTests":"0"}' }
        if ($scenario -eq 'ten tests' -or ($scenario -eq 'large' -and $script:vitestCount -eq 2)) { return Reply '{"numTotalTests":10}' }
        return Reply '{"numTotalTests":0}'
      }
      return Reply
    }
    ps { return Reply (@($script:containers.Keys | Where-Object { "label=$($script:containers[$_])" -eq $filter[0] }) -join [char]10) }
    rm { $script:containers.Remove($last); return Reply }
  }
  throw "unhandled Docker command $a"
}

function Test-Run($scenario, $Expected, $probeOutput = $good, $Scripts = '{}') {
  $script:calls = @()
  $script:gitCalls = @()
  $script:hostCalls = @()
  $script:hostOptions = @()
  $script:vitestCount = 0
  $script:stateChecks = 0
  $script:envFiles = @{}
  $script:archive = $null
  $script:roundtrip = $false
  $script:workName = ''
  [io.file]::WriteAllText("$tree\package.json",'{"packageManager":"pnpm@10.28.2","scripts":'+$Scripts+'}')
  if ($scenario -eq 'workspaces') {
    [io.file]::WriteAllText("$tree\package.json",'{"packageManager":"pnpm@10.28.2","workspaces":[]}')
  }
  if ($scenario -eq 'package builds') {
    [io.file]::WriteAllText("$tree\package.json",'{"packageManager":"pnpm@10.28.2","pnpm":{"dangerouslyAllowAllBuilds":true}}')
  }
  if ($scenario -eq 'type error' -or $scenario -like 'local temp*') {
    $watch = [io.filesystemwatcher]::new($tree)
    $watch.IncludeSubdirectories = $true
    $watch.EnableRaisingEvents = $true
    $events = @(foreach ($eventName in 'Created','Changed','Deleted','Renamed') {
      Register-ObjectEvent $watch $eventName -SourceIdentifier "thv.$eventName"
      "thv.$eventName"
    })
  }
  $flags = @{InjectSentinel=($scenario -in 'sentinel','copy lost sentinel');InjectTypeError=($scenario -eq 'type error' -or $scenario -like 'local temp*')}
  try {
    $result = @(Invoke-BackendVerification -Worktree $tree -Base $script:Base @flags 6>&1)
    if ($scenario -eq 'type error' -or $scenario -like 'local temp*') {
      foreach ($job in $events) { Assert-True (!@(Get-Event -SourceIdentifier $job -ErrorAction SilentlyContinue).Count) 'worktree write' }
    }
  } finally {
    if ($scenario -eq 'type error' -or $scenario -like 'local temp*') {
      foreach ($job in $events) { Unregister-Event -SourceIdentifier $job }
      $watch.Dispose()
    }
  }
  $script:log = $result -join [char]10
  Assert-True ($result[-1] -eq $Expected) "expected $Expected, got $script:log"
  Assert-True ($script:log -match 'cleanup: left \d+') 'missing cleanup'
  if ($Expected -eq 3) { Assert-True ($script:log -match 'REFUSED: ') 'missing refusal' }
  $script:checks = @($script:calls | Where-Object { $_ -contains 'pnpm' -and $_ -contains 'exec' })
  if ($Expected -eq 3 -or $scenario -in 'unknown base','missing image','version','interrupted','ignored version') { Assert-True (!$script:checks.Count) 'gate leaked checks' }
  # Review 3 (2026-12-24): failure tails keep the tool's real last 30 lines, pnpm lines included.
  if ($scenario -in 'DOCKER_HOST','DOCKER_CONTEXT','DOCKER_CONFIG','endpoint','pinned endpoint','proxies','sentinel','unknown base','package builds','workspace builds','npmrc builds') {
    Assert-True (!$script:hostCalls.Count -and !@($script:calls | Where-Object { $_ -contains 'bridge' -and $scenario -ne 'sentinel' }).Count) 'host or install before preflight'
  }
  foreach ($g in $script:gitCalls) {
    Assert-True (($g[0..2] -join ' ') -eq '--no-optional-locks -c core.quotepath=off' -and $g -contains '-z') "git $g"
  }
  foreach ($a in $script:calls) {
    if ($a[0] -eq 'context') { Assert-True ($a[1] -eq 'inspect') 'unpinned call'; continue }
    Assert-True ($a[0] -eq '--context' -and $a[1] -eq 'desktop-linux') "context $a"
    Assert-True ("$a" -notmatch 'THV_FAKE_SECRET|xyz|type=bind') 'unsafe arguments'
    if ($a[2] -eq 'run' -or $a[3] -eq 'create') {
      Assert-True ($a -contains 'line.lifetime=once' -and $a -contains 'line.owner=th-backend-verify' -and "$a" -match 'thv.run=') "labels $a"
    }
    if ($a[2] -eq 'run') {
      $index = [array]::IndexOf($a,'node:22.23.4-bookworm-slim')
      Assert-True ($index -gt 0 -and $a -contains '--pull=never') 'image or pull'
      Assert-True (@($a -eq '--mount').Count -eq 2 -and $a -contains "type=volume,source=$script:workName,target=/work" -and
        $a -contains 'type=volume,source=thv-cache,target=/cache') 'mounts'
      Assert-True ($a -contains ('thv.run=' + $script:workName.Substring(4,$script:workName.Length-9))) 'run id'
      if ($a -contains 'bridge') {
        $command = 'corepack prepare pnpm@10.28.2 && corepack pnpm install --frozen-lockfile --ignore-pnpmfile'
        Assert-True ($a.Length -eq $index+4 -and $a[$index+1] -ceq 'sh' -and $a[$index+2] -ceq '-ec' -and $a[-1] -ceq $command) 'bridge command'
        Assert-True ("$a" -notmatch 'vitest|tsc|eslint|--eval|node -e') 'check on bridge'
      } else { Assert-True ($a -contains 'none') 'network' }
    } elseif ($a[2] -eq 'exec') {
      $index = 3
      Assert-True ($a[$index] -in $runnerId,$copyId) 'unexpected exec flags or ID'
    } else { $index = $a.Length }
    Assert-True (!( $a[0..($index-1)] -match '^(-p|--publish|-e|--env|-v|--volume)(=|$)' )) "unsafe option $a"
  }
  foreach ($path in $script:envFiles.Keys) {
    Assert-True ($script:envFiles[$path] -notmatch 'THV_FAKE_SECRET|xyz' -and ![io.file]::Exists($path)) 'env leak'
  }
  if ($script:archive) { Assert-True (![io.file]::Exists($script:archive) -and ![io.file]::Exists($script:listFile)) 'archive leak' }
  if ($scenario -in 'cleanup','precedence cleanup','precedence refused') {
    Assert-True ($script:log.Contains('cleanup: left 1')) 'cleanup failure count'
  } else { Assert-True ($script:log.Contains('cleanup: left 0')) $script:log }
  $script:passed++
}

$overrides = 'DOCKER_HOST','DOCKER_CONTEXT','DOCKER_CONFIG'
$junction = "$tree\link"
try {
  foreach ($key in $overrides) { [Environment]::SetEnvironmentVariable($key,$null,'Process') }
  $env:THV_FAKE_SECRET = 'xyz'
  $probeDir = "$root\probe"
  [void][io.directory]::CreateDirectory($probeDir)
  foreach ($dir in 'src\a','tests','docs','node_modules','.github\workflows') { [void][io.directory]::CreateDirectory("$tree\$dir") }
  foreach ($file in $normal[2..10]) { [io.file]::WriteAllText("$tree\$file",'fixture') }
  [io.file]::WriteAllText("$tree\.node-version","22.23.4")
  [io.file]::WriteAllText("$tree\tsconfig.json",'{"include":["src/**/*"]}')
  Test-Run 'no file message' 0
  Assert-True ($script:log.Contains('STEP vitest: PASS (0 related tests)')) 'Vitest 2.1.9 no-file result'
  Test-Run 'one line report' 0
  Assert-True ($script:log.Contains('STEP vitest: PASS') -and !$script:log.Contains('0 related tests')) 'one-line report'
  foreach ($case in 'bad report message','unreadable report') {
    Test-Run $case 4
    Assert-True ($script:log.Contains('STEP vitest: NOT VERIFIED (invalid report)')) $script:log
  }
  Write-Output 'PASS Vitest no-file message, one-line JSON and invalid report cases'
  Test-Run 'real closed' 0
  Assert-True ($script:actualProbe.results.loopback -ceq 'OPEN' -and $script:actualProbe.results.internet -ceq 'DENIED') 'real closed TCP'
  Test-Run 'real open' 3
  Assert-True ($script:actualProbe.results.internet -ceq 'OPEN') 'real open TCP'
  [io.file]::WriteAllText("$probeDir\.env.thv-sentinel",'fixture')
  Test-Run 'real sentinel' 3
  Assert-True ($script:actualProbe.results.files -ceq 'OPEN') 'real sentinel'
  Write-Output 'PASS real probe (control OPEN, closed DENIED, listening target OPEN refused, sentinel refused)'
  $script:volumes.Clear()
  Test-Run cold 0
  Assert-True $script:roundtrip 'Unicode tar round trip'
  Assert-True ($script:gitCalls.Count -eq 4 -and $script:gitCalls[1] -contains 'origin/staging...HEAD' -and
    $script:gitCalls[2] -contains 'HEAD' -and $script:gitCalls[3] -contains '--others') 'Git selection'
  Assert-True (($script:listed -join '|') -ceq (($normal[0..5] -join '|')+'|')) 'copy filter or deleted file'
  Assert-True ($script:checks.Count -eq 1 -and $script:hostCalls.Count -eq 2 -and $script:log.Contains('STEP vitest: PASS (0 related tests)')) $script:log
  Assert-True ("$($script:hostCalls[0])" -ceq 'exec tsc --noEmit' -and $script:hostCalls[1][1] -eq 'eslint' -and
    $script:hostCalls[1] -contains $unicode -and !@($script:hostOptions -ne '--max-old-space-size=6144').Count -and $script:log -match 'fallback') 'host static checks'
  Assert-True ($script:envFiles.Count -eq 2) 'separate env files'
  foreach ($path in $script:envFiles.Keys) {
    $expectedEnv = @('CI=true','HOME=/tmp','COREPACK_HOME=/cache/corepack','npm_config_store_dir=/cache/pnpm-store')
    if ($path -like '*-runner.env') { $expectedEnv += 'NODE_ENV=test','COREPACK_ENABLE_NETWORK=0','NODE_OPTIONS=--max-old-space-size=2560' }
    else { $expectedEnv += 'COREPACK_ENABLE_DOWNLOAD_PROMPT=0' }
    $actualEnv = $script:envFiles[$path].TrimEnd() -split '\r?\n'
    Assert-True (!@(Compare-Object $expectedEnv $actualEnv -CaseSensitive).Count) 'incorrect env file'
  }
  $runs = @($script:calls | Where-Object { $_ -contains 'run' })
  $runner = @($runs | Where-Object { "$_" -like '*-runner *' })
  Assert-True ($runner.Count -eq 1 -and "$($runner[0])" -match '--network none' -and "$($runner[0])" -like '*sleep infinity') 'runner'
  $execs = @($script:calls | Where-Object { $_[2] -eq 'exec' -and $_[3] -eq $runnerId })
  Assert-True ($execs.Count -ge 3 -and $execs[0] -contains '--eval') 'probe first'
  foreach ($c in $script:checks) {
    Assert-True ($c[3] -eq $runnerId) 'wrong runner'
    Assert-True ($c -ccontains $unicode -and $c -contains 'src/a/b.ts' -and $c -contains 'src/env.ts' -and $c -notcontains 'src/deleted.ts') 'changed intersection'
  }
  Assert-True ("$($script:checks[0])" -like '*vitest related --run --project unit --passWithNoTests *') 'vitest scope'
  Assert-True ($script:checks[0] -contains '--reporter=default' -and $script:checks[0] -contains '--reporter=json' -and
    $script:checks[0] -contains '--outputFile.json=/tmp/thv-vitest.json' -and @($runs | Where-Object { $_ -contains 'bridge' }).Count -eq 1) 'reporters or install'
  Assert-True ($script:volumes['thv-cache'] -eq 'thv.run=cache') 'cache lifetime'
  $first = $script:workName
  $script:volumes[$first] = 'thv.run=' + $first.Substring(4,$first.Length-9)
  $script:containers['other'] = $script:volumes[$first]
  [io.file]::WriteAllText("$tree\.github\workflows\ci.yml","NODE_OPTIONS: '--max-old-space-size=1920' # --max-old-space-size=4096")
  Test-Run warm 0
  Assert-True ($script:log.Contains('.github/workflows/ci.yml') -and !@($script:hostOptions -ne '--max-old-space-size=1920').Count -and
    @($script:envFiles.Values -match 'NODE_OPTIONS=--max-old-space-size=1920').Count -eq 1) 'CI heap'
  Assert-True ($first -ne $script:workName -and $script:volumes.ContainsKey($first) -and $script:containers.ContainsKey('other')) 'other run lost'
  Assert-True (!@($script:calls | Where-Object { $_ -contains 'create' -and $_ -contains 'thv-cache' }).Count) 'recreated cache'
  [io.directory]::Move("$tree\node_modules","$root\modules")
  Test-Run 'missing modules' 0
  foreach ($tool in 'tsc','eslint') {
    Assert-True (!$script:hostCalls.Count -and $script:log.Contains("STEP $tool" + ': SKIP (no host node_modules; run pnpm install in the worktree)')) 'missing modules'
  }
  [io.directory]::Move("$root\modules","$tree\node_modules")
  Test-Run 'single' 0
  Assert-True ($script:checks[0][-1] -ceq $unicode -and $script:hostCalls[1][-1] -ceq $unicode) 'single Unicode candidate'
  Test-Run 'probe lost' 4
  Assert-True ($script:log.Contains('STEP vitest: NOT VERIFIED (runner lost)') -and !$script:checks.Count) 'lost before probe'
  foreach ($case in 'lost','inspect failure','oom','missing report','malformed report','wrong count','no count') {
    Test-Run $case 4
    $reason = switch ($case) { 'oom' { 'OOM' } 'lost' { 'runner lost' } 'inspect failure' { 'runner lost' } default { 'invalid report' } }
    Assert-True ($script:log.Contains("STEP vitest: NOT VERIFIED ($reason)") -and $script:hostCalls.Count -eq 2) $script:log
    if ($case -in 'lost','inspect failure','oom','missing report') { Assert-True ($script:stateChecks -eq 1) 'state not checked' }
  }
  Test-Run 'vitest failure' 1
  Assert-True ($script:stateChecks -eq 1 -and $script:log.Contains('STEP vitest: FAIL')) 'live runner failure'
  Test-Run 'ten tests' 0
  Assert-True (!$script:log.Contains('0 related tests')) 'misreported test count'
  $script:manifest = @($normal | Where-Object { $_ -ne '.node-version' })
  Test-Run 'ignored version' 4
  $script:manifest = $normal
  Test-Run empty 0
  Assert-True (!$script:checks.Count -and $script:hostCalls.Count -eq 1 -and $script:hostCalls[0] -contains 'tsc' -and ([regex]::Matches($script:log,'SKIP \(no changed ts\)')).Count -eq 2) 'empty selection'
  foreach ($key in $overrides) {
    [Environment]::SetEnvironmentVariable($key,'fixture','Process')
    Test-Run $key 3
    Assert-True (!$script:calls.Count) 'Docker before preflight'
    [Environment]::SetEnvironmentVariable($key,$null,'Process')
  }
  [io.file]::WriteAllText($script:DockerConfigPath,'{"proxies":{"default":"unexpected-value"}}')
  Test-Run proxies 3
  Assert-True (!$script:log.Contains('unexpected-value')) 'config leaked'
  [io.file]::WriteAllText($script:DockerConfigPath,'{"auths":{}}')
  foreach ($case in 'endpoint','pinned endpoint','cache driver','cache owner','cache options','cache run','collision','bind','port','extra mount','network','wrong volume','failed probe') {
    Test-Run $case 3
  }
  foreach ($key in 'preinstall','install','postinstall','preprepare','prepare','postprepare','pnpm:devPreinstall') {
    Test-Run $key 3 $good ('{"'+$key+'":""}')
    Assert-True (!@($script:calls | Where-Object { $_ -contains 'bridge' }).Count) 'started install'
  }
  [io.file]::WriteAllText("$tree\pnpm-workspace.yaml",'minimumReleaseAge: 10080')
  Test-Run 'settings only' 0
  Test-Run 'workspaces' 3
  Assert-True ($script:log.Contains('REFUSED: pnpm workspace with child packages') -and !$script:hostCalls.Count -and
    !@($script:calls | Where-Object { $_ -contains 'bridge' }).Count) 'package.json workspace gate'
  [io.file]::WriteAllLines("$tree\pnpm-workspace.yaml",@('catalog:','  packages: 1.0.0'))
  # Fail closed (Line, 2026-12-24): any packages key refuses, nested ones included.
  Test-Run 'nested setting' 3
  [io.file]::WriteAllLines("$tree\pnpm-workspace.yaml",@('{minimumReleaseAge: 10080, # settings',' packages: [apps/*]}'))
  Test-Run 'flow mapping with comment' 3
  [io.file]::WriteAllLines("$tree\pnpm-workspace.yaml",@('minimumReleaseAge: 10080'))
  Test-Run 'settings only' 0
  foreach ($yaml in @(
    "minimumReleaseAge: 10080`npackages:`n  - packages/*",
    "# settings`n  minimumReleaseAge: 10080`n  packages: [apps/*]",
    '{"minimumReleaseAge":10080, "packages":["apps/*"]}'
  )) {
    [io.file]::WriteAllText("$tree\pnpm-workspace.yaml",$yaml)
    Test-Run 'packages' 3
    Assert-True ($script:log.Contains('REFUSED: pnpm workspace with child packages') -and !$script:hostCalls.Count -and
      !@($script:calls | Where-Object { $_ -contains 'bridge' }).Count) 'workspace YAML gate'
  }
  [io.file]::WriteAllText("$tree\pnpm-workspace.yaml",'minimumReleaseAge: 10080')
  Test-Run 'package builds' 3
  [io.file]::WriteAllText("$tree\pnpm-workspace.yaml",'dangerouslyAllowAllBuilds: true # enabled')
  Test-Run 'workspace builds' 3
  [io.file]::WriteAllText("$tree\pnpm-workspace.yaml",'dangerouslyAllowAllBuilds: false')
  [io.file]::WriteAllText("$tree\.npmrc",'dangerously-allow-all-builds = true')
  Test-Run 'npmrc builds' 3
  [io.file]::WriteAllText("$tree\.npmrc",'# dangerously-allow-all-builds=true')
  foreach ($case in 'unknown base','missing image','version','interrupted') { Test-Run $case 4 }
  Assert-True ($script:hostCalls.Count -eq 2 -and $script:log.Contains('STEP tsc: PASS') -and $script:log.Contains('STEP eslint: PASS')) 'Docker failure hid host results'
  Assert-True (!$script:containers.ContainsKey('interrupted') -and !$script:volumes.ContainsKey($script:workName)) 'interrupted cleanup'
  $bad = @{
    missing=$good.Replace(',"env":"DENIED"','')
    duplicate=$good.Replace('"env":','"env":"DENIED","env":')
    unknown=$good.Replace('"dns":','"other":')
    malformed='{'
    extra=($good+[char]10+$good)
    control=$good.Replace('OPEN','DENIED')
    error=$good.Replace('DENIED','ERROR')
    open=$good.Replace('DENIED','OPEN')
    sentinel=$good.Replace('"files":"DENIED"','"files":"OPEN"')
  }
  foreach ($case in $bad.Keys) {
    Test-Run $case 3 $bad[$case]
    if ($case -eq 'sentinel') { Assert-True (@($script:calls | Where-Object { "$_" -like '*/work/.env.thv-sentinel*' }).Count -eq 1) 'sentinel' }
  }
  foreach ($case in 'copy lost version','copy lost extraction','copy lost sentinel') {
    Test-Run $case 4
    Assert-True ($script:stateChecks -eq 1 -and $script:log.Contains('STEP copy: NOT VERIFIED (container lost)') -and
      !@($script:calls | Where-Object { $_ -contains 'bridge' }).Count) 'copy failure not checked'
  }
  $savedTemp = $env:TEMP
  $aliasDir = "$root\alias"
  try {
    [void](New-Item -ItemType Junction -Path $aliasDir -Target $tree)
    foreach ($dir in $tree,"$tree\tests\..\src","$aliasDir\src") {
      $env:TEMP = $dir
      Test-Run 'local temp' 3
      Assert-True ($script:log.Contains('REFUSED: TEMP') -and !$script:hostCalls.Count -and !$script:archive) 'temp gate'
    }
  } finally {
    $env:TEMP = $savedTemp
    if ([io.directory]::Exists($aliasDir)) { [io.directory]::Delete($aliasDir) }
  }
  Test-Run 'precedence report' 4
  Assert-True ($script:log.Contains('STEP tsc: FAIL') -and $script:log.Contains('NOT VERIFIED (invalid report)')) '4 over 1'
  Test-Run 'precedence cleanup' 4
  Assert-True ($script:log.Contains('STEP tsc: FAIL')) 'cleanup over 1'
  Test-Run 'precedence refused' 3 ($good.Replace('OPEN','DENIED'))
  Assert-True ($script:log.Contains('STEP tsc: FAIL')) '3 over 4 and 1'
  Write-Output 'PASS workspace refusal, copy loss, resolved TEMP and exit precedence'

  # Emit to separate handles. An ordering bug cannot pass by joining two prebuilt strings.
  $expectedTail = @(foreach ($i in 6..20) { "out-$i"; "err-$i" }) -join [char]10
  $fixture = @('@echo off','if not "%~2"=="tsc" exit /b 91','if not "%~3"=="src/a & b.ts" exit /b 92')
  $fixture += @(foreach ($i in 1..20) { "echo out-$i"; "1>&2 echo err-$i" })
  [io.file]::WriteAllLines("$root\pnpm.cmd",($fixture + 'exit /b 1'))
  $savedPath = $env:PATH
  try {
    $env:PATH = $root
    $merged = & $nativeHostPnpm $tree '--max-old-space-size=6144' @('exec','tsc','src/a & b.ts')
  } finally { $env:PATH = $savedPath }
  $hostTail = @(Write-CheckFailure tsc $merged 6>&1)
  Assert-True ($merged.Code -eq 1 -and $hostTail.Count -eq 31 -and ($hostTail[1..30] -join [char]10) -ceq $expectedTail) 'host emission order'
  Test-Run 'ordered output' 1
  Assert-True ($script:log.Contains($expectedTail) -and !$script:log.Contains('err-5')) 'runner emission order'
  Write-Output 'PASS last 30 interleaved lines from host and runner shells'
  Test-Run 'type error' 1
  $tail = @($script:log.Split([char]10) -match '^\d+$')
  # Unfiltered tail (review 3): the pnpm wrapper line is the 30th line, so numbers 7..35 precede it.
  Assert-True ($script:log.Contains('STEP tsc: FAIL') -and $script:log.Contains('ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL wrapper') -and
    ($tail[0..28] -join ',') -eq (7..35 -join ',') -and $tail[-1] -eq '1') 'last 30 lines and exit code'
  Assert-True (![io.file]::Exists($script:source) -and ![io.file]::Exists($script:config)) 'type injection cleanup'
  Test-Run cleanup 4
  Assert-True ($script:log.Contains('cleanup: left 1')) 'cleanup count'

  [void](New-Item -ItemType Junction -Path $junction -Target "$tree\src")
  $script:manifest = $normal + 'link/a/b.ts'
  Test-Run junction 3
  $script:manifest = $normal + 'link'
  Test-Run 'junction leaf' 3
  $script:manifest = $normal + 'src/a'
  Test-Run 'directory leaf' 3
  $script:manifest = $normal + 'src/env.ts/child'
  Test-Run 'file ancestor' 3
  $script:large = @(foreach ($i in 1..5000) {
    $name = "src/long-manifest-path-$i.ts"
    [io.file]::WriteAllText("$tree\$name",'')
    $name
  })
  $script:manifest = $normal + $script:large
  Test-Run large 0
  Assert-True ($script:listed.Length -eq 5007 -and $script:listed[-2] -eq 'src/long-manifest-path-5000.ts') 'manifest truncated'
  foreach ($tool in 'vitest','eslint') {
    $batches = @($script:checks + $script:hostCalls | Where-Object { $_ -contains $tool })
    Assert-True ($batches.Count -gt 1) "unbatched $tool"
    $all = @(foreach ($batch in $batches) {
      $paths = @($batch -like 'src/*')
      Assert-True (($paths -join ' ').Length -lt 24000) "$tool too long"
      $paths
    })
    Assert-True (($all -join '|') -ceq ($script:large -join '|')) "$tool lost or repeated paths"
    Assert-True (([regex]::Matches($script:log,"STEP $tool")).Count -eq 1 -and !$script:log.Contains('0 related tests')) 'batch result'
    Write-Output "PASS $tool 5000 candidates in $($batches.Count) batches"
  }
  Test-Run 'large failure' 1
  Assert-True ($script:log.Contains('STEP vitest: FAIL') -and $script:log.Contains('STEP eslint: FAIL')) 'batch failure'
  Write-Output "PASS $script:passed scenarios (Docker, pnpm and Git stubbed)"
} finally {
  if ([io.directory]::Exists($junction)) { [io.directory]::Delete($junction) }
  if ([io.directory]::Exists($root) -and [io.path]::GetDirectoryName($root) -eq [io.path]::GetFullPath($env:TEMP).TrimEnd('\')) {
    [io.directory]::Delete($root,$true)
  }
}
