# Start Claude Code on Amazon Bedrock (AWS credit), without touching settings.json.
# Normal `claude` sessions keep using the subscription login.
# Source: https://code.claude.com/docs/en/amazon-bedrock.md (checked 2026-11-13)
#
# Usage:
#   powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\claude-bedrock.ps1
#   powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\claude-bedrock.ps1 -Model us.anthropic.claude-opus-5-5
# Any extra arguments are passed to claude unchanged.

param(
    # Main model. Default = newest model confirmed enabled on 2026-11-13.
    # Switch to us.anthropic.claude-opus-5-5 or us.anthropic.claude-fable-5-2 once an admin enables them.
    [string]$Model = 'us.anthropic.claude-sonnet-4-6',
    # Background model (titles, summaries).
    [string]$FastModel = 'us.anthropic.claude-haiku-4-5-20251001-v1:0',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$env:CLAUDE_CODE_USE_BEDROCK = '1'
$env:AWS_PROFILE = 'twohearts'
$env:AWS_REGION = 'us-east-1'
$env:ANTHROPIC_MODEL = $Model
$env:ANTHROPIC_DEFAULT_HAIKU_MODEL = $FastModel

Write-Host "Claude Code on Bedrock | profile=twohearts region=us-east-1 model=$Model fast=$FastModel"
& claude @Rest
