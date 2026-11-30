@echo off
rem Intent: deterministic offline Grok lifecycle fixture. Status: host-only fake. Next: run E2E. Blockers: WMI in sandbox. Confidence: no network or model calls.
set "FAKE_GROK_CWD="
set "FAKE_GROK_PROMPT="
:parse
if "%~1"=="" goto run
if "%~1"=="--cwd" set "FAKE_GROK_CWD=%~2"
if "%~1"=="--prompt-file" set "FAKE_GROK_PROMPT=%~2"
shift
goto parse
:run
if not defined FAKE_GROK_CWD exit /b 90
if not defined FAKE_GROK_PROMPT exit /b 91
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $u=New-Object Text.UTF8Encoding($false); $r=Split-Path -Parent $env:FAKE_GROK_PROMPT; $w=$env:FAKE_GROK_CWD; $t=Join-Path $w 'README.md'; $before=[IO.File]::ReadAllText($t); $record=@{cwd=$PWD.Path; worktree=$w; tracked=$before; notes=[IO.File]::ReadAllText((Join-Path $w 'notes with space.txt')); prompt=[IO.File]::ReadAllText($env:FAKE_GROK_PROMPT)}; [IO.File]::WriteAllText((Join-Path $r 'fake-started.json'),($record|ConvertTo-Json),$u); Write-Output (@{sessionId='fake-first-id'} | ConvertTo-Json -Compress); while(-not (Test-Path -LiteralPath (Join-Path $r 'fake-release'))){ Write-Output (@{type='heartbeat'} | ConvertTo-Json -Compress); Start-Sleep -Milliseconds 200 }; [IO.File]::WriteAllText($t,($before + 'fake edit' + [char]10),$u); [IO.File]::WriteAllText((Join-Path $w 'a.txt'),'fake new file',$u); Write-Output (@{sessionId='fake-final-id';answer='done';usage=@{}} | ConvertTo-Json -Compress)"
exit /b %ERRORLEVEL%
