# SessionManager.psm1
# Creates and manages per-run session folders, pass files, and the tracking JSON.

function New-AuditorSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionsRoot,
        [Parameter(Mandatory)][string]$Task
    )

    $timestamp   = Get-Date -Format "yyyyMMdd_HHmmss"
    $sessionPath = Join-Path $SessionsRoot $timestamp
    New-Item -ItemType Directory -Path $sessionPath -Force | Out-Null

    $tracking = @{
        sessionId   = $timestamp
        task        = $Task
        startedAt   = (Get-Date -Format "o")
        completedAt = $null
        passes      = @()
        converged   = $false
        stopReason  = $null
    }

    Save-Tracking -SessionPath $sessionPath -Tracking $tracking
    return $sessionPath
}

function Save-PassArtifacts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionPath,
        [Parameter(Mandatory)][int]$PassNumber,
        [string]$GeneratedCode = "",
        [string]$Critique      = "",
        [hashtable]$Metrics    = @{}
    )

    $padded = $PassNumber.ToString("D3")

    if ($GeneratedCode) {
        $codePath = Join-Path $SessionPath "pass_${padded}.ps1"
        [System.IO.File]::WriteAllText($codePath, $GeneratedCode, [System.Text.Encoding]::UTF8)
    }

    if ($Critique) {
        $critPath = Join-Path $SessionPath "pass_${padded}_critique.txt"
        [System.IO.File]::WriteAllText($critPath, $Critique, [System.Text.Encoding]::UTF8)
    }

    $tracking = Get-Tracking -SessionPath $SessionPath

    $passRecord = @{
        pass        = $PassNumber
        timestamp   = (Get-Date -Format "o")
        codeFile    = if ($GeneratedCode) { "pass_${padded}.ps1" } else { $null }
        critiqueFile= if ($Critique)       { "pass_${padded}_critique.txt" } else { $null }
        metrics     = $Metrics
    }

    $tracking.passes += $passRecord
    Save-Tracking -SessionPath $SessionPath -Tracking $tracking

    return $passRecord
}

function Complete-AuditorSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SessionPath,
        [bool]$Converged      = $false,
        [string]$StopReason   = ""
    )

    $tracking = Get-Tracking -SessionPath $SessionPath
    $tracking.completedAt = Get-Date -Format "o"
    $tracking.converged   = $Converged
    $tracking.stopReason  = $StopReason
    Save-Tracking -SessionPath $SessionPath -Tracking $tracking
}

function Get-Tracking {
    param([string]$SessionPath)
    $trackFile = Join-Path $SessionPath "tracking.json"
    if (Test-Path $trackFile) {
        return Get-Content $trackFile -Raw | ConvertFrom-Json
    }
    return $null
}

function Save-Tracking {
    param([string]$SessionPath, $Tracking)
    $trackFile = Join-Path $SessionPath "tracking.json"
    $Tracking | ConvertTo-Json -Depth 10 | Out-File -FilePath $trackFile -Encoding UTF8
}

function Get-LastPassCode {
    param([string]$SessionPath)
    $files = Get-ChildItem -Path $SessionPath -Filter "pass_*.ps1" |
             Sort-Object Name | Select-Object -Last 1
    if ($files) {
        return [System.IO.File]::ReadAllText($files.FullName, [System.Text.Encoding]::UTF8)
    }
    return ""
}

function Get-LastPassCritique {
    param([string]$SessionPath)
    $files = Get-ChildItem -Path $SessionPath -Filter "pass_*_critique.txt" |
             Sort-Object Name | Select-Object -Last 1
    if ($files) {
        return [System.IO.File]::ReadAllText($files.FullName, [System.Text.Encoding]::UTF8)
    }
    return ""
}

Export-ModuleMember -Function New-AuditorSession, Save-PassArtifacts, Complete-AuditorSession,
                               Get-Tracking, Get-LastPassCode, Get-LastPassCritique
