# PhaseRunner.psm1
# Executes a single configured phase against Ollama and handles human checkpoints.

function Invoke-Phase {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$PhaseConfig,
        [Parameter(Mandatory)][hashtable]$GlobalSettings,
        [string]$Task          = "",
        [string]$PreviousCode  = "",
        [string]$LastCritique  = "",
        [string]$CurrentCode   = "",
        [switch]$NonInteractive
    )

    if (-not $PhaseConfig.enabled) {
        Write-Host "  [SKIP] Phase '$($PhaseConfig.name)' is disabled." -ForegroundColor DarkGray
        return $null
    }

    # Build the user prompt from template
    $userPrompt = $PhaseConfig.userPromptTemplate `
        -replace '\{task\}',         $Task `
        -replace '\{previousCode\}', $(if ($PreviousCode) { $PreviousCode } else { "(none)" }) `
        -replace '\{lastCritique\}', $(if ($LastCritique)  { $LastCritique  } else { "(none)" }) `
        -replace '\{currentCode\}',  $(if ($CurrentCode)   { $CurrentCode   } else { "(none)" })

    Write-Host ""
    Write-Host "  [$($PhaseConfig.name.ToUpper())]" -ForegroundColor Cyan
    Write-Host "  Model   : $($PhaseConfig.model)"   -ForegroundColor DarkCyan
    Write-Host "  Temp    : $($PhaseConfig.temperature)" -ForegroundColor DarkCyan
    Write-Host "  Calling Ollama..." -ForegroundColor Yellow

    $result = Invoke-OllamaGenerate `
        -BaseUrl        $GlobalSettings.ollamaBaseUrl `
        -Model          $PhaseConfig.model `
        -SystemPrompt   $PhaseConfig.systemPrompt `
        -UserPrompt     $userPrompt `
        -Temperature    $PhaseConfig.temperature `
        -NumCtx         $GlobalSettings.numCtx `
        -TimeoutSeconds $GlobalSettings.timeoutSeconds

    Write-Host "  Done. Response length: $($result.Length) chars" -ForegroundColor Green

    # Human checkpoint
    if ($PhaseConfig.humanCheckpoint -and -not $NonInteractive) {
        Write-Host ""
        Write-Host "━━━ HUMAN CHECKPOINT: $($PhaseConfig.name) ━━━" -ForegroundColor Magenta
        Write-Host $result
        Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Magenta
        Write-Host ""
        Write-Host "Options: [A]ccept  [E]dit  [R]eject (re-run)  [Q]uit" -ForegroundColor White
        $choice = (Read-Host "Choice").Trim().ToUpper()

        switch ($choice) {
            "E" {
                $tempFile = [System.IO.Path]::GetTempFileName() + ".ps1"
                [System.IO.File]::WriteAllText($tempFile, $result, [System.Text.Encoding]::UTF8)
                Write-Host "Opening editor: $tempFile" -ForegroundColor Yellow
                Start-Process notepad.exe -ArgumentList $tempFile -Wait
                $result = [System.IO.File]::ReadAllText($tempFile, [System.Text.Encoding]::UTF8)
                Remove-Item $tempFile -ErrorAction SilentlyContinue
                Write-Host "Edited content loaded." -ForegroundColor Green
            }
            "R" {
                Write-Host "Re-running phase..." -ForegroundColor Yellow
                return Invoke-Phase @PSBoundParameters
            }
            "Q" {
                Write-Host "User quit at checkpoint." -ForegroundColor Red
                throw "USER_QUIT"
            }
            default {
                Write-Host "Accepted." -ForegroundColor Green
            }
        }
    }

    return $result
}

Export-ModuleMember -Function Invoke-Phase
