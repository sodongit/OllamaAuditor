# DeltaAnalyzer.psm1
# Computes convergence metrics between passes and decides whether to stop.

function Measure-CodeDelta {
    [CmdletBinding()]
    param(
        [string]$PreviousCode,
        [string]$CurrentCode
    )

    if (-not $PreviousCode) {
        return @{
            lineDelta       = 999
            changedLines    = 999
            totalLines      = ($CurrentCode -split "`n").Count
            similarityRatio = 0.0
            isTrivial       = $false
        }
    }

    $prevLines = $PreviousCode -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    $currLines = $CurrentCode  -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }

    $prevSet = [System.Collections.Generic.HashSet[string]]$prevLines
    $currSet = [System.Collections.Generic.HashSet[string]]$currLines

    $added   = ($currLines | Where-Object { -not $prevSet.Contains($_) }).Count
    $removed = ($prevLines | Where-Object { -not $currSet.Contains($_) }).Count

    $intersection = ($prevLines | Where-Object { $currSet.Contains($_) }).Count
    $union        = $prevSet.Count + $currSet.Count - $intersection
    $jaccard      = if ($union -gt 0) { $intersection / $union } else { 1.0 }

    return @{
        lineDelta       = [Math]::Abs($currLines.Count - $prevLines.Count)
        changedLines    = $added + $removed
        totalLines      = $currLines.Count
        similarityRatio = [Math]::Round($jaccard, 4)
        addedLines      = $added
        removedLines    = $removed
    }
}

function Measure-CritiqueSeverity {
    [CmdletBinding()]
    param([string]$CritiqueText)

    if (-not $CritiqueText) {
        return @{ bugCount = 0; verdict = "UNKNOWN"; severityScore = 0 }
    }

    $text = $CritiqueText.ToUpper()

    # Count items under BUGS section
    $bugsSection = ""
    if ($text -match "BUGS(.+?)(SECURITY|PERFORMANCE|MAINTAINABILITY|VERDICT|$)") {
        $bugsSection = $Matches[1]
    }
    $bugItems = ([regex]::Matches($bugsSection, "[-*•\d]+\.")).Count

    # Extract verdict
    $verdict = "FAIL"
    if ($text -match "VERDICT[:\s]+(PASS|FAIL)") {
        $verdict = $Matches[1]
    }

    # Severity keywords
    $critical = ([regex]::Matches($text, "CRITICAL|CRASH|EXCEPTION|UNHANDLED|INJECTION")).Count
    $moderate = ([regex]::Matches($text, "WARNING|SHOULD|CONSIDER|MISSING")).Count

    $score = ($critical * 3) + ($moderate * 1) + $bugItems

    return @{
        bugCount      = $bugItems
        verdict       = $verdict
        severityScore = $score
        criticalCount = $critical
        moderateCount = $moderate
    }
}

function Test-Converged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$CurrentMetrics,
        [Parameter(Mandatory)][hashtable]$Config,
        [System.Collections.Generic.List[object]]$PassHistory
    )

    $conv       = $Config.convergence
    $passCount  = $PassHistory.Count

    if ($passCount -lt $conv.minPassesBeforeCheck) {
        return @{ converged = $false; reason = "Too few passes ($passCount < $($conv.minPassesBeforeCheck))" }
    }

    # Similarity threshold
    if ($CurrentMetrics.delta.similarityRatio -ge $Config.globalSettings.convergenceThreshold) {
        return @{ converged = $true; reason = "Similarity ratio $($CurrentMetrics.delta.similarityRatio) >= threshold $($Config.globalSettings.convergenceThreshold)" }
    }

    # Trivial line change
    if ($CurrentMetrics.delta.changedLines -le $Config.globalSettings.trivialChangeLinesThreshold) {
        return @{ converged = $true; reason = "Only $($CurrentMetrics.delta.changedLines) lines changed (trivial threshold: $($Config.globalSettings.trivialChangeLinesThreshold))" }
    }

    # Plateau detection — last N passes all have same verdict and tiny delta
    if ($conv.stopOnPlateau -and $passCount -ge $conv.plateauPassCount) {
        $recent = $PassHistory | Select-Object -Last $conv.plateauPassCount
        $verdicts   = $recent | ForEach-Object { $_.metrics.critique.verdict }
        $allPass    = ($verdicts | Where-Object { $_ -eq "PASS" }).Count -eq $conv.plateauPassCount
        $allDeltas  = $recent | ForEach-Object { $_.metrics.delta.changedLines }
        $avgDelta   = if ($allDeltas.Count -gt 0) { ($allDeltas | Measure-Object -Sum).Sum / $allDeltas.Count } else { 999 }

        if ($allPass -and $avgDelta -le 10) {
            return @{ converged = $true; reason = "Plateau: last $($conv.plateauPassCount) passes all PASS with avg delta $([Math]::Round($avgDelta,1))" }
        }
    }

    # Zero bugs stop
    if ($conv.stopOnZeroBugs -and $CurrentMetrics.critique.bugCount -eq 0 -and
        $CurrentMetrics.critique.verdict -eq "PASS") {
        return @{ converged = $true; reason = "Zero bugs and PASS verdict achieved" }
    }

    # Max passes
    if ($passCount -ge $Config.globalSettings.maxPasses) {
        return @{ converged = $true; reason = "Reached maxPasses limit ($($Config.globalSettings.maxPasses))" }
    }

    return @{ converged = $false; reason = "Still improving" }
}

Export-ModuleMember -Function Measure-CodeDelta, Measure-CritiqueSeverity, Test-Converged
