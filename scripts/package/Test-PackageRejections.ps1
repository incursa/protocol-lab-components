[CmdletBinding()]
param([Parameter(Mandatory)][string]$PackagePath)

$ErrorActionPreference = 'Stop'
$verify = Join-Path $PSScriptRoot 'Test-ProtocolLabPackageBuildAttestation.ps1'
$validate = Join-Path $PSScriptRoot 'Validate-ProtocolLabComponentManifests.ps1'
$directory = Join-Path (Split-Path $PackagePath) ([guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $directory | Out-Null
$copy = Join-Path $directory 'modified.plabpkg'
$record = "$copy.build-attestation.json"
$attestation = Get-Content -LiteralPath "$PackagePath.build-attestation.json" -Raw | ConvertFrom-Json
$attestation.package.materializationPath = $copy

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected rejection matching '$Reason'."
}

function Test-ModifiedArchive([string]$Name, [switch]$Manifest, [switch]$Internal) {
    Copy-Item -LiteralPath $PackagePath -Destination $copy -Force
    $zip = [IO.Compression.ZipFile]::Open($copy, 'Update')
    try {
        if ($Manifest -or $Internal) {
            $file = if ($Internal) { 'protocol-lab.internal.json' } else { 'protocol-lab-package.json' }
            $data = Get-Content -LiteralPath "$PSScriptRoot/../../implementations/caddy-http3/$file" -Raw | ConvertFrom-Json
            if ($Internal) { $data.environments[0].entrypoint.path = $Name }
            else { $data.entryManifests = @($Name) }
            $zip.GetEntry($file).Delete()
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($file).Open())
            try { $writer.Write(($data | ConvertTo-Json -Depth 16)) }
            finally { $writer.Dispose() }
        }
        else { [void]$zip.CreateEntry($Name) }
    }
    finally { $zip.Dispose() }

    # Refresh the outer hash so the path check must reject the modified archive.
    $attestation.package.sha256 = (Get-FileHash -LiteralPath $copy).Hash.ToLowerInvariant()
    $attestation | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $record
    $reason = if ($Internal) { 'Unsafe archive entrypoint' }
        elseif ($Manifest) { 'Unsafe or missing archive manifest path' }
        else { 'Unsafe or duplicate archive path' }
    Assert-Rejected { & $verify $copy $record } $reason
}

try {
    Copy-Item -LiteralPath $PackagePath -Destination $copy
    $attestation.package.sha256 = '0' * 64
    $attestation | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $record
    Assert-Rejected { & $verify $copy $record } 'SHA-256 does not match'
    $attestation.package.sha256 = ('0' * 64) + "`n"
    $attestation | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $record
    Assert-Rejected { & $verify $copy $record } 'SHA-256 is malformed'

    $stage = Join-Path $directory "component"
    Copy-Item -LiteralPath "$PSScriptRoot/../../implementations/caddy-http3" -Destination $stage -Recurse
    $manifestPath = Join-Path $stage 'protocol-lab-package.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    & $validate -Root $stage
    foreach ($path in @('../entry', 'a/../../entry', '/entry', ('X' + ':/entry'), '\\share\entry',
            'a\..\entry', 'file:///entry', './entry', 'a//entry', 'a/entry:stream', '~/entry')) {
        Test-ModifiedArchive $path
        Test-ModifiedArchive $path -Manifest
        $manifest.entryManifests = @($path)
        $manifest | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $manifestPath
        Assert-Rejected { & $validate -Root $stage } 'entry manifest path .* must be package-relative'
    }
    if ($IsLinux) {
        $link = Join-Path $stage "implementations/link.yaml"
        New-Item -ItemType SymbolicLink -Path $link -Target $record | Out-Null
        $manifest.entryManifests = @("implementations/link.yaml")
        $manifest | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $manifestPath
        Assert-Rejected { & $validate -Root $stage } "entry manifest path .* must be package-relative"
    }
    Test-ModifiedArchive 'PROTOCOL-LAB-PACKAGE.JSON'
    Test-ModifiedArchive 'run.sh' -Manifest
    Test-ModifiedArchive '../run.sh' -Internal
    Test-ModifiedArchive 'implementations/missing.yaml' -Manifest
    Write-Host 'Rejected tampered digest, unsafe disk and ZIP paths, duplicate names and missing archive entries.'
}
finally { Remove-Item -LiteralPath $directory -Recurse -Force }
