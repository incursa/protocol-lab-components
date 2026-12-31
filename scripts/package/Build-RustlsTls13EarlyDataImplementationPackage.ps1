[CmdletBinding()]
param(
    [ValidateSet('win-x64','linux-x64')][string]$RuntimeIdentifier='win-x64',
    [string]$Root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path,
    [string]$OutputRoot=(Join-Path $Root 'artifacts/packages'),
    [string]$Toolchain='',
    [switch]$AllowDirtySource
)

$ErrorActionPreference='Stop'
if ([string]::IsNullOrWhiteSpace($Toolchain)) {
    $Toolchain = if ($IsWindows) { 'stable-x86_64-pc-windows-gnu' } else { 'stable-x86_64-unknown-linux-gnu' }
}
$Root=[IO.Path]::GetFullPath($Root);$OutputRoot=[IO.Path]::GetFullPath($OutputRoot)
$componentName='rustls-tls13-early-data';$componentRoot=Join-Path $Root "implementations/$componentName";$sourceRoot=Join-Path $componentRoot 'source'
& cargo "+$Toolchain" test --locked --manifest-path (Join-Path $sourceRoot 'Cargo.toml')
if($LASTEXITCODE-ne 0){throw 'rustls TLS early-data target tests failed.'}
$rid=switch($RuntimeIdentifier){
    'win-x64'{if($IsWindows){@{os='windows';arch='x64';target=$null;name='rustls-tls13-early-data.exe';source='target/release/protocol-lab-rustls-tls13-early-data-target.exe'}}else{@{os='windows';arch='x64';target='x86_64-pc-windows-gnu';name='rustls-tls13-early-data.exe';source='target/x86_64-pc-windows-gnu/release/protocol-lab-rustls-tls13-early-data-target.exe'}}}
    'linux-x64'{@{os='linux';arch='x64';target='x86_64-unknown-linux-musl';name='rustls-tls13-early-data';source='target/x86_64-unknown-linux-musl/release/protocol-lab-rustls-tls13-early-data-target'}}
}
$buildArgs=@("+$Toolchain",'build','--locked','--release','--manifest-path',(Join-Path $sourceRoot 'Cargo.toml'))
if($rid.target){$buildArgs+=@('--target',$rid.target)}
if ($RuntimeIdentifier -eq 'win-x64' -and ($rid.target -eq 'x86_64-pc-windows-gnu' -or $Toolchain -like '*-windows-gnu')) {
    # Pass the PE timestamp option only to the final GNU-linked binary.
    $buildArgs[1] = 'rustc'
    $buildArgs += @('--', '-C', 'link-arg=-Wl,--no-insert-timestamp')
}
$savedLinker=$env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER
try{
    if($RuntimeIdentifier-eq'linux-x64'-and$IsWindows){
        $sysroot=& rustc "+$Toolchain" --print sysroot
        if($LASTEXITCODE-ne 0){throw 'Unable to resolve the pinned Rust sysroot.'}
        $env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER=Join-Path $sysroot 'lib/rustlib/x86_64-pc-windows-gnu/bin/rust-lld.exe'
        if(-not(Test-Path $env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER)){throw 'rust-lld is unavailable for the Linux musl package build.'}
    }
    & cargo @buildArgs
    if($LASTEXITCODE-ne 0){throw "rustls TLS early-data target build failed for $RuntimeIdentifier."}
}finally{$env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER=$savedLinker}
$staging=Join-Path $OutputRoot "$componentName/$RuntimeIdentifier";$packageRoot=Join-Path $staging 'package'
Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $packageRoot "bin/$RuntimeIdentifier"),(Join-Path $packageRoot 'implementations'),(Join-Path $packageRoot 'certs')|Out-Null
Copy-Item -LiteralPath (Join-Path $sourceRoot $rid.source) -Destination (Join-Path $packageRoot "bin/$RuntimeIdentifier/$($rid.name)")
Copy-Item -LiteralPath (Join-Path $componentRoot 'protocol-lab-package.json') -Destination $packageRoot
Copy-Item -LiteralPath (Join-Path $componentRoot 'implementations/rustls-tls13-early-data.yaml') -Destination (Join-Path $packageRoot 'implementations')
Copy-Item -LiteralPath (Join-Path $componentRoot 'toolchain.json') -Destination $packageRoot
Copy-Item -LiteralPath (Join-Path $componentRoot 'THIRD-PARTY-NOTICES.md') -Destination $packageRoot
Copy-Item -LiteralPath (Join-Path $sourceRoot 'Cargo.lock') -Destination $packageRoot
Copy-Item -LiteralPath (Join-Path $componentRoot 'certs/leaf.pem') -Destination (Join-Path $packageRoot 'certs')
Copy-Item -LiteralPath (Join-Path $componentRoot 'certs/leaf-key.pem') -Destination (Join-Path $packageRoot 'certs')
& (Join-Path $PSScriptRoot 'Copy-RustThirdPartyLicenses.ps1') -ManifestPath (Join-Path $sourceRoot 'Cargo.toml') -Destination (Join-Path $packageRoot 'third-party-licenses') -Toolchain $Toolchain
$binaryPath="bin/$RuntimeIdentifier/$($rid.name)";$internal=Get-Content (Join-Path $componentRoot 'protocol-lab.internal.json') -Raw|ConvertFrom-Json
$internal.environments=@([ordered]@{os=$rid.os;arch=$rid.arch;entrypoint=[ordered]@{kind='process';path=$binaryPath;arguments=@();workingDirectory='.'}})
$internal|ConvertTo-Json -Depth 20|Set-Content (Join-Path $packageRoot 'protocol-lab.internal.json') -Encoding utf8NoBOM
& (Join-Path $PSScriptRoot 'Build-ProtocolLabComponentPackage.ps1') -Root $Root -OutputRoot $OutputRoot -ComponentPath $packageRoot -SourceComponentPath $componentRoot -BuildConfiguration Release -RuntimeIdentifier $RuntimeIdentifier -ArtifactSuffix $RuntimeIdentifier -PreparedPackageRoot -AllowDirtySource:$AllowDirtySource
