# Intent: isolate Line's Vitest run and keep memory-heavy static checks on the host.
# Status: slice A. Next: host oracle before use. Blocker: no live-mode peers.
# Confidence: offline fixture coverage. Docker Desktop needs host validation.
[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)][string]$Worktree,
  [string]$Base = 'origin/staging',
  [switch]$InjectSentinel,
  [switch]$InjectTypeError
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:DockerConfigPath = Join-Path $HOME '.docker\config.json'
$script:Utf8 = New-Object Text.UTF8Encoding($false,$true)
$script:Image = 'node:22.23.4-bookworm-slim'
$script:Context = @('--context','desktop-linux')
# Windows bsdtar decodes -T with the system code page. Git for Windows
# ships GNU tar, which accepts the same UTF-8 bytes as Git's -z output.
function Get-TarPath {
  $gitDir = Split-Path -Parent (Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
  $exe = [io.path]::GetFullPath((Join-Path $gitDir '..\usr\bin\tar.exe'))
  if (![io.file]::Exists($exe)) { throw 'Git for Windows GNU tar missing' }
  $exe
}

# Keep NULs and UTF-8 intact. Drain both pipes, so stderr cannot block a
# large Git manifest, contaminate JSON or trigger PS 5.1 native errors.
function Invoke-NativeTool([string]$File, [string[]]$Arguments, [string]$Directory, [string]$NodeOptions, [switch]$MergeOutput) {
  $quoted = foreach ($arg in $Arguments) {
    '"' + ($arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
  }
  $p = New-Object Diagnostics.Process
  try {
    $p.StartInfo.FileName = $File
    $p.StartInfo.Arguments = $quoted -join ' '
    $p.StartInfo.UseShellExecute = $false
    $p.StartInfo.CreateNoWindow = $true
    if ($Directory) { $p.StartInfo.WorkingDirectory = $Directory }
    if ($NodeOptions) { $p.StartInfo.EnvironmentVariables['NODE_OPTIONS'] = $NodeOptions }
    if ($MergeOutput) {
      # Expand the quoted command once, so percent signs in paths stay literal.
      $p.StartInfo.EnvironmentVariables['THV_COMMAND'] = '"' + $File + '" ' + $p.StartInfo.Arguments
      $p.StartInfo.FileName = $env:ComSpec
      $p.StartInfo.Arguments = '/d /v:off /s /c "%THV_COMMAND% 2>&1"'
    }
    $p.StartInfo.RedirectStandardOutput = $true
    $p.StartInfo.RedirectStandardError = $true
    $p.StartInfo.StandardOutputEncoding = $script:Utf8
    $p.StartInfo.StandardErrorEncoding = [Text.Encoding]::UTF8
    [void]$p.Start()
    $stdout = $p.StandardOutput.ReadToEndAsync()
    $stderr = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    [pscustomobject]@{Code=$p.ExitCode; Text=$stdout.Result; Errors=$stderr.Result}
  } finally { $p.Dispose() }
}

function Invoke-Git([string[]]$Arguments) { Invoke-NativeTool git.exe $Arguments }
function Invoke-Docker([string[]]$Arguments) { Invoke-NativeTool docker.exe $Arguments }

function Stop-Policy([string]$Reason) { throw "REFUSED: $Reason" }

function Invoke-Pinned([string[]]$Arguments) {
  $r = Invoke-Docker ($script:Context + $Arguments)
  if ($r.Code -ne 0) { throw "docker $($Arguments[0]) failed ($($r.Code))" }
  $r.Text.TrimEnd([char[]]"`r`n")
}

function Assert-DockerHost {
  foreach ($key in 'DOCKER_HOST','DOCKER_CONTEXT','DOCKER_CONFIG') {
    if (Test-Path -LiteralPath "Env:$key") { Stop-Policy "$key is set" }
  }
  if (Test-Path -LiteralPath $script:DockerConfigPath) {
    try { $config = [io.file]::ReadAllText($script:DockerConfigPath) | ConvertFrom-Json }
    catch { Stop-Policy 'cannot validate Docker config' }
    if (!$config -or $config.PSObject.Properties['proxies']) { Stop-Policy 'invalid Docker config or proxies present' }
  }
  $inspect = @('context','inspect','--format','{{.Endpoints.docker.Host}}')
  $current = Invoke-Docker $inspect
  if ($current.Code) { throw 'docker context inspect failed' }
  $expected = 'npipe:////./pipe/dockerDesktopLinuxEngine'
  if ($current.Text.TrimEnd() -cne $expected -or (Invoke-Pinned $inspect) -cne $expected) {
    Stop-Policy 'unexpected Docker endpoint'
  }
}

function Get-GitFiles([string]$Root, [string[]]$Arguments) {
  $r = Invoke-Git (@('--no-optional-locks','-c','core.quotepath=off','-C',$Root) + $Arguments)
  if ($r.Code) { throw "git $($Arguments[0]) failed ($($r.Code)). Check Worktree and Base." }
  $r.Text.Split(@([char]0),[StringSplitOptions]::RemoveEmptyEntries)
}

function Get-ValidatedFiles([string]$Root,[string[]]$Names) {
  $dirs = @{}
  $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
  foreach ($name in $Names) {
    if ($name -match '(^|/)(\.env|(?:node_modules|\.git)(?:/|$))' -or !$seen.Add($name)) { continue }
    if ($name -match '[:\\]|(^|/)(\.{1,2}|)(/|$)') { Stop-Policy 'invalid Git path' }
    $path = $Root
    $parts = $name.Split('/')
    for ($i = 0; $i -lt $parts.Length; $i++) {
      $path = [io.path]::Combine($path,$parts[$i])
      $leaf = $i -eq $parts.Length-1
      if (!$leaf -and $dirs.ContainsKey($path)) { continue }
      try { $attr = [io.file]::GetAttributes($path) }
      catch [io.filenotfoundexception] { break }
      catch [io.directorynotfoundexception] { break }
      if ($attr -band [io.fileattributes]::ReparsePoint) { Stop-Policy "reparse point in $name" }
      if ($leaf) {
        if ($attr -band ([io.fileattributes]::Directory -bor [io.fileattributes]::Device)) { Stop-Policy "non-file $name" }
        $name
      } else {
        if (!($attr -band [io.fileattributes]::Directory)) { Stop-Policy "non-directory in $name" }
        $dirs[$path] = $true
      }
    }
  }
}

function Get-CheckFiles($Root, $Base, [string[]]$Files) {
  $diff = @('diff','--name-only','--diff-filter=d','-z','--end-of-options')
  $changed = @(Get-GitFiles $Root ($diff + @("$Base...HEAD",'--')))
  $changed += @(Get-GitFiles $Root ($diff + @('HEAD','--')))
  $changed += @(Get-GitFiles $Root @('ls-files','--others','--exclude-standard','-z'))
  $set = [Collections.Generic.HashSet[string]]::new($Files,[StringComparer]::Ordinal)
  foreach ($name in $changed) {
    if ($name -cmatch '^(src|tests)/.+\.tsx?$' -and $set.Remove($name)) { $name }
  }
}

function Get-PnpmVersion($Root) {
  try { $pkg = [io.file]::ReadAllText("$Root\package.json") | ConvertFrom-Json }
  catch { throw 'cannot read package.json' }
  if ($pkg.PSObject.Properties['workspaces']) { Stop-Policy 'pnpm workspace with child packages' }
  if ($pkg.PSObject.Properties['scripts'] -and $pkg.scripts) {
    foreach ($key in 'preinstall','install','postinstall','preprepare','prepare','postprepare','pnpm:devPreinstall') {
      if ($pkg.scripts.PSObject.Properties[$key]) { Stop-Policy "root lifecycle script $key" }
    }
  }
  if ($pkg.PSObject.Properties['pnpm'] -and $pkg.pnpm -and
      $pkg.pnpm.PSObject.Properties['dangerouslyAllowAllBuilds'] -and $pkg.pnpm.dangerouslyAllowAllBuilds -eq $true) {
    Stop-Policy 'all dependency builds enabled in package.json'
  }
  foreach ($file in @(Get-ValidatedFiles $Root @('pnpm-workspace.yaml','.npmrc'))) {
    # Check workspace scope and build policy without logging configuration lines.
    $content = [io.file]::ReadAllText("$Root\$file")
    if ($file -eq 'pnpm-workspace.yaml') {
      # Fail closed (Line, 2026-12-24, after review 3): any `packages` key at any depth or in
      # any YAML form refuses; a nested catalog entry named packages is refused too.
      if ($content -match '["'']?\bpackages\b["'']?\s*:') {
        Stop-Policy 'pnpm workspace with child packages'
      }
    }
    if ($content -match '(?im)(?:^|[{,])\s*["'']?dangerously-?allow-?all-?builds["'']?\s*[:=]\s*["'']?true["'']?(?=\s|[,}#;]|$)') {
      Stop-Policy "all dependency builds enabled in $file"
    }
  }
  if ($pkg.packageManager -cnotmatch '^pnpm@(10\.\d+\.\d+)(?:\+sha\d+\.[0-9a-fA-F]+)?\z') {
    throw 'expected pinned pnpm 10 in packageManager'
  }
  $Matches[1]
}

function Get-Labels($Id) {
  @('--label','line.lifetime=once','--label','line.owner=th-backend-verify','--label',"thv.run=$Id")
}

function Assert-Volume($Name,$Id) {
  $raw = Invoke-Pinned @('volume','inspect','--format','{{json .}}',$Name)
  try {
    $v = $raw | ConvertFrom-Json
    $ok = $v.Driver -ceq 'local' -and ($null -eq $v.Options -or !@($v.Options.PSObject.Properties).Count) -and
      $v.Labels.'line.owner' -ceq 'th-backend-verify' -and $v.Labels.'thv.run' -ceq $Id
  } catch { $ok = $false }
  if (!$ok) { Stop-Policy "unexpected volume configuration for $Name" }
}

function Assert-FreshWorkVolume($Work) {
  $existing = Invoke-Pinned @('volume','ls','-q','--filter',"name=$Work")
  if (($existing -split '\r?\n') -contains $Work) { Stop-Policy 'work volume already exists' }
}

function New-WorkVolumes($Work,$RunId) {
  $existing = Invoke-Pinned @('volume','ls','-q','--filter','name=thv-cache')
  if (($existing -split '\r?\n') -notcontains 'thv-cache') {
    [void](Invoke-Pinned (@('volume','create') + (Get-Labels cache) + 'thv-cache'))
  }
  # Docker can return a concurrent creator's volume. Inspect even on creation.
  Assert-Volume thv-cache cache
  [void](Invoke-Pinned (@('volume','create') + (Get-Labels $RunId) + $Work))
  Assert-Volume $Work $RunId
}

function Assert-Runner($Id,$Work) {
  $raw = Invoke-Pinned @('inspect','--format','[{{json .HostConfig}},{{json .Mounts}}]',$Id)
  try {
    $info = $raw | ConvertFrom-Json
    $hostConfig = $info[0]
    $mounts = @($info[1])
    $ok = $hostConfig.NetworkMode -ceq 'none' -and
      (!$hostConfig.PortBindings -or !@($hostConfig.PortBindings.PSObject.Properties).Count) -and
      $mounts.Count -eq 2 -and
      @($mounts | Where-Object { $_.Type -ceq 'volume' -and $_.Name -ceq $Work -and $_.Destination -ceq '/work' }).Count -eq 1 -and
      @($mounts | Where-Object { $_.Type -ceq 'volume' -and $_.Name -ceq 'thv-cache' -and $_.Destination -ceq '/cache' }).Count -eq 1
  } catch { $ok = $false }
  if (!$ok) { Stop-Policy 'runner network, ports or mounts' }
}

function Get-CanaryScript([string[]]$Allowed) {
  $source = @'
const net = require('node:net');
const fs = require('node:fs');
const dns = require('node:dns').promises;
const denied = new Set(['ENETUNREACH','EHOSTUNREACH','ECONNREFUSED','ENOTFOUND','EAI_AGAIN']);
function tcp(host, port) {
  return new Promise(resolve => {
    const socket = net.createConnection({host,port});
    const timer = setTimeout(() => finish('DENIED'), 3000);
    function finish(value) {
      clearTimeout(timer);
      socket.destroy();
      resolve(value);
    }
    socket.once('connect', () => finish('OPEN'));
    socket.once('error', e => finish(denied.has(e.code) ? 'DENIED' : 'ERROR'));
  });
}
function control() {
  return new Promise(resolve => {
    const server = net.createServer(s => s.end());
    server.once('error', () => resolve('ERROR'));
    server.listen(0, '127.0.0.1', async () => {
      try { resolve(await tcp('127.0.0.1',server.address().port)); }
      finally { server.close(); }
    });
  });
}
function hasEnv(dir) {
  for (const entry of fs.readdirSync(dir,{withFileTypes:true})) {
    if (entry.name === 'node_modules' && entry.isDirectory()) continue;
    if (entry.name.toLowerCase().startsWith('.env')) return true;
    if (entry.isDirectory() && hasEnv(dir+'/'+entry.name)) return true;
  }
  return false;
}
async function probe() {
  const [loopback,internet,host,gateway,dnsResult] = await Promise.all([
    control(), tcp('1.1.1.1',443), tcp('host.docker.internal',5433), tcp('172.17.0.1',5433),
    dns.lookup('registry.npmjs.org').then(() => 'OPEN', e =>
      ['ENOTFOUND','EAI_AGAIN'].includes(e.code) ? 'DENIED' : 'ERROR')
  ]);
  const allowed = new Set([__ALLOWED__]);
  const unexpected = Object.keys(process.env).filter(k => !allowed.has(k));
  if (unexpected.length) console.error(JSON.stringify(unexpected));
  const env = unexpected.length ? 'OPEN' : 'DENIED';
  let files;
  try { files = hasEnv('/work') ? 'OPEN' : 'DENIED'; }
  catch { files = 'ERROR'; }
  console.log(JSON.stringify({results:{loopback,internet,host,gateway,dns:dnsResult,files,env}}));
}
probe().catch(() => { process.exitCode = 1; });
'@
  $source.Replace('__ALLOWED__',("'" + ($Allowed -join "','") + "'"))
}

function Assert-Canaries($Id,$RunnerEnv) {
  $allowed = @($RunnerEnv.Keys) + @('PATH','NODE_VERSION','YARN_VERSION','HOSTNAME','PWD','SHLVL','_')
  $probe = Get-CanaryScript $allowed
  $r = Invoke-RunnerExec $Id @('node','--eval',$probe)
  if ($r.Code) { Stop-Policy 'canary execution failed' }
  $line = $r.Text -replace '\r?\n\z',''
  try {
    $data = $line | ConvertFrom-Json
    # A duplicate property silently overwritten by ConvertFrom-Json cannot
    # round trip to the compact wire format produced by JSON.stringify.
    $valid = ($data | ConvertTo-Json -Depth 4 -Compress) -ceq $line -and
      @($data.PSObject.Properties).Count -eq 1 -and $data.PSObject.Properties.Name -ccontains 'results'
    $keys = @('loopback','internet','host','gateway','dns','files','env')
    $actual = @($data.results.PSObject.Properties.Name)
    $valid = $valid -and $actual.Count -eq $keys.Count
    foreach ($key in $keys) {
      $expected = if ($key -eq 'loopback') { 'OPEN' } else { 'DENIED' }
      if ($actual -cnotcontains $key -or $data.results.$key -isnot [string] -or $data.results.$key -cne $expected) {
        $valid = $false
      }
    }
  } catch { $valid = $false }
  if (!$valid) {
    if ($r.Errors) {
      try {
        $names = @($r.Errors | ConvertFrom-Json)
        foreach ($name in $names) {
          if ($name -cmatch '^[a-zA-Z_][a-zA-Z_0-9]*$') { Write-Host "Unexpected environment key $name" }
        }
      } catch { Write-Host 'Could not decode unexpected environment key names' }
    }
    Stop-Policy 'runner canaries failed'
  }
  Write-Host 'canaries: PASS'
}

function Invoke-HostPnpm($Directory,$NodeOptions,[string[]]$Arguments) {
  $pnpm = Get-Command pnpm.cmd,pnpm.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if (!$pnpm) { throw 'host pnpm not found' }
  Invoke-NativeTool $pnpm.Source $Arguments -Directory $Directory -NodeOptions $NodeOptions -MergeOutput
}

function Get-HostHeap($Root) {
  $ci = '.github/workflows/ci.yml'
  if ((Get-ValidatedFiles $Root @($ci)) -and [io.file]::ReadAllText("$Root\$ci") -match '--max-old-space-size=(\d+)') {
    $heap = [int]$Matches[1]
    Write-Host "host heap: $heap MB from $ci"
    return $heap
  }
  Write-Host 'host heap: 6144 MB (fallback)'
  6144
}

function Get-CandidateBatches([string[]]$Candidates,[int]$Limit) {
  $batch = [Collections.Generic.List[string]]::new()
  $size = 0
  foreach ($path in $Candidates) {
    # Budget both quotes and the separator for every path.
    $width = $path.Length + 3
    if ($width -ge $Limit) { throw 'candidate exceeds command limit' }
    if ($size + $width -ge $Limit) {
      ,$batch.ToArray()
      $batch.Clear()
      $size = 0
    }
    $batch.Add($path)
    $size += $width
  }
  if ($batch.Count) { ,$batch.ToArray() }
}

function Write-CheckFailure($Step,$Result) {
  Write-Host "STEP $Step`: FAIL (exit $($Result.Code))"
  ([string]$Result.Text).TrimEnd() -split '\r?\n' | Select-Object -Last 30 | ForEach-Object { Write-Host $_ }
}

function Invoke-StaticChecks($Directory,$Heap,[string[]]$Candidates,$InjectTypeError,$Temp) {
  if (![io.directory]::Exists("$Directory\node_modules")) {
    foreach ($step in 'tsc','eslint') { Write-Host "STEP $step`: SKIP (no host node_modules; run pnpm install in the worktree)" }
    return 0
  }
  $options = "--max-old-space-size=$Heap"
  $tsc = @('exec','tsc','--noEmit')
  if ($InjectTypeError) {
    [void][io.directory]::CreateDirectory($Temp)
    $source = "$Temp\error.ts"
    $config = "$Temp\tsconfig.thv.json"
    [io.file]::WriteAllText($source,'const x: number = "a"',$script:Utf8)
    $project = @{
      extends="$Directory\tsconfig.json"
      files=@($source)
      compilerOptions=@{incremental=$true;tsBuildInfoFile="$Temp\check.tsbuildinfo"}
    }
    [io.file]::WriteAllText($config,($project | ConvertTo-Json -Depth 3),$script:Utf8)
    $tsc += '--project',$config
  }
  $status = 0
  $result = Invoke-HostPnpm $Directory $options $tsc
  if ($result.Code) { Write-CheckFailure tsc $result; $status = 1 }
  else { Write-Host 'STEP tsc: PASS' }
  if (!$Candidates.Count) {
    Write-Host 'STEP eslint: SKIP (no changed ts)'
    return $status
  }
  # pnpm can launch eslint.cmd through the shorter Windows cmd.exe limit.
  $failure = $null
  foreach ($batch in @(Get-CandidateBatches $Candidates 7000)) {
    $result = Invoke-HostPnpm $Directory $options (@('exec','eslint') + $batch)
    if ($result.Code) { $failure = $result }
  }
  if ($failure) { Write-CheckFailure eslint $failure; return 1 }
  Write-Host 'STEP eslint: PASS'
  $status
}

function Invoke-RunnerExec($Id,[string[]]$Arguments,[switch]$Copy) {
  $result = Invoke-Docker ($script:Context + @('exec',$Id) + $Arguments)
  if ($result.Code) {
    try { $running = Invoke-Pinned @('inspect','--format','{{.State.Running}}',$Id) }
    catch { $running = 'unknown' }
    if ($running -cne 'true') {
      if ($Copy) {
        Write-Host 'STEP copy: NOT VERIFIED (container lost)'
        throw 'copy container lost'
      }
      Write-Host 'STEP vitest: NOT VERIFIED (runner lost)'
      throw 'runner lost'
    }
    if ($Copy) { throw "copy command failed ($($result.Code))" }
  }
  if ($Copy) { return $result.Text.TrimEnd([char[]]"`r`n") }
  $result
}

function Invoke-Vitest($Id,[string[]]$Candidates) {
  if (!$Candidates.Count) {
    Write-Host 'STEP vitest: SKIP (no changed ts)'
    return 0
  }
  $report = '/tmp/thv-vitest.json'
  $command = @('corepack','pnpm','exec','vitest','related','--run','--project','unit','--passWithNoTests',
    '--reporter=default','--reporter=json',"--outputFile.json=$report")
  $total = 0
  $failure = $null
  foreach ($batch in @(Get-CandidateBatches $Candidates 24000)) {
    # A previous batch must not supply a missing report for this batch.
    $clear = Invoke-RunnerExec $Id @('rm','-f',$report)
    if ($clear.Code) { throw 'failed to clear Vitest report' }
    # Keep paths as positional arguments. Merge both streams before Docker sees them.
    $result = Invoke-RunnerExec $Id (@('sh','-c','exec "$@" 2>&1','thv') + $command + $batch)
    if ($result.Code -and (($result.Text,$result.Errors -join [char]10) -match 'JavaScript heap out of memory')) {
      Write-Host 'STEP vitest: NOT VERIFIED (OOM)'
      return 4
    }
    if ($result.Code -in 125,126,127) { throw "docker exec vitest failed ($($result.Code))" }
    if ($result.Code) { $failure = $result; continue }
    $json = Invoke-RunnerExec $Id @('cat',$report)
    # Vitest 2.1.9 exits before starting the JSON reporter for an empty selection.
    # A read error or corrupt report cannot qualify for this exception.
    if ($json.Code -and $result.Text.Contains('No test files found')) {
      $missing = Invoke-RunnerExec $Id @('test','!','-e',$report)
      if (!$missing.Code) { continue }
    }
    try {
      if ($json.Code) { throw 'no report' }
      $data = ConvertFrom-Json -InputObject $json.Text
      $count = $data.numTotalTests
      if ($data -is [array] -or $count -isnot [int] -or $count -lt 0) { throw 'invalid count' }
      $total += $count
    } catch {
      Write-Host 'STEP vitest: NOT VERIFIED (invalid report)'
      return 4
    }
  }
  if ($failure) { Write-CheckFailure vitest $failure; return 1 }
  if ($total -eq 0) { Write-Host 'STEP vitest: PASS (0 related tests)' }
  else { Write-Host 'STEP vitest: PASS' }
  0
}

function Get-RunObjects($Kind,$RunId) {
  $list = if ($Kind -eq 'container') { @('ps','-aq','--no-trunc') } else { @('volume','ls','-q') }
  $raw = Invoke-Pinned ($list + @('--filter',"label=thv.run=$RunId"))
  foreach ($item in ($raw -split '\r?\n')) {
    if ($item -and $item -ne 'thv-cache') { $item }
  }
}

function Remove-RunObjects($RunId) {
  $left = 0
  foreach ($kind in 'container','volume') {
    try {
      foreach ($item in @(Get-RunObjects $kind $RunId)) {
        $remove = if ($kind -eq 'container') { @('rm','-f',$item) } else { @('volume','rm',$item) }
        [void](Invoke-Docker ($script:Context + $remove))
      }
      $left += @(Get-RunObjects $kind $RunId).Count
    } catch {
      Write-Host "Could not verify cleanup of $kind objects"
      $left++
    }
  }
  $left
}

function Write-EnvFile($Path,$Values) {
  $lines = foreach ($key in $Values.Keys) { "$key=$($Values[$key])" }
  [io.file]::WriteAllLines($Path,[string[]]$lines,$script:Utf8)
}

# Resolve ancestor junctions as well as a link at the leaf. Resolve-Path
# alone preserves junction names in Windows PowerShell 5.1.
function Resolve-DirectoryPath([string]$Path,[int]$Depth = 0) {
  if ($Depth -gt 32) { Stop-Policy 'TEMP path has too many links' }
  $full = [io.path]::GetFullPath($Path)
  $dir = [io.directoryinfo]::new($full)
  while ($dir) {
    if ($dir.Exists -and ($dir.Attributes -band [io.fileattributes]::ReparsePoint)) {
      $targets = @((Get-Item -LiteralPath $dir.FullName -Force).Target)
      if ($targets.Count -ne 1 -or !$targets[0]) { Stop-Policy 'TEMP path cannot be resolved' }
      $target = [io.path]::Combine($dir.Parent.FullName,$targets[0])
      $rest = $full.Substring($dir.FullName.Length).TrimStart('\')
      return Resolve-DirectoryPath ([io.path]::Combine($target,$rest)) ($Depth+1)
    }
    $dir = $dir.Parent
  }
  $full.TrimEnd('\') + '\'
}

function Invoke-BackendVerification {
  param([string]$Worktree,[string]$Base,[switch]$InjectSentinel,[switch]$InjectTypeError)
  $runId = [guid]::NewGuid().ToString('N')
  $prefix = "thv-$runId"
  $work = "$prefix-work"
  $temp = $null
  $artifacts = @()
  $started = $false
  $code = 4
  try {
    Assert-DockerHost
    $rootPath = (Get-Item -LiteralPath $Worktree -Force).FullName
    $tempRoot = Resolve-DirectoryPath $env:TEMP
    if ($tempRoot.StartsWith((Resolve-DirectoryPath $rootPath),[StringComparison]::OrdinalIgnoreCase)) {
      Stop-Policy 'TEMP is inside the worktree'
    }
    $temp = Join-Path $tempRoot $prefix
    $tar = "$temp.tar"
    $list = "$temp.list"
    $installFile = "$temp-install.env"
    $runnerFile = "$temp-runner.env"
    $artifacts = @($tar,$list,$installFile,$runnerFile)
    $manifest = @(Get-GitFiles $rootPath @('ls-files','-co','--exclude-standard','-z'))
    $files = @(Get-ValidatedFiles $rootPath $manifest)
    if ($files -cnotcontains 'package.json') { throw 'package.json missing from copy' }
    $version = Get-PnpmVersion $rootPath
    $nodeVersion = $null
    if (Get-ValidatedFiles $rootPath @('.node-version')) {
      $nodeVersion = 'v' + [io.file]::ReadAllText("$rootPath\.node-version").Trim()
    }
    $candidates = @(Get-CheckFiles $rootPath $Base $files)
    $heap = Get-HostHeap $rootPath
    $staticCode = 0
    if (!$InjectSentinel) {
      $staticCode = Invoke-StaticChecks $rootPath $heap $candidates $InjectTypeError $temp
    }
    $memory = [long](Invoke-Pinned @('info','--format','{{json .MemTotal}}') | ConvertFrom-Json)
    $runnerHeap = [math]::Min($heap,[int][math]::Floor($memory / 1MB * 0.75))
    if ($runnerHeap -le 0) { throw 'invalid Docker MemTotal' }
    Write-Host "runner heap: $runnerHeap MB"
    [io.file]::WriteAllText($list,(($files -join [char]0) + [char]0),$script:Utf8)
    $packed = Invoke-NativeTool (Get-TarPath) @('--force-local','-cf',$tar,'-C',$rootPath.Replace('\','/'),'--null','-T',$list)
    if ($packed.Code) { throw "tar failed ($($packed.Code)) $($packed.Errors)" }

    $common = @{CI='true'; HOME='/tmp'; COREPACK_HOME='/cache/corepack'; npm_config_store_dir='/cache/pnpm-store'}
    $runnerEnv = $common + @{NODE_ENV='test'; COREPACK_ENABLE_NETWORK='0'; NODE_OPTIONS="--max-old-space-size=$runnerHeap"}
    Write-EnvFile $installFile ($common + @{COREPACK_ENABLE_DOWNLOAD_PROMPT='0'})
    Write-EnvFile $runnerFile $runnerEnv
    Write-Host "run: $runId"
    Assert-FreshWorkVolume $work
    $started = $true
    New-WorkVolumes $work $runId
    $run = @('run','--pull=never','--workdir','/work') + (Get-Labels $runId) +
      @('--mount',"type=volume,source=$work,target=/work",'--mount','type=volume,source=thv-cache,target=/cache')
    $offline = $run + @('-d','--network','none')
    $sleep = @($script:Image,'sleep','infinity')
    $copy = Invoke-Pinned ($offline + @('--name',"$prefix-copy") + $sleep)
    if ($nodeVersion -and (Invoke-RunnerExec -Copy $copy @('node','--version')) -cne $nodeVersion) {
      throw 'image does not match .node-version'
    }
    [void](Invoke-Pinned @('cp',$tar,($copy + ':/tmp/work.tar')))
    [io.file]::Delete($tar)
    [io.file]::Delete($list)
    [void](Invoke-RunnerExec -Copy $copy @('tar','-xf','/tmp/work.tar','-C','/work'))
    if ($InjectSentinel) {
      [void](Invoke-RunnerExec -Copy $copy @('sh','-ec','echo sentinel > /work/.env.thv-sentinel'))
    }
    [void](Invoke-Pinned @('rm','-f',$copy))

    $install = "corepack prepare pnpm@$version && corepack pnpm install --frozen-lockfile --ignore-pnpmfile"
    [void](Invoke-Pinned ($run + @('--rm','--name',"$prefix-install",'--network','bridge',
      '--env-file',$installFile,$script:Image,'sh','-ec',$install)))
    $runner = Invoke-Pinned ($offline + @('--name',"$prefix-runner",'--env-file',$runnerFile) + $sleep)
    Assert-Runner $runner $work
    Assert-Canaries $runner $runnerEnv
    $code = Invoke-Vitest $runner $candidates
    if (!$code) { $code = $staticCode }
  } catch {
    if ($_.Exception.Message.StartsWith('REFUSED: ')) {
      $code = 3
      Write-Host $_.Exception.Message
    } else {
      Write-Host "Infrastructure error: $($_.Exception.Message)"
    }
  } finally {
    $left = 0
    if ($started) { $left = Remove-RunObjects $runId }
    foreach ($path in $artifacts) {
      try { [io.file]::Delete($path) } catch { $left++ }
    }
    if ($InjectTypeError -and $temp -and [io.directory]::Exists($temp)) {
      try {
        foreach ($name in 'tsconfig.thv.json','error.ts','check.tsbuildinfo') { [io.file]::Delete("$temp\$name") }
        [io.directory]::Delete($temp)
      } catch { $left++ }
    }
    Write-Host "cleanup: left $left"
    if ($left -and $code -ne 3) { $code = 4 }
  }
  $code
}

if ($MyInvocation.InvocationName -ne '.') {
  exit (Invoke-BackendVerification -Worktree $Worktree -Base $Base -InjectSentinel:$InjectSentinel -InjectTypeError:$InjectTypeError)
}
