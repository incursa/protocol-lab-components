# Use the same portable spelling on disk and in ZIP central directories.
function Test-RelativePackagePath {
    param($Path, [string]$BaseDirectory)

    if ($Path -isnot [string] -or $Path -notmatch '\A[A-Za-z0-9_.+@/-]+\z') {
        return $false
    }

    foreach ($part in $Path.Split('/')) {
        if (!$part -or $part.EndsWith('.') -or $part -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)') {
            return $false
        }
        if ($BaseDirectory) {
            $BaseDirectory = Join-Path $BaseDirectory $part
            $item = Get-Item -LiteralPath $BaseDirectory -Force -ErrorAction SilentlyContinue
            if ($item -and $item.LinkType) {
                return $false
            }
        }
    }
    return $true
}

function Assert-PackageArchivePaths {
    param([IO.Compression.ZipArchive]$Archive, [switch]$PassThru)

    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Archive.Entries) {
        if (!(Test-RelativePackagePath $item.FullName) -or !$names.Add($item.FullName) -or
            ($item.ExternalAttributes -band 0xf0000000) -eq 0xa0000000) {
            throw "Unsafe or duplicate archive path '$($item.FullName)'."
        }
    }

    $manifest = $Archive.GetEntry('protocol-lab-package.json')
    if (!$manifest) { throw 'Missing archive package manifest.' }
    $reader = [IO.StreamReader]::new($manifest.Open())
    try { $package = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    $prefix = switch ($package.kind) {
        'implementation' { '^implementations/' }
        'test-executor' { '^test-executors/' }
        'scenario-pack' { '^(scenarios|suites|specifications)/' }
        'toolchain' { '^' }
        default { throw 'Invalid archive package kind.' }
    }
    if ($package.entryManifests -isnot [array] -or
        ($package.kind -ne 'toolchain' -and !$package.entryManifests.Count)) {
        throw 'Invalid archive entryManifests.'
    }
    foreach ($path in $package.entryManifests) {
        if (!(Test-RelativePackagePath $path) -or $path -cnotmatch $prefix -or !$Archive.GetEntry($path)) {
            throw "Unsafe or missing archive manifest path '$path'."
        }
    }
    if ($PassThru) { return $package }
}

# A package domain describes the inventory. It never changes the native ID or version.
function Get-ProtocolLabPackageDomain {
    param([Parameter(Mandatory)]$Manifest)

    $names = $Manifest.PSObject.Properties.Name
    if ($names -cnotcontains 'schemaVersion' -or $Manifest.schemaVersion -isnot [string]) {
        throw 'Missing package schemaVersion.'
    }
    switch -CaseSensitive ($Manifest.schemaVersion) {
        'protocol-lab-package-v2' {
            if ($names -contains 'domain') { throw 'Package v2 cannot declare a domain.' }
            $domain = 'networking'
        }
        'protocol-lab-package-v3' {
            if ($names -cnotcontains 'domain' -or $Manifest.domain -isnot [string] -or
                $Manifest.domain -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_.:-]*\z') {
                throw 'Package v3 requires a domain token.'
            }
            $domain = $Manifest.domain
        }
        default { throw "Unsupported package schemaVersion '$($Manifest.schemaVersion)'." }
    }

    foreach ($group in 'providedImplementations', 'providedTestExecutors', 'providedScenarios', 'providedSuites') {
        if ($names -cnotcontains $group) { continue }
        foreach ($provided in $Manifest.$group) {
            if ($domain -cne 'networking' -and $provided.PSObject.Properties.Name -cnotcontains 'protocols') {
                continue
            }
            if ($provided.protocols -isnot [array] -or ($domain -ceq 'networking' -and !$provided.protocols.Count) -or
                @($provided.protocols | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count) {
                throw "$group protocols must be a string array and must be nonempty for networking."
            }
        }
    }
    return $domain
}
