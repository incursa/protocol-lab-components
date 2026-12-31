$ErrorActionPreference = 'Stop'
$component = Join-Path $PSScriptRoot '../executors/h3spec-http3-qpack'
$outputRoot = Join-Path ([IO.Path]::GetTempPath()) "h3spec-$([guid]::NewGuid())"

function Test-Plan {
    param(
        [string]$ExpectedHost,
        [int]$ExpectedPort,
        [ValidateSet('auto', 'strict', 'skip')]
        [string]$Validation,
        [string[]]$BashArguments = @(),
        [hashtable]$Parameters = @{},
        [string]$Url,
        [switch]$BashOnly
    )

    foreach ($wrapper in 'execute.sh', 'execute.ps1') {
        $script = Join-Path $component $wrapper
        $output = Join-Path $outputRoot $wrapper
        if ($wrapper -eq 'execute.sh') {
            if ($Url) { $BashArguments += $Url }
            & bash $script --output-root $output @BashArguments | Out-Null
            if ($LASTEXITCODE) { throw "Bash failed for $BashArguments" }
        }
        elseif ($BashOnly) { continue }
        elseif ($Url) {
            & $script -PlanOnly -OutputRoot $output @Parameters $Url | Out-Null
        }
        else {
            & $script -PlanOnly -OutputRoot $output @Parameters | Out-Null
        }

        $plan = (Get-Content (Join-Path $output 'h3spec-stdout.txt') -Raw).Trim()
        $meta = Get-Content (Join-Path $output 'h3spec-metadata.json') -Raw | ConvertFrom-Json
        $skip = $Validation -ne 'strict'
        if (-not $plan.StartsWith('plan-only: ') -or -not $plan.EndsWith(" $ExpectedHost $ExpectedPort") -or
            (($plan -split ' ') -contains '--no-validate') -ne $skip -or ($plan -split ' ') -contains '--validate' -or
            $meta.host -ne $ExpectedHost -or $meta.port -ne $ExpectedPort -or
            $meta.noValidateCertificate -ne $skip -or $meta.autoNoValidateCertificate -ne ($Validation -eq 'auto') -or
            -not $meta.planOnly -or $meta.status -ne 'not-run') {
            throw "$wrapper expected $Validation for $ExpectedHost port $ExpectedPort. Got $plan and $meta"
        }
    }
}

$saved = Get-Item Env:H3SPEC_*, Env:PLAB_TARGET_BASE_URL -ErrorAction SilentlyContinue
try {
    $saved | ForEach-Object { Remove-Item "Env:$($_.Name)" }
    $env:H3SPEC_PLAN_ONLY = 'true'
    Test-Plan localhost 4433 auto
    foreach ($name in 'localhost', '127.0.0.1', '::1', '[::1]') {
        $expected = $name.Trim('[]')
        Test-Plan $expected 8443 auto -BashArguments '--host', $name, '--port', '8443' -Parameters @{ HostName = $name; Port = 8443 }
        if ($name -ne '::1') {
            Test-Plan $expected 9443 auto -Url "https://${name}:9443/"
        }
    }
    Test-Plan localhost 443 strict -Url 'https://localhost' -BashArguments '--validate' -Parameters @{ NoValidateCertificate = $false }
    Test-Plan localhost.example 443 strict -Url 'https://localhost.example'
    Test-Plan example.org 4433 strict -BashArguments '--host', 'example.org' -Parameters @{ HostName = 'example.org' }
    Test-Plan example.org 443 skip -Url 'https://example.org' -BashArguments '--no-validate' -Parameters @{ NoValidateCertificate = $true }

    $env:H3SPEC_HOST = '127.0.0.1'
    $env:H3SPEC_PORT = '7443'
    $env:H3SPEC_NO_VALIDATE = 'false'
    Test-Plan 127.0.0.1 7443 strict -BashOnly
    Test-Plan 127.0.0.1 7443 skip -BashOnly -BashArguments '--no-validate'
    $env:PLAB_TARGET_BASE_URL = 'https://example.org:8443'
    $env:H3SPEC_NO_VALIDATE = 'true'
    Test-Plan example.org 8443 skip -BashOnly
    Test-Plan localhost 443 strict -BashOnly -Url 'https://localhost' -BashArguments '--validate'
    Write-Host 'h3spec target plans passed.'
}
finally {
    Remove-Item Env:H3SPEC_*, Env:PLAB_TARGET_BASE_URL -ErrorAction SilentlyContinue
    $saved | ForEach-Object { Set-Item "Env:$($_.Name)" $_.Value }
    Remove-Item $outputRoot -Recurse -Force -ErrorAction SilentlyContinue
}
