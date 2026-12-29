[CmdletBinding()]
param([switch]$SelfTest)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fixtures = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
foreach ($line in [IO.File]::ReadLines((Join-Path $root 'docs/test-keys.sha256'))) {
    if ($line -cnotmatch '^([a-f0-9]{64})  ((?:executors|implementations)/[\w-]+/(?:docker/)?certs/[\w-]+\.pem)$') {
        throw 'Malformed test key inventory.'
    }
    $fixtures.Add($Matches[2], $Matches[1])
}

# Qualified references must point to a reviewed public repository.
$public = 'protocol-lab|protocol-lab-components|contributor-agreement-action'

# For standalone slugs, compare the SHA-256 of the complete lowercase UTF-8
# token. Matching whole tokens keeps longer public schema identifiers valid.
$restrictedSlugs = @(
    '02c367cb97400b5913ef9aaee62666bc8eccb4541eedb5cd68c0f519b463fbbc'
    '4c17819021e9d1471848b68667a9a66e915785b26434387fc5d792eb6c69dbe4'
    '69267a0e11e221098ac8b100a5dc39933626cb7eee317551b7556271f002f1a8'
    'fe6e5add217489ad3b7dae7edf2aa6c735317399f851a1d3ac6e6aea714e1e68'
)
$slugPattern = [regex]'\b[a-zA-Z0-9]+(?:-[a-zA-Z0-9]+)+\b'
$slugCache = @{}

$rules = [ordered]@{
    'local path' = '(?<![\w%])[a-z]:[\\/]|(?<![\w/])/(?:home|Users|root|workspace|workspaces|mnt|private|shared)/|(?<!\w)\.(?:worktrees|artifacts)[\\/]|\\\\[a-z0-9.-]+\\(?:shares?|users|src|builds?)\\|\b[\w-]+[\\/]artifacts[\\/](?:runs|[\w-]*(?:clean|evidence))'
    'worker name' = '\b(?:worker|runner|sut|load)(?:-[a-z]+)*-?\d{1,4}\b'
    'private IPv4' = '(?<![\d.])(?:10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])|192\.168|169\.254|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))(?:\.\d{1,3}){2}(?!\d)'
    'private IPv6' = '(?<![\da-f])(?:f[cd][\da-f]{2}|fe[89ab][\da-f]):(?:[\da-f]{0,4}:)'
    'task reference' = '\b(?:[a-z0-9-]+\.)*clickup\.com\b|\b(?:cu[-#]|clickup[:/#_\s-]+(?:task[:/#_\s-]+)?)[a-z0-9-]{5,}\b|\b86[a-z0-9]{7}\b'
    'repository' = "\bincursa[\\/](?!(?:$public)(?:\.git)?(?![\w.-]))[\w.-]+"
    'credential' = '(?:(?:password|passwd|api[_-]?key|access[_-]?token|auth[_-]?token|secret|private[_-]?key)|\btoken)["'']?\s*(?::=|[:=])\s*["'']?(?!null\b|false\b|true\b)[\w+/.-]{6,}(?![\w+/.(\-])|(?:password|token|secret)[\w]*:-[a-z0-9_./+!-]{4,}|\bsecret\s+["''][a-z0-9+/=]{8,}|://[^\s/:@]+:[^\s/@";]+@|\bbearer\s+[\w.-]{10,}'
    'provider token' = '\b(?:gh[pousr]_[a-z0-9]{30,}|github_pat_[\w]{30,}|(?:AKIA|ASIA)[A-Z0-9]{16}|xox[baprs]-[\w-]{12,}|sk-(?:proj-)?[\w-]{20,})\b'
    'private key' = '-----BEGIN (?:[A-Z0-9-]+ )*PRIVATE KEY(?: BLOCK)?-----'
}
foreach ($name in @($rules.Keys)) {
    $rules[$name] = [regex]::new($rules[$name], 'IgnoreCase, CultureInvariant, Multiline', [TimeSpan]::FromSeconds(3))
}

function Test-Content([string]$Path, [string]$Content, [string]$Digest) {
    foreach ($candidate in $slugPattern.Matches($Content)) {
        $slug = $candidate.Value.ToLowerInvariant()
        if (-not $slugCache.ContainsKey($slug)) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($slug)
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
            $slugCache[$slug] = $hash -in $restrictedSlugs
        }
        if ($slugCache[$slug]) {
            $number = 1 + [regex]::Count($Content.Substring(0, $candidate.Index), "\n")
            [pscustomobject]@{ Rule = 'repository'; Line = $number }
            break
        }
    }
    foreach ($rule in $rules.GetEnumerator()) {
        $hit = $rule.Value.Match($Content)
        if (-not $hit.Success) { continue }
        if ($rule.Key -eq 'private key' -and $fixtures.ContainsKey($Path) -and $fixtures[$Path] -eq $Digest) { continue }
        $number = 1 + [regex]::Count($Content.Substring(0, $hit.Index), "\n")
        [pscustomobject]@{ Rule = $rule.Key; Line = $number }
    }
}

if ($SelfTest) {
    # Assemble synthetic failures so this file is subject to the same rules.
    # Synthetic standalone slug, enabled only in the self-test process.
    $restrictedSlugs += '9aa1d071e16dffc720cf82ca2e25339adec70591315dddfee0d48cca9a6177bd'
    $bad = @{
        'local path' = @(('X:' + '\Users\example\src'), ('/' + 'home/example/src'), ('.' + 'artifacts/runs/run'))
        'worker name' = @('worker-' + 'example-42')
        'private IPv4' = @((10,1,2,3 -join '.'), (172,31,2,3 -join '.'), (192,168,2,3 -join '.'))
        'private IPv6' = @('fd00' + '::42')
        'task reference' = @(('CU-' + 'example'), ('86' + 'example'), ('app.clickup' + '.com/t/example'))
        'repository' = @(('incursa' + '/example-restricted'), 'Sample-Hidden-Project', 'ref/sample-hidden-project.git')
        'credential' = @(('admin_password=' + 'example'), ('token: "' + 'example"'), ('PASSWORD:-' + 'example'))
        'provider token' = @('ghp_' + ('x' * 36))
        'private key' = @('-----BEGIN ' + 'OPENSSH PRIVATE KEY-----')
    }
    foreach ($name in $rules.Keys) {
        if (-not $bad[$name]) { throw "Missing self-test for $name" }
        foreach ($sample in $bad[$name]) {
            if ($name -notin @(Test-Content 'sample' $sample '').Rule) { throw "Missed $name self-test" }
        }
    }
    $safe = '127.0.0.1 ::1 0.0.0.0 192.0.2.1 198.51.100.2 203.0.113.3 2001:db8::1 artifacts/packages/ incursa/protocol-lab incursa/protocol-lab-components.git protocol-lab.internal.json sample-hidden-project-schema'
    if (Test-Content 'sample' $safe '') { throw 'Unexpected match on public inputs.' }
    $path = @($fixtures.Keys)[0]
    $header = $bad['private key'][0]
    if ((Test-Content $path $header $fixtures[$path]) -or
        -not (Test-Content $path $header 'changed') -or
        -not (Test-Content 'copy.pem' $header $fixtures[$path])) { throw 'Fixture exception failed.' }
    Write-Host 'Public boundary self-tests passed.'
    return
}

$tracked = (git -C $root ls-files -z --cached) -join [char]10
if ($LASTEXITCODE -ne 0 -or -not $tracked) { throw 'Unable to enumerate tracked files.' }
$paths = $tracked.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)
$failures = 0
foreach ($path in $paths) {
    $file = Join-Path $root $path
    if ((Test-Content '' $path '') -or $path -match '[\r\n]' -or [IO.File]::ResolveLinkTarget($file, $false)) {
        Write-Warning 'Disallowed tracked path or symlink (name withheld).'
        $failures++
        continue
    }
    $digest = ''
    if ($fixtures.ContainsKey($path)) {
        $digest = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        if ($digest -ne $fixtures[$path]) {
            Write-Warning "$path - changed test fixture"
            $failures++
        }
    }
    $content = [IO.File]::ReadAllText($file)
    foreach ($finding in (Test-Content $path $content $digest)) {
        Write-Warning "$path($($finding.Line)) - $($finding.Rule)"
        $failures++
    }
}
foreach ($path in $fixtures.Keys) {
    if ($path -cnotin $paths) { throw "Untracked test fixture in inventory." }
}
if ($failures) { throw "Public boundary check failed with $failures finding(s)." }
Write-Host "Public boundary check passed for $($paths.Count) tracked files."
