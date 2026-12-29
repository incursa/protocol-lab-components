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
    param([IO.Compression.ZipArchive]$Archive)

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
}
