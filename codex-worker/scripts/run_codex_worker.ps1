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
$SandboxFlag = ''
$ReadOnlyFlag = 0
$Persist = 0
$ResumeId = ''
$LogFile = ''
$PromptFile = ''
$Compact = 0
$MaxChars = '12000'
$TimeoutSec = if ($env:WORKER_TIMEOUT) { [string]$env:WORKER_TIMEOUT } else { '0' }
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
        $ReadOnlyFlag = 1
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
        '--sandbox' { $Sandbox = $value; $SandboxFlag = $value }
        '--resume' { $ResumeId = $value }
        '--log' { $LogFile = $value }
        '--prompt-file' { $PromptFile = $value }
        '--max-chars' { $MaxChars = $value }
        '--timeout' { $TimeoutSec = $value }
    }
}
if ($ResumeId) { $Persist = 1 }

if ($MaxChars -notmatch '\A0*[1-9][0-9]{0,8}\z') {
    Write-Stderr "error: invalid --max-chars value '$MaxChars' (expected: integer from 1 to 999999999)"
    exit 2
}
if ($TimeoutSec -notmatch '\A0*[0-9]{1,8}\z') {
    Write-Stderr "error: invalid --timeout value '$TimeoutSec' (expected: integer seconds from 0 to 99999999, 0 to disable)"
    exit 2
}
$TimeoutInt = [int]$TimeoutSec

if ('low', 'medium', 'high', 'xhigh', 'max', 'ultra', 'persistent' -cnotcontains $Effort) {
    Write-Stderr "error: invalid --effort value '$Effort' (expected: low|medium|high|xhigh|max|ultra|persistent)"
    exit 2
}
if ($SandboxFlag -and 'read-only', 'workspace-write', 'danger-full-access' -cnotcontains $SandboxFlag) {
    Write-Stderr "error: invalid --sandbox value '$SandboxFlag' (expected: read-only|workspace-write|danger-full-access)"
    exit 2
}
if ($ReadOnlyFlag) {
    if ($SandboxFlag -and $SandboxFlag -cne 'read-only') {
        Write-Stderr "error: --sandbox $SandboxFlag cannot be combined with --read-only"
        exit 2
    }
    $Sandbox = 'read-only'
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
$TimedOut = $false
$writer = $null
$runClock = [System.Diagnostics.Stopwatch]::StartNew()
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
    Write-Stderr "[codex-worker] cwd=$Cwd model=$Model effort=$Effort sandbox=$Sandbox persist=$Persist resume=$resumeLabel compact=$Compact timeout=${TimeoutInt}s log=$LogFile"

    $writer = New-Object System.IO.StreamWriter($LogFile, $false, $utf8NoBom)
    $writer.AutoFlush = $true

    if ($TimeoutInt -gt 0) {
        $runResult = Invoke-WithTimeout $CodexBin $cliArgs $Prompt $TimeoutInt $writer $Compact
        $Status = [int]$runResult.ExitCode
        $TimedOut = [bool]$runResult.TimedOut
    } else {
        $nativeArgs = $cliArgs
        if (Test-LegacyArgumentPassing $CodexBin) {
            $nativeArgs = @($cliArgs | ForEach-Object { ConvertTo-NativeArgument $_ })
        }
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        $Prompt | & $CodexBin @nativeArgs | ForEach-Object {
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
    Pop-Location
}

if ($TimedOut) { Write-Stderr "[codex-worker] timed out after ${TimeoutInt}s" }

$SessionId = ''
$turnsCount = 0
$durSec = $runClock.Elapsed.TotalSeconds
$hasUsage = $false
$inTok = [int64]0
$cachedTok = [int64]0
$outTok = [int64]0

if ($LogFile -and (Test-Path -LiteralPath $LogFile)) {
    foreach ($line in [System.IO.File]::ReadAllLines($LogFile, [System.Text.Encoding]::UTF8)) {
        if (-not $line.TrimStart().StartsWith('{')) { continue }
        try { $record = ConvertFrom-Json -InputObject $line } catch { continue }
        if (-not $SessionId -and $record.thread_id) {
            $SessionId = [string]$record.thread_id
        }
        if ($record.type -ceq 'turn.completed') {
            $turnsCount++
            if ($record.usage) {
                $hasUsage = $true
                $inTok += [int64]($record.usage.input_tokens -as [int64])
                $cachedTok += [int64]($record.usage.cached_input_tokens -as [int64])
                $outTok += [int64]($record.usage.output_tokens -as [int64])
            }
        }
    }
}
if ($SessionId) { Write-Stderr "[codex-worker] session_id=$SessionId" }
$statsParts = @("exit=$Status")
if ($turnsCount -gt 0) { $statsParts += "turns=$turnsCount" }
$statsParts += ('duration=' + $durSec.ToString('F1', $invariant) + 's')
if ($hasUsage) { $statsParts += "in=$inTok", "cached=$cachedTok", "out=$outTok" }
Write-Stderr ('[codex-worker] stats: ' + ($statsParts -join ' '))

if ($Compact -and $LogFile -and (Test-Path -LiteralPath $LogFile)) {
    try {
        $raw = [System.IO.File]::ReadAllText($LogFile, [System.Text.Encoding]::UTF8)
        $text = Limit-Text (Get-FinalText $raw) ([int]$MaxChars) $LogFile
        if (-not $text.Trim()) {
            if ($TimedOut) {
                $text = "[codex-worker] compact: timed out after ${TimeoutInt}s with no final agent message (exit=$Status); full log: $LogFile"
            } else {
                $text = "[codex-worker] compact: no final agent message in log (exit=$Status); full log: $LogFile"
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
