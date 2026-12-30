$ErrorActionPreference = 'Stop'

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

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

function Format-ProcessArguments([string[]]$ArgumentList) {
    $quoted = foreach ($arg in $ArgumentList) {
        if ($arg.Length -gt 0 -and $arg -notmatch '[\s"]') {
            $arg
        } else {
            $escaped = ($arg -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1'
            '"' + $escaped + '"'
        }
    }
    return ($quoted -join ' ')
}

function Stop-ProcessTree($Process) {
    if (-not $Process) { return }
    try {
        if (-not $Process.HasExited) {
            if ($env:OS -eq 'Windows_NT') {
                & taskkill.exe /T /F /PID $Process.Id 2>$null | Out-Null
            }
            if (-not $Process.HasExited) { $Process.Kill() }
        }
    } catch {}
}

function Invoke-WithTimeout([string]$Binary, [string[]]$ArgumentList, [string]$InputText, [int]$TimeoutSeconds, [System.IO.StreamWriter]$LogWriter, [int]$IsCompact) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $false
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.WorkingDirectory = (Get-Location).ProviderPath

    $argString = Format-ProcessArguments $ArgumentList
    if ($env:OS -eq 'Windows_NT' -and $Binary -match '\.(cmd|bat)$') {
        $psi.FileName = if ($env:ComSpec) { $env:ComSpec } else { 'cmd.exe' }
        $psi.Arguments = '/d /s /c ""' + $Binary + '" ' + $argString + '"'
    } elseif ($Binary -match '\.ps1$') {
        $pwshExe = (Get-Process -Id $PID).MainModule.FileName
        $psi.FileName = $pwshExe
        $psi.Arguments = Format-ProcessArguments (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Binary) + $ArgumentList)
    } else {
        $psi.FileName = $Binary
        $psi.Arguments = $argString
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    try {
        $inputBytes = $utf8NoBom.GetBytes($InputText)
        $writeTask = $proc.StandardInput.BaseStream.WriteAsync($inputBytes, 0, $inputBytes.Length)
        $writeClosed = $false
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $deadlineMs = [int64]$TimeoutSeconds * 1000
        $readTask = $proc.StandardOutput.ReadLineAsync()

        while ($true) {
            if (-not $writeClosed -and $writeTask.IsCompleted) {
                try { $proc.StandardInput.Close() } catch {}
                $writeClosed = $true
            }
            $remaining = $deadlineMs - $sw.ElapsedMilliseconds
            if ($remaining -le 0) {
                Stop-ProcessTree $proc
                return @{ ExitCode = 124; TimedOut = $true }
            }
            $slice = if ($remaining -lt 200) { [int]$remaining } else { 200 }
            if ($readTask.Wait($slice)) {
                $line = $readTask.Result
                if ($null -eq $line) { break }
                $LogWriter.WriteLine($line)
                if (-not $IsCompact) { [Console]::Out.WriteLine($line) }
                $readTask = $proc.StandardOutput.ReadLineAsync()
            }
        }
        if (-not $writeClosed) {
            try { $proc.StandardInput.Close() } catch {}
        }
        $remaining = $deadlineMs - $sw.ElapsedMilliseconds
        if ($remaining -lt 0) { $remaining = 0 }
        if (-not $proc.WaitForExit([int][Math]::Min($remaining, [int]::MaxValue))) {
            Stop-ProcessTree $proc
            return @{ ExitCode = 124; TimedOut = $true }
        }
        return @{ ExitCode = [int]$proc.ExitCode; TimedOut = $false }
    } finally {
        $proc.Dispose()
    }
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

function Get-FinalText([string]$Raw, [int]$ExitCode) {
    $result = ''
    $assistant = ''
    foreach ($line in $Raw.Split([char]10)) {
        if (-not $line.TrimStart().StartsWith('{')) { continue }
        try { $record = ConvertFrom-Json -InputObject $line } catch { continue }
        if ($record.type -ceq 'result') {
            $result = [string]$record.result
        } elseif ($record.type -ceq 'assistant') {
            $blocks = @($record.message.content | Where-Object { $_.type -ceq 'text' } | ForEach-Object { [string]$_.text })
            $joined = $blocks -join "`n"
            if ($joined) { $assistant = $joined }
        }
    }
    if ($result.Trim()) { return $result }
    if ($ExitCode -eq 0 -and $assistant.Trim()) { return $assistant }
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
$Model = if ($env:ANTHROPIC_MODEL) { $env:ANTHROPIC_MODEL } else { 'claude-opus-5-6' }
$Effort = if ($env:CLAUDE_EFFORT) { $env:CLAUDE_EFFORT } else { 'medium' }
$EffortSet = $false
$SandboxFlag = ''
$Persist = 0
$ResumeId = ''
$LogFile = ''
$PromptFile = ''
$Compact = 0
$MaxChars = '12000'
$TimeoutSec = if ($env:WORKER_TIMEOUT) { [string]$env:WORKER_TIMEOUT } else { '0' }
$ReadOnly = 0
$ExtraArgs = @()

$valueFlags = '--cwd', '--model', '--effort', '--sandbox', '--resume', '--log', '--prompt-file', '--max-chars', '--timeout'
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
    if ($flag -ceq '--read-only') {
        $ReadOnly = 1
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
        '--effort' { $Effort = $value; $EffortSet = $true }
        '--sandbox' { $SandboxFlag = $value }
        '--resume' { $ResumeId = $value }
        '--log' { $LogFile = $value }
        '--prompt-file' { $PromptFile = $value }
        '--max-chars' { $MaxChars = $value }
        '--timeout' { $TimeoutSec = $value }
    }
}

if ($MaxChars -notmatch '\A0*[1-9][0-9]{0,8}\z') {
    Write-Stderr "error: invalid --max-chars value '$MaxChars' (expected: integer from 1 to 999999999)"
    exit 2
}
if ($TimeoutSec -notmatch '\A0*[0-9]{1,8}\z') {
    Write-Stderr "error: invalid --timeout value '$TimeoutSec' (expected: integer seconds from 0 to 99999999, 0 to disable)"
    exit 2
}
$TimeoutInt = [int]$TimeoutSec

if ($SandboxFlag) {
    if ('read-only', 'workspace-write', 'danger-full-access' -cnotcontains $SandboxFlag) {
        Write-Stderr "error: invalid --sandbox value '$SandboxFlag' (expected: read-only|workspace-write|danger-full-access)"
        exit 2
    }
    if ($ReadOnly -and $SandboxFlag -cne 'read-only') {
        Write-Stderr "error: --sandbox $SandboxFlag cannot be combined with --read-only"
        exit 2
    }
    if ($SandboxFlag -ceq 'read-only') { $ReadOnly = 1 }
}

if ($Effort -and 'low', 'medium', 'high', 'xhigh', 'max' -cnotcontains $Effort) {
    Write-Stderr "error: invalid --effort value '$Effort' (expected: low|medium|high|xhigh|max)"
    exit 2
}

if ($ReadOnly) {
    $conflictFlags = '--dangerously-skip-permissions', '--allow-dangerously-skip-permissions', '--permission-mode', '--tools',
        '--allowedTools', '--allowed-tools', '--disallowedTools', '--disallowed-tools', '--mcp-config',
        '--settings', '--setting-sources', '--plugin-dir', '--plugin-url'
    foreach ($arg in $ExtraArgs) {
        $name = $arg.Split('=')[0]
        if ($conflictFlags -ccontains $name) {
            Write-Stderr "error: $name cannot be combined with --read-only"
            exit 2
        }
    }
}

$InjectRules = $false
if ($env:CLAUDE_WORKER_BIN) {
    $WorkerBin = Find-WorkerCommand $env:CLAUDE_WORKER_BIN
} else {
    $WorkerBin = Find-WorkerCommand 'claude-worker'
    if (-not $WorkerBin) {
        $InjectRules = $true
        $WorkerBin = Find-WorkerCommand 'claude'
        if (-not $WorkerBin) {
            $WorkerBin = Find-WorkerCommand (Join-Path $HOME '.local\bin\claude.exe')
        }
    }
}
if (-not $WorkerBin) {
    Write-Stderr 'error: claude-worker or claude binary not found in PATH'
    exit 127
}

$RulesFile = $env:CLAUDE_WORKER_RULES
if (-not $RulesFile) {
    $RulesFile = Join-Path $HOME '.claude\worker-rules.md'
    if (-not (Test-Path -LiteralPath $RulesFile -PathType Leaf)) {
        $RulesFile = Join-Path $RepoRoot 'shared\worker-rules.md'
    }
}
$rulesArgs = @()
if ($InjectRules -and (Test-Path -LiteralPath $RulesFile -PathType Leaf)) {
    $RulesFile = (Resolve-Path -LiteralPath $RulesFile).ProviderPath
    if ($WorkerBin -match '\.(cmd|bat)$') {
        # cmd.exe truncates arguments at the first newline.
        $rulesArgs = '--append-system-prompt-file', $RulesFile
    } else {
        $rulesArgs = '--append-system-prompt', [System.IO.File]::ReadAllText($RulesFile, [System.Text.Encoding]::UTF8).Trim()
    }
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
$PreviousModel = $env:ANTHROPIC_MODEL
$Status = 1
$TimedOut = $false
$writer = $null
$runClock = [System.Diagnostics.Stopwatch]::StartNew()
try {
    if (-not $LogFile) {
        $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
        $LogFile = Join-Path ([System.IO.Path]::GetTempPath()) "opus-worker-$ts-$PID.jsonl"
    }
    $LogFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogFile)
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($LogFile))

    $permissionArgs = @('--dangerously-skip-permissions')
    if ($ReadOnly) {
        $permissionArgs = @('--strict-mcp-config', '--permission-mode', 'dontAsk', '--tools', 'Read,Grep,Glob')
        $permissionArgs += '--allowedTools', 'Read,Grep,Glob', '--disallowedTools', 'Edit,Write,NotebookEdit,Bash'
        $permissionArgs += '--settings', '{"disableAllHooks":true}'
    }
    $settingSourcesArgs = @('--setting-sources', 'project,local')
    $hasExtraEffort = $false
    foreach ($arg in $ExtraArgs) {
        $argName = $arg.Split('=')[0]
        if ($argName -ceq '--setting-sources') { $settingSourcesArgs = @() }
        if ($argName -ceq '--effort') { $hasExtraEffort = $true }
    }
    $cliArgs = $settingSourcesArgs + @($rulesArgs) + $permissionArgs + @('--output-format', 'stream-json', '--verbose')
    $useEffort = $Effort -and ($EffortSet -or -not $hasExtraEffort)
    if ($useEffort) { $cliArgs += '--effort', $Effort }
    if ($ResumeId) { $cliArgs += '--resume', $ResumeId }
    $cliArgs += $ExtraArgs
    $cliArgs += '-p'

    $effortLabel = if ($useEffort) { $Effort } elseif ($hasExtraEffort) { 'extra' } else { 'default' }
    $resumeLabel = if ($ResumeId) { $ResumeId } else { 'none' }
    Write-Stderr "[opus-worker] cwd=$Cwd model=$Model effort=$effortLabel persist=$Persist resume=$resumeLabel compact=$Compact readonly=$ReadOnly timeout=${TimeoutInt}s log=$LogFile"

    $env:ANTHROPIC_MODEL = $Model
    $writer = New-Object System.IO.StreamWriter($LogFile, $false, $utf8NoBom)
    $writer.AutoFlush = $true

    if ($TimeoutInt -gt 0) {
        $runResult = Invoke-WithTimeout $WorkerBin $cliArgs $Prompt $TimeoutInt $writer $Compact
        $Status = [int]$runResult.ExitCode
        $TimedOut = [bool]$runResult.TimedOut
    } else {
        $nativeArgs = $cliArgs
        if (Test-LegacyArgumentPassing $WorkerBin) {
            $nativeArgs = @($cliArgs | ForEach-Object { ConvertTo-NativeArgument $_ })
        }
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        $Prompt | & $WorkerBin @nativeArgs | ForEach-Object {
            $writer.WriteLine([string]$_)
            if (-not $Compact) { [Console]::Out.WriteLine([string]$_) }
        }
        $Status = $LASTEXITCODE
    }
} catch {
    Write-Stderr "error: $($_.Exception.Message)"
} finally {
    $runClock.Stop()
    if ($writer) { $writer.Dispose() }
    $env:ANTHROPIC_MODEL = $PreviousModel
    Pop-Location
}

if ($TimedOut) { Write-Stderr "[opus-worker] timed out after ${TimeoutInt}s" }

$SessionId = ''
$turnsVal = $null
$durSec = $runClock.Elapsed.TotalSeconds
$hasUsage = $false
$inTok = [int64]0
$cachedTok = [int64]0
$outTok = [int64]0
$costUsd = $null

if ($LogFile -and (Test-Path -LiteralPath $LogFile)) {
    $resultRecord = $null
    $assistantUsages = @{}
    $assistantOrder = 0
    foreach ($line in [System.IO.File]::ReadAllLines($LogFile, [System.Text.Encoding]::UTF8)) {
        if (-not $line.TrimStart().StartsWith('{')) { continue }
        try { $record = ConvertFrom-Json -InputObject $line } catch { continue }
        if ($record.session_id) { $SessionId = [string]$record.session_id }
        if ($record.type -ceq 'result') {
            $resultRecord = $record
        } elseif ($record.type -ceq 'assistant' -and $record.message) {
            $assistantOrder++
            $msgKey = if ($record.message.id) { [string]$record.message.id } else { [string]$assistantOrder }
            $assistantUsages[$msgKey] = $record.message.usage
        }
    }
    if ($resultRecord) {
        if ($null -ne $resultRecord.num_turns) { $turnsVal = [int]$resultRecord.num_turns }
        if ($null -ne $resultRecord.duration_ms -and [double]$resultRecord.duration_ms -ge 0) {
            $durSec = [double]$resultRecord.duration_ms / 1000.0
        }
        if ($null -ne $resultRecord.total_cost_usd) { $costUsd = [double]$resultRecord.total_cost_usd }
        if ($resultRecord.usage) {
            $hasUsage = $true
            $cachedTok = [int64]($resultRecord.usage.cache_read_input_tokens -as [int64])
            $inTok = [int64]($resultRecord.usage.input_tokens -as [int64]) + [int64]($resultRecord.usage.cache_creation_input_tokens -as [int64]) + $cachedTok
            $outTok = [int64]($resultRecord.usage.output_tokens -as [int64])
        }
    } elseif ($assistantUsages.Count -gt 0) {
        $turnsVal = $assistantUsages.Count
        foreach ($u in $assistantUsages.Values) {
            if ($u) {
                $hasUsage = $true
                $cRead = [int64]($u.cache_read_input_tokens -as [int64])
                $cachedTok += $cRead
                $inTok += [int64]($u.input_tokens -as [int64]) + [int64]($u.cache_creation_input_tokens -as [int64]) + $cRead
                $outTok += [int64]($u.output_tokens -as [int64])
            }
        }
    }
}
if ($SessionId) { Write-Stderr "[opus-worker] session_id=$SessionId" }
$statsParts = @("exit=$Status")
if ($null -ne $turnsVal) { $statsParts += "turns=$turnsVal" }
$statsParts += ('duration=' + $durSec.ToString('F1', $invariant) + 's')
if ($hasUsage) { $statsParts += "in=$inTok", "cached=$cachedTok", "out=$outTok" }
if ($null -ne $costUsd) { $statsParts += ('cost=$' + $costUsd.ToString('F4', $invariant)) }
Write-Stderr ('[opus-worker] stats: ' + ($statsParts -join ' '))

if ($Compact -and $LogFile -and (Test-Path -LiteralPath $LogFile)) {
    try {
        $raw = [System.IO.File]::ReadAllText($LogFile, [System.Text.Encoding]::UTF8)
        $text = Limit-Text (Get-FinalText $raw $Status) ([int]$MaxChars) $LogFile
        if (-not $text.Trim()) {
            if ($TimedOut) {
                $text = "[opus-worker] compact: timed out after ${TimeoutInt}s with no final result (exit=$Status); full log: $LogFile"
            } else {
                $text = "[opus-worker] compact: no final result in log (exit=$Status); full log: $LogFile"
            }
        } elseif ($TimedOut) {
            $text = "[exit=$Status; timed out after ${TimeoutInt}s; partial output]`n$text"
        } elseif ($Status -ne 0) {
            $text = "[exit=$Status; partial output]`n$text"
        }
        [Console]::Out.WriteLine($text)
    } catch {
        Write-Stderr "warning: could not write compact output: $($_.Exception.Message)"
    }
}

exit $Status
