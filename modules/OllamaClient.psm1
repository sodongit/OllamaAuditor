# OllamaClient.psm1
# Handles all HTTP communication with the local Ollama API.

function Invoke-OllamaGenerate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][string]$SystemPrompt,
        [Parameter(Mandatory)][string]$UserPrompt,
        [double]$Temperature = 0.3,
        [int]$NumCtx = 8192,
        [int]$TimeoutSeconds = 300
    )

    $uri = "$BaseUrl/api/chat"

    $body = @{
        model   = $Model
        stream  = $false
        options = @{
            temperature = $Temperature
            num_ctx     = $NumCtx
        }
        messages = @(
            @{ role = "system"; content = $SystemPrompt }
            @{ role = "user";   content = $UserPrompt   }
        )
    } | ConvertTo-Json -Depth 10

    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($body)

    try {
        $request        = [System.Net.HttpWebRequest]::Create($uri)
        $request.Method  = "POST"
        $request.ContentType   = "application/json; charset=utf-8"
        $request.ContentLength = $bodyBytes.Length
        $request.Timeout       = $TimeoutSeconds * 1000
        $request.ReadWriteTimeout = $TimeoutSeconds * 1000

        $stream = $request.GetRequestStream()
        $stream.Write($bodyBytes, 0, $bodyBytes.Length)
        $stream.Close()

        $response       = $request.GetResponse()
        $responseStream = $response.GetResponseStream()
        $reader         = New-Object System.IO.StreamReader($responseStream, [System.Text.Encoding]::UTF8)
        $rawJson        = $reader.ReadToEnd()
        $reader.Close()
        $response.Close()

        $parsed = $rawJson | ConvertFrom-Json
        return $parsed.message.content
    }
    catch {
        throw "OllamaClient error calling '$uri': $_"
    }
}

Export-ModuleMember -Function Invoke-OllamaGenerate
