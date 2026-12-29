$ErrorActionPreference = 'Stop'

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Stderr([string]$Message) {
    [Console]::Error.WriteLine($Message)
}

function Resolve-PhysicalPath([string]$Path) {
    $full = [System.IO.Path]::GetFullPath($Path)
    for ($hop = 0; $hop -lt 32; $hop++) {
        $probe = $full
        $suffix = ''
        $followed = $false
        while ($probe) {
            $item = Get-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                $target = [string](@($item.Target)[0])
                if ($target) {
                    $target = $target -replace '^\\\?\?\\', ''
                    $target = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($probe), $target)
                    $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($target, $suffix))
                    $followed = $true
                    break
                }
            }
            $suffix = [System.IO.Path]::Combine([System.IO.Path]::GetFileName($probe), $suffix)
            $probe = [System.IO.Path]::GetDirectoryName($probe)
        }
        if (-not $followed) { break }
    }
    return $full
}

function Find-WorkerCommand([string]$Name) {
    $found = @(Get-Command -Name $Name -CommandType Application, ExternalScript -All -ErrorAction SilentlyContinue)
    if ($found.Count -eq 0) { return '' }
    if ($env:OS -ne 'Windows_NT') { return $found[0].Path }
    # Prefer .exe/.ps1 over .cmd shims, and ignore extensionless bash scripts that Windows cannot execute.
    foreach ($ext in '.exe', '.ps1', '.cmd', '.bat') {
        foreach ($command in $found) {
            if ([System.IO.Path]::GetExtension($command.Path) -eq $ext) { return $command.Path }
        }
    }
    return ''
}

function Test-LegacyArgumentPassing([string]$Binary) {
    if ($PSVersionTable.PSVersion.Major -lt 7) { return $true }
    $mode = [string]$PSNativeCommandArgumentPassing
    if (-not $mode -or $mode -eq 'Legacy') { return $true }
    return ($mode -eq 'Windows' -and $Binary -match '\.(cmd|bat)$')
}

# Legacy argument passing drops embedded double quotes unless they are escaped as \".
function ConvertTo-NativeArgument([string]$Value) {
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    if ($PSVersionTable.PSVersion.Major -lt 6 -and $escaped -match '\s') {
        $escaped = $escaped -replace '(\\+)$', '$1$1'
    }
    return $escaped
}

function Merge-CarriageReturn([string]$Text) {
    $cr = [char]13
    $lines = foreach ($line in $Text.Replace("`r`n", "`n").Split([char]10)) {
        $line = $line.TrimEnd($cr)
        $line.Substring($line.LastIndexOf($cr) + 1)
    }
    return @($lines) -join "`n"
}

function Limit-Text([string]$Text, [int]$MaxChars, [string]$LogPath) {
    $Text = Merge-CarriageReturn $Text
    if ($Text.Length -le $MaxChars) { return $Text }
    $headEnd = [int][Math]::Floor($MaxChars / 3)
    $tailStart = $Text.Length - ($MaxChars - $headEnd)
    # Keep surrogate pairs intact at the cut points.
    if ($headEnd -gt 0 -and [char]::IsHighSurrogate($Text[$headEnd - 1])) { $headEnd-- }
    if ($tailStart -lt $Text.Length -and [char]::IsLowSurrogate($Text[$tailStart])) { $tailStart++ }
    $marker = "`n[... truncated $($tailStart - $headEnd) chars (head 1/3 + tail 2/3); full log: $LogPath ...]`n"
    return $Text.Substring(0, $headEnd) + $marker + $Text.Substring($tailStart)
}

function Get-FinalText([string]$Raw) {
    $answer = ''
    $errors = @()
    foreach ($line in $Raw.Split([char]10)) {
        if (-not $line.TrimStart().StartsWith('{')) { continue }
        try { $record = ConvertFrom-Json -InputObject $line } catch { continue }
        $message = ''
        if ($record.type -ceq 'item.completed') {
            if ($record.item.type -ceq 'agent_message') { $answer = [string]$record.item.text }
        } elseif ($record.type -ceq 'error') {
            $message = [string]$record.message
        } elseif ($record.type -ceq 'turn.failed') {
            $message = [string]$record.error.message
        }
        if ($message -and $errors -cnotcontains $message) { $errors += $message }
    }
    $parts = @()
    foreach ($message in $errors) { $parts += "[error] $message" }
    if ($answer.Trim()) { $parts += $answer }
    if ($parts.Count -gt 0) { return $parts -join "`n" }
    return @((Merge-CarriageReturn $Raw).Split([char]10) | Where-Object { $_ -notmatch '^\s*\{\s*["}]' }) -join "`n"
}

try {
    [Console]::InputEncoding = $utf8NoBom
    [Console]::OutputEncoding = $utf8NoBom
} catch {
    Write-Stderr "warning: could not switch the console to UTF-8: $($_.Exception.Message)"
}
$OutputEncoding = $utf8NoBom

$RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Resolve-PhysicalPath $PSCommandPath)))
$Cwd = (Get-Location).ProviderPath
$Model = if ($env:CODEX_MODEL) { $env:CODEX_MODEL } else { 'gpt-6.3-astra' }
$Effort = if ($env:CODEX_EFFORT) { $env:CODEX_EFFORT } else { 'medium' }
$Sandbox = if ($env:CODEX_SANDBOX) { $env:CODEX_SANDBOX } else { 'workspace-write' }
$Persist = 0
$ResumeId = ''
$LogFile = ''
$PromptFile = ''
$Compact = 0
$MaxChars = '12000'
$ExtraArgs = @()

$valueFlags = '--cwd', '--model', '--effort', '--sandbox', '--resume', '--log', '--prompt-file', '--max-chars'
$wrapperFlags = $valueFlags + @('--persist', '--compact', '--read-only', '--')
$i = 0
while ($i -lt $args.Count) {
    $flag = [string]$args[$i]
    $i++
    if ($flag -ceq '--') {
        while ($i -lt $args.Count) {
            $ExtraArgs += [string]$args[$i]
            $i++
        }
        break
    }
    if ($flag -ceq '--persist') {
        $Persist = 1
        continue
    }
    if ($flag -ceq '--compact') {
        $Compact = 1
        continue
    }
    if ($valueFlags -cnotcontains $flag) {
        $ExtraArgs += $flag
        continue
    }
    if ($i -ge $args.Count -or $wrapperFlags -ccontains [string]$args[$i]) {
        Write-Stderr "error: missing value for $flag"
        exit 2
    }
    $value = [string]$args[$i]
    $i++
    switch ($flag) {
        '--cwd' { $Cwd = $value }
        '--model' { $Model = $value }
        '--effort' { $Effort = $value }
        '--sandbox' { $Sandbox = $value }
        '--resume' { $ResumeId = $value }
        '--log' { $LogFile = $value }
        '--prompt-file' { $PromptFile = $value }
        '--max-chars' { $MaxChars = $value }
    }
}
if ($ResumeId) { $Persist = 1 }

if ($MaxChars -notmatch '\A0*[1-9][0-9]{0,8}\z') {
    Write-Stderr "error: invalid --max-chars value '$MaxChars' (expected: integer from 1 to 999999999)"
    exit 2
}
if ('low', 'medium', 'high', 'xhigh', 'max', 'ultra', 'persistent' -cnotcontains $Effort) {
    Write-Stderr "error: invalid --effort value '$Effort' (expected: low|medium|high|xhigh|max|ultra|persistent)"
    exit 2
}
if ('read-only', 'workspace-write', 'danger-full-access' -cnotcontains $Sandbox) {
    Write-Stderr "error: invalid --sandbox value '$Sandbox' (expected: read-only|workspace-write|danger-full-access)"
    exit 2
}
if ($Sandbox -ceq 'read-only') {
    $expectConfig = $false
    foreach ($arg in $ExtraArgs) {
        $config = if ($expectConfig) { $arg } else { '' }
        $expectConfig = $false
        if ($arg -cmatch '\A(-s|--dangerously-bypass-|(--sandbox|--full-auto|--yolo|--approve-for-me|--add-dir)(=|\z))') {
            Write-Stderr "error: $($arg.Split('=')[0]) cannot be combined with --sandbox read-only"
            exit 2
        }
        if ('-c', '--config' -ccontains $arg) {
            $expectConfig = $true
        } elseif ($arg -cmatch '\A(--config=|-c=?)') {
            $config = $arg.Substring($Matches[0].Length)
        }
        $configKey = $config.Split('=')[0] -replace '[\s"'']', ''
        if ($configKey -cmatch '\A(sandbox([._-]|\z)|approval_policy(\.|\z))') {
            Write-Stderr "error: config override '$configKey' cannot be combined with --sandbox read-only"
            exit 2
        }
    }
}

if ($env:CODEX_BIN) {
    $CodexBin = Find-WorkerCommand $env:CODEX_BIN
} else {
    $CodexBin = Find-WorkerCommand 'codex'
    if (-not $CodexBin) {
        $CodexBin = Find-WorkerCommand (Join-Path $HOME '.local\bin\codex.exe')
    }
}
if (-not $CodexBin) {
    Write-Stderr 'error: codex binary not found or not executable (set CODEX_BIN or add codex to PATH)'
    exit 127
}

$RulesFile = $env:CODEX_WORKER_RULES
if (-not $RulesFile) {
    $RulesFile = Join-Path $HOME '.codex\worker-rules.md'
    if (-not (Test-Path -LiteralPath $RulesFile -PathType Leaf)) {
        $RulesFile = Join-Path $RepoRoot 'shared\worker-rules.md'
    }
}
$rulesArgs = @()
if (Test-Path -LiteralPath $RulesFile -PathType Leaf) {
    $RulesFile = (Resolve-Path -LiteralPath $RulesFile).ProviderPath
    $rules = [System.IO.File]::ReadAllText($RulesFile, [System.Text.Encoding]::UTF8).Trim()
    $rulesArgs = '-c', ('developer_instructions=' + (ConvertTo-Json -InputObject $rules -Compress))
}

$Prompt = ''
if ($PromptFile) {
    $PromptFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PromptFile)
    if (-not (Test-Path -LiteralPath $PromptFile -PathType Leaf)) {
        Write-Stderr "error: prompt file not found: $PromptFile"
        exit 1
    }
    $Prompt = [System.IO.File]::ReadAllText($PromptFile, [System.Text.Encoding]::UTF8)
} else {
    # PowerShell hosts may consume redirected stdin into $input before [Console]::In can read it.
    $piped = @($input)
    if ($piped.Count -gt 0) {
        $Prompt = $piped -join "`n"
    } elseif ([Console]::IsInputRedirected) {
        $Prompt = [Console]::In.ReadToEnd()
    } else {
        Write-Stderr 'error: provide prompt via --prompt-file <path> or stdin'
        exit 2
    }
}

if (-not (Test-Path -LiteralPath $Cwd -PathType Container)) {
    Write-Stderr "error: working directory not found: $Cwd"
    exit 1
}
if ($LogFile) { $LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogFile) }
Push-Location -LiteralPath $Cwd
$Cwd = (Get-Location).ProviderPath
$Status = 1
$writer = $null
try {
    if (-not $LogFile) {
        $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
        $LogFile = Join-Path ([System.IO.Path]::GetTempPath()) "codex-worker-$ts-$PID.jsonl"
    }
    $LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogFile)
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($LogFile))

    $gitArgs = @('--skip-git-repo-check')
    if (Get-Command git -CommandType Application -ErrorAction SilentlyContinue) {
        $ErrorActionPreference = 'Continue'
        & git rev-parse --is-inside-work-tree 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $gitArgs = @() }
        $ErrorActionPreference = 'Stop'
    }

    if ($ResumeId) {
        $cliArgs = @('exec', 'resume', '-m', $Model, '--ignore-user-config', '--ignore-rules', '--disable', 'memories', '--disable', 'plugins')
        $cliArgs += '--effort', $Effort, '-c', 'approval_policy="never"', '-c', "sandbox_mode=`"$Sandbox`"", '--json'
    } else {
        $cliArgs = @('exec', '-m', $Model, '-C', $Cwd, '--ignore-user-config', '--ignore-rules', '--disable', 'memories', '--disable', 'plugins')
        $cliArgs += '--no-read-memories', '--effort', $Effort, '-c', 'approval_policy="never"', '-s', $Sandbox
        if (-not $Persist) { $cliArgs += '--ephemeral' }
        $cliArgs += '--json'
    }
    $cliArgs += $rulesArgs
    $cliArgs += $gitArgs
    $cliArgs += $ExtraArgs
    if ($ResumeId) { $cliArgs += $ResumeId }
    $cliArgs += '-'

    $resumeLabel = if ($ResumeId) { $ResumeId } else { 'none' }
    Write-Stderr "[codex-worker] cwd=$Cwd model=$Model effort=$Effort sandbox=$Sandbox persist=$Persist resume=$resumeLabel compact=$Compact log=$LogFile"

    if (Test-LegacyArgumentPassing $CodexBin) {
        $cliArgs = @($cliArgs | ForEach-Object { ConvertTo-NativeArgument $_ })
    }

    $writer = New-Object System.IO.StreamWriter($LogFile, $false, $utf8NoBom)
    $writer.AutoFlush = $true
    $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    $Prompt | & $CodexBin @cliArgs | ForEach-Object {
        $writer.WriteLine([string]$_)
        if (-not $Compact) { [Console]::Out.WriteLine([string]$_) }
    }
    $Status = $LASTEXITCODE
} catch {
    Write-Stderr "error: $($_.Exception.Message)"
} finally {
    if ($writer) { $writer.Dispose() }
    Pop-Location
}

$SessionId = ''
if ($LogFile -and (Test-Path -LiteralPath $LogFile)) {
    $lines = [System.IO.File]::ReadAllLines($LogFile, [System.Text.Encoding]::UTF8)
    foreach ($line in $lines) {
        if (-not $line.TrimStart().StartsWith('{')) { continue }
        try { $record = ConvertFrom-Json -InputObject $line } catch { continue }
        if ($record.thread_id) {
            $SessionId = [string]$record.thread_id
            break
        }
    }
}
if ($SessionId) { Write-Stderr "[codex-worker] session_id=$SessionId" }

if ($Compact -and $LogFile -and (Test-Path -LiteralPath $LogFile)) {
    try {
        $raw = [System.IO.File]::ReadAllText($LogFile, [System.Text.Encoding]::UTF8)
        $text = Limit-Text (Get-FinalText $raw) ([int]$MaxChars) $LogFile
        if (-not $text.Trim()) {
            $text = "[codex-worker] compact: no final agent message in log (exit=$Status); full log: $LogFile"
        } elseif ($Status -ne 0) {
            $text = "[exit=$Status; partial output]`n$text"
        }
        [Console]::Out.WriteLine($text)
    } catch {
        Write-Stderr "warning: could not write compact output: $($_.Exception.Message)"
    }
}

exit $Status
