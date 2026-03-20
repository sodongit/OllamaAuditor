# OllamaAuditor

Multi-pass self-evolving PowerShell code auditor powered by a local Ollama LLM.

## Directory Structure

```
OllamaAuditor/
├── Invoke-AuditorLoop.ps1      # Main entry point
├── config/
│   └── phases.json             # Phase config, model selection, convergence settings
├── modules/
│   ├── OllamaClient.psm1       # HTTP calls to Ollama (stream:false, UTF-8, timeout)
│   ├── SessionManager.psm1     # Session folders, pass files, tracking.json
│   ├── DeltaAnalyzer.psm1      # Similarity, bug count, convergence logic
│   ├── PhaseRunner.psm1        # Phase execution + human checkpoint handler
│   └── ReportGenerator.psm1    # Final Markdown report
├── sessions/                   # Auto-created — one subfolder per run
│   └── 20250320_143012/
│       ├── pass_001.ps1
│       ├── pass_001_critique.txt
│       ├── pass_002.ps1
│       ├── pass_002_critique.txt
│       ├── tracking.json
│       └── report.md
└── logs/                       # Auto-created — daily log files
```

## Quick Start

```powershell
cd OllamaAuditor

# Basic run
.\Invoke-AuditorLoop.ps1 -Task "Write a script that monitors disk space and emails alerts"

# Start from existing code
.\Invoke-AuditorLoop.ps1 -Task "Improve this script" -SeedCode .\existing.ps1

# Unattended / CI (no human checkpoints)
.\Invoke-AuditorLoop.ps1 -Task "..." -NonInteractive

# Custom config
.\Invoke-AuditorLoop.ps1 -Task "..." -ConfigPath .\config\phases_fast.json
```

## How It Works

1. A timestamped session folder is created under `sessions/`
2. Each **pass** runs all enabled phases in order:
   - **generate** — LLM produces/improves the script
   - **critique**  — LLM reviews and scores the script
3. After each pass, delta metrics are computed:
   - Jaccard similarity between passes
   - Changed line count
   - Bug count and verdict extracted from critique
4. If convergence thresholds are met, the loop stops
5. A `report.md` is written to the session folder

## Convergence Conditions (any one triggers stop)

| Condition | Config Key |
|-----------|-----------|
| Similarity ≥ threshold | `convergenceThreshold` |
| Changed lines ≤ trivial | `trivialChangeLinesThreshold` |
| Last N passes all PASS + tiny delta | `plateauPassCount` |
| Zero bugs + PASS verdict | `stopOnZeroBugs` |
| Max passes reached | `maxPasses` |

## Customising Phases

Edit `config/phases.json` to:
- Switch models per phase (`"model": "..."`)
- Adjust temperatures
- Toggle human checkpoints (`"humanCheckpoint": true/false`)
- Disable a phase (`"enabled": false`)
- Add new phases (give them unique `id` and `order` values)

## Human Checkpoint

When `humanCheckpoint: true` and not running `-NonInteractive`, after each generate phase you will see the output and can:

- `A` — Accept and continue
- `E` — Open in Notepad to edit before continuing
- `R` — Re-run the phase (new LLM call)
- `Q` — Quit cleanly (session is still saved and reported)

## Requirements

- PowerShell 7+
- Ollama running locally on `http://localhost:11434`
- Target model pulled: `ollama pull SimonPu/Qwen3-Coder:30B-Instruct_Q4_K_XL`
