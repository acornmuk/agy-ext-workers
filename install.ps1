param(
    [string]$SkillsDir = (Join-Path $HOME ".gemini\config\skills"),
    [switch]$Backup,
    [switch]$SkillsOnly
)

$ErrorActionPreference = 'Stop'
$Skills = 'opus-worker', 'external-orchestrator', 'external-swarm', 'codex-worker'
$RulesSource = Join-Path $PSScriptRoot 'shared\worker-rules.md'
$Timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'

function Get-ExistingItem([string]$Path) {
    return Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

function Test-Link($Item) {
    return [bool]($Item.LinkType -eq 'Junction' -or $Item.LinkType -eq 'SymbolicLink')
}

function Test-SameContent([string]$Left, [string]$Right) {
    $leftText = [System.IO.File]::ReadAllText($Left) -replace "`r`n", "`n"
    $rightText = [System.IO.File]::ReadAllText($Right) -replace "`r`n", "`n"
    return $leftText -ceq $rightText
}

# Delete only the link itself; Remove-Item can recurse into the junction target on Windows PowerShell 5.1.
function Remove-Link($Item) {
    if ($Item.PSIsContainer) {
        [System.IO.Directory]::Delete($Item.FullName, $false)
    } else {
        [System.IO.File]::Delete($Item.FullName)
    }
}

function Backup-OrSkip([string]$Path) {
    if (-not $Backup) {
        Write-Warning "existing target differs, skipping (use -Backup to replace): $Path"
        return $false
    }
    Move-Item -LiteralPath $Path -Destination "$Path.bak.$Timestamp"
    Write-Host "backed up: $Path -> $Path.bak.$Timestamp"
    return $true
}

function Install-Skill([string]$Name) {
    $src = Join-Path $PSScriptRoot $Name
    $dst = Join-Path $SkillsDir $Name
    if (-not (Test-Path -LiteralPath $src -PathType Container)) {
        Write-Warning "source directory not found, skipping: $src"
        return
    }
    $existing = Get-ExistingItem $dst
    if ($existing) {
        if (Test-Link $existing) {
            Remove-Link $existing
        } elseif (-not (Backup-OrSkip $dst)) {
            return
        }
    }
    New-Item -ItemType Junction -Path $dst -Target $src | Out-Null
    Write-Host "linked: $dst -> $src"
}

function Install-Rules([string]$Directory) {
    $dst = Join-Path $Directory 'worker-rules.md'
    [void][System.IO.Directory]::CreateDirectory($Directory)
    $existing = Get-ExistingItem $dst
    if ($existing) {
        if (Test-Link $existing) {
            Remove-Link $existing
        } elseif (-not $existing.PSIsContainer -and (Test-SameContent $RulesSource $dst)) {
            Write-Host "up to date: $dst"
            return
        } elseif (-not (Backup-OrSkip $dst)) {
            return
        }
    }
    try {
        New-Item -ItemType SymbolicLink -Path $dst -Target $RulesSource | Out-Null
        Write-Host "linked: $dst -> $RulesSource"
    } catch {
        Copy-Item -LiteralPath $RulesSource -Destination $dst
        Write-Host "copied: $dst (symlinks need Admin or Developer Mode; re-run install.ps1 -Backup after updating shared\worker-rules.md)"
    }
}

$SkillsDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SkillsDir)
[void][System.IO.Directory]::CreateDirectory($SkillsDir)

$physicalSkillsDir = $SkillsDir
$skillsDirItem = Get-ExistingItem $SkillsDir
if (Test-Link $skillsDirItem) { $physicalSkillsDir = [string](@($skillsDirItem.Target)[0]) }
if ($physicalSkillsDir.TrimEnd('\', '/') -eq $PSScriptRoot.TrimEnd('\', '/')) {
    Write-Host "already in place: $SkillsDir is this repository"
} else {
    foreach ($skill in $Skills) { Install-Skill $skill }
}

if (-not $SkillsOnly) {
    Install-Rules (Join-Path $HOME '.claude')
    Install-Rules (Join-Path $HOME '.codex')
}
