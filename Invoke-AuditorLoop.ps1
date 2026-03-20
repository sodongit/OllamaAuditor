<#
.SYNOPSIS
    Multi-pass self-evolving PowerShell code auditor using a local Ollama LLM.

.DESCRIPTION
    Runs a configurable generate / critique loop, saving every pass as a .ps1 file
    inside a timestamped session folder. Stops automatically when changes become
    trivial or a convergence threshold is reached. Emits a Markdown report on exit.

.PARAMETER Task
    Natural-language description of the script to generate and improve.

.PARAMETER ConfigPath
    Path to phases.json. Defaults to .\config\phases.json

.PARAMETER SessionsRoot
    Directory where session folders are created. Defaults to .\sessions

.PARAMETER LogsRoot
    Directory for log files. Defaults to .\logs

.PARAMETER NonInteractive
    Suppresses all human checkpoints (useful for CI / unattended runs).

.PARAMETER SeedCode
    Optional path to an existing .ps1 file to use as Pass 0 seed code.

.EXAMPLE
    .\Invoke-AuditorLoop.ps1 -Task "Write a script that monitors disk space and emails alerts"

.EXAMPLE
    .\Invoke-AuditorLoop.ps1 -Task "Improve this script" -SeedCode .\existing.ps1 -NonInteractive
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Task,

    [string]$ConfigPath   = "$PSScriptRoot\config\phases.json",
    [string]$SessionsRoot = "$PSScriptRoot\sessions",
    [string]$LogsRoot     = "$PSScriptRoot\logs",

    [switch]$NonInteractive,

    [string]$SeedCode = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# -- Paths ---------------------------------------------------------------------
$modulesPath = Join-Path $PSScriptRoot "modules"

# -- Import modules ------------------------------------------------------------
foreach ($mod in @("OllamaClient","SessionManager","DeltaAnalyzer","PhaseRunner","ReportGenerator")) {
    Import-Module (Join-Path $modulesPath "$mod.psm1") -Force
}

# -- Logging -------------------------------------------------------------------
if (-not (Test-Path $LogsRoot)) { New-Item -ItemType Directory -Path $LogsRoot | Out-Null }

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $stamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "[$stamp][$Level] $Message"
    $colour = switch ($Level) {
        "ERROR" { "Red" }
        "WARN"  { "Yellow" }
        "INFO"  { "White" }
        default { "Gray" }
    }
    Write-Host $entry -ForegroundColor $colour
    $entry | Out-File -FilePath $script:logFile -Encoding UTF8 -Append
}

function Invoke-LogRotation {
    param([string]$LogsRoot, [int]$RetentionDays)
    Get-ChildItem -Path $LogsRoot -Filter "*.log" |
        Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$RetentionDays) } |
        Remove-Item -Force
}

$script:logFile = Join-Path $LogsRoot ("auditor_" + (Get-Date -Format "yyyyMMdd") + ".log")

# -- Load config ---------------------------------------------------------------
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Config not found: $ConfigPath"
    exit 1
}

$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json

function ConvertTo-Hashtable {
    param($obj)
    if ($null -eq $obj) { return @{} }
    $ht = @{}
    $obj.PSObject.Properties | ForEach-Object { $ht[$_.Name] = $_.Value }
    return $ht
}

$globalSettings = ConvertTo-Hashtable $config.globalSettings
$convergence    = ConvertTo-Hashtable $config.convergence

$configHt = @{
    globalSettings = $globalSettings
    convergence    = $convergence
}

$phases = $config.phases |
    Sort-Object order |
    Where-Object { $_.enabled } |
    ForEach-Object { ConvertTo-Hashtable $_ }

Invoke-LogRotation -LogsRoot $LogsRoot -RetentionDays $globalSettings.logRetentionDays

# -- Setup ---------------------------------------------------------------------
if (-not (Test-Path $SessionsRoot)) { New-Item -ItemType Directory -Path $SessionsRoot | Out-Null }

Write-Host ""
Write-Host "+======================================================+" -ForegroundColor Cyan
Write-Host "|       OLLAMA AUDITOR  -  CONVERGENCE LOOP            |" -ForegroundColor Cyan
Write-Host "+======================================================+" -ForegroundColor Cyan
Write-Host ""
Write-Host "Task    : $Task"                        -ForegroundColor White
Write-Host "Config  : $ConfigPath"                  -ForegroundColor DarkGray
Write-Host "Phases  : $($phases.Count) enabled"     -ForegroundColor DarkGray
Write-Host "MaxPass : $($globalSettings.maxPasses)" -ForegroundColor DarkGray
Write-Host ""

# -- Pre-initialise all variables before try so finally block is always safe ---
$sessionPath  = $null
$currentCode  = ""
$lastCritique = ""
$passNumber   = 0
$passHistory  = [System.Collections.Generic.List[object]]::new()
$stopReason   = ""
$converged    = $false
$reportPath   = $null

Write-Log "Session starting. Task: $Task"

$sessionPath = New-AuditorSession -SessionsRoot $SessionsRoot -Task $Task
Write-Log "Session folder: $sessionPath"
Write-Host "Session : $sessionPath" -ForegroundColor Green
Write-Host ""

# -- Seed code -----------------------------------------------------------------
if ($SeedCode -and (Test-Path $SeedCode)) {
    $currentCode = [System.IO.File]::ReadAllText($SeedCode, [System.Text.Encoding]::UTF8)
    Write-Log "Seed code loaded from: $SeedCode ($($currentCode.Length) chars)"
    Write-Host "Seed    : Loaded from $SeedCode" -ForegroundColor Yellow
}

# -- Main loop -----------------------------------------------------------------
try {
    while ($true) {
        $passNumber++
        Write-Host ""
        Write-Host "==========================================" -ForegroundColor DarkCyan
        Write-Host "  PASS $passNumber"                        -ForegroundColor White
        Write-Host "==========================================" -ForegroundColor DarkCyan
        Write-Log "Pass $passNumber begin"

        $passCode     = $currentCode
        $passCritique = ""
        $passMetrics  = @{}

        foreach ($phase in $phases) {
            try {
                $phaseArgs = @{
                    PhaseConfig    = $phase
                    GlobalSettings = $globalSettings
                    Task           = $Task
                    PreviousCode   = $currentCode
                    LastCritique   = $lastCritique
                    CurrentCode    = $currentCode
                    NonInteractive = $NonInteractive
                }

                $result = Invoke-Phase @phaseArgs

                if ($null -eq $result) { continue }

                if ($phase.id -eq "generate") {
                    $passCode    = $result
                    $currentCode = $result
                    Write-Log "Pass $passNumber generate complete. Length: $($result.Length)"
                }
                elseif ($phase.id -eq "critique") {
                    $passCritique = $result
                    $lastCritique = $result
                    Write-Log "Pass $passNumber critique complete. Length: $($result.Length)"
                }
            }
            catch {
                if ($_.ToString() -match "USER_QUIT") {
                    $stopReason = "User quit at checkpoint"
                    $converged  = $false
                    throw "USER_QUIT"
                }
                Write-Log "Phase '$($phase.id)' error on pass ${passNumber}: $_" "ERROR"
                Write-Host "  [ERROR] $($phase.id): $_" -ForegroundColor Red
            }
        }

        # -- Delta metrics -----------------------------------------------------
        $prevCode = if ($passHistory.Count -gt 0) { $passHistory[$passHistory.Count - 1].code } else { "" }
        $delta    = Measure-CodeDelta -PreviousCode $prevCode -CurrentCode $passCode

        $critiqueMetrics = Measure-CritiqueSeverity -CritiqueText $passCritique

        $passMetrics = @{
            delta    = $delta
            critique = $critiqueMetrics
        }

        # -- Save artifacts ----------------------------------------------------
        $null = Save-PassArtifacts `
            -SessionPath   $sessionPath `
            -PassNumber    $passNumber `
            -GeneratedCode $passCode `
            -Critique      $passCritique `
            -Metrics       $passMetrics

        $passHistory.Add(@{
            pass    = $passNumber
            code    = $passCode
            metrics = $passMetrics
        })

        # -- Print metrics -----------------------------------------------------
        Write-Host ""
        Write-Host "  Metrics:" -ForegroundColor DarkCyan
        Write-Host "    Similarity    : $($delta.similarityRatio)" -ForegroundColor Gray
        Write-Host "    Changed Lines : $($delta.changedLines)"    -ForegroundColor Gray

        $verdictColour = if ($critiqueMetrics.verdict -eq "PASS") { "Green" } else { "Yellow" }
        Write-Host "    Verdict       : $($critiqueMetrics.verdict)" -ForegroundColor $verdictColour
        Write-Host "    Bug Count     : $($critiqueMetrics.bugCount)" -ForegroundColor Gray

        Write-Log "Pass $passNumber metrics: sim=$($delta.similarityRatio) changed=$($delta.changedLines) verdict=$($critiqueMetrics.verdict)"

        # -- Convergence check -------------------------------------------------
        $convResult = Test-Converged `
            -CurrentMetrics $passMetrics `
            -Config         $configHt `
            -PassHistory    $passHistory

        if ($convResult.converged) {
            $stopReason = $convResult.reason
            $converged  = $true
            Write-Host ""
            Write-Host "  [CONVERGED] $stopReason" -ForegroundColor Green
            Write-Log "Converged on pass $passNumber. Reason: $stopReason"
            break
        }

        Write-Host "  >> Continuing: $($convResult.reason)" -ForegroundColor DarkGray
    }
}
catch {
    if ($_.ToString() -notmatch "USER_QUIT") {
        Write-Log "Fatal error: $_" "ERROR"
        Write-Host ""
        Write-Host "[FATAL] $_" -ForegroundColor Red
    }
}
finally {
    if ($sessionPath) {
        Complete-AuditorSession `
            -SessionPath $sessionPath `
            -Converged   $converged `
            -StopReason  $stopReason

        $tracking   = Get-Tracking -SessionPath $sessionPath
        $reportPath = New-SessionReport -SessionPath $sessionPath -Tracking $tracking

        Write-Host ""
        Write-Host "==========================================" -ForegroundColor Cyan
        Write-Host "  SESSION COMPLETE"                        -ForegroundColor Cyan
        Write-Host "==========================================" -ForegroundColor Cyan
        Write-Host "  Passes    : $passNumber"   -ForegroundColor White
        Write-Host "  Converged : $converged"    -ForegroundColor White
        Write-Host "  Reason    : $stopReason"   -ForegroundColor White
        Write-Host "  Folder    : $sessionPath"  -ForegroundColor Yellow
        Write-Host "  Report    : $reportPath"   -ForegroundColor Yellow
        Write-Host ""

        Write-Log "Session complete. Passes: $passNumber. Converged: $converged. Report: $reportPath"
    }
    else {
        Write-Host "[WARN] Session did not initialise. No report written." -ForegroundColor Yellow
    }
}