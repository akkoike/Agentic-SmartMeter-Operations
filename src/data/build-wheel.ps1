<#
.SYNOPSIS
  Builds the ama17-data wheel (pure Python, no dependencies) into src/data/dist (T-63, 04 D-66 (c)①).

.DESCRIPTION
  -Verify additionally checks the wheel on its own, for each Python version in -Python
  (Fabric Spark Runtime 1.3 = 3.11, Runtime 2.0 = 3.13):
    1. creates a clean virtual environment under .data/wheel-test/py<ver> with uv (uv downloads the interpreter
       to the user profile if it is missing) and installs only the wheel plus the test tools,
    2. runs tests/unit/data and tests/unit/mock against the installed wheel (AMA17_DATA_FROM_WHEEL=1),
    3. generates a small dataset with the wheel and with src/data and requires byte-identical manifest.json files.
  Nothing is deployed to Azure.

.EXAMPLE
  .\src\data\build-wheel.ps1 -Verify
#>
[CmdletBinding()]
param(
    [switch]$Verify,
    [string[]]$Python = @('3.11', '3.13')
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$devPython = Join-Path $repo '.venv\Scripts\python.exe'
$dist = Join-Path $PSScriptRoot 'dist'

function Invoke-Checked([string]$exe, [string[]]$arguments) {
    & $exe @arguments
    if ($LASTEXITCODE -ne 0) { throw "$exe $($arguments -join ' ') failed with exit code $LASTEXITCODE" }
}

$version = (& $devPython -c "import sys; sys.path.insert(0, r'$PSScriptRoot'); import ama17_data; print(ama17_data.__version__)").Trim()
if ($LASTEXITCODE -ne 0) { throw 'cannot read ama17_data.__version__' }
New-Item -ItemType Directory -Force $dist | Out-Null
Get-ChildItem $dist -Filter "ama17_data-$version-*.whl" | Remove-Item
Invoke-Checked $devPython @('-m', 'pip', 'wheel', '--no-deps', '--quiet', '--disable-pip-version-check', '--wheel-dir', $dist, $PSScriptRoot)
Remove-Item -Recurse -Force (Join-Path $PSScriptRoot 'build'), (Join-Path $PSScriptRoot 'ama17_data.egg-info') -ErrorAction SilentlyContinue
$wheel = Get-ChildItem $dist -Filter "ama17_data-$version-py3-none-any.whl" | Select-Object -First 1
if (-not $wheel) { throw "expected ama17_data-$version-py3-none-any.whl in $dist" }
$sha = (Get-FileHash $wheel.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "wheel: $($wheel.Name) ($($wheel.Length) bytes, sha256 $sha)"
if (-not $Verify) { return }

$uv = Get-Command uv -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $uv) { $uv = Join-Path $repo '.venv\Scripts\uv.exe' }
if (-not (Test-Path $uv)) { throw 'uv not found: .venv\Scripts\python -m pip install -r requirements-dev.txt' }

$work = Join-Path $repo '.data\wheel-test'
$small = @('generate', '--days', '1', '--feeders', '1', '--transformers-per-feeder', '2', '--meters-per-transformer', '10')
$env:PYTHONPATH = $PSScriptRoot
try {
    Invoke-Checked $devPython (@('-m', 'ama17_data') + $small + @('--out', (Join-Path $work 'src-out'))) | Out-Null
} finally { Remove-Item Env:PYTHONPATH }
$srcManifest = Get-FileHash (Join-Path $work 'src-out\manifest.json') -Algorithm SHA256

$results = @()
foreach ($ver in $Python) {
    $venv = Join-Path $work "py$($ver -replace '\.', '')"
    Invoke-Checked $uv @('venv', '--quiet', '--clear', '--python', $ver, $venv)
    $py = Join-Path $venv 'Scripts\python.exe'
    # pip (not uv) fetches the test tools: uv's TLS fails behind this network's proxy, pip uses the system certificates.
    Invoke-Checked $py @('-m', 'ensurepip', '--default-pip') | Out-Null
    Invoke-Checked $py @('-m', 'pip', 'install', '--quiet', '--disable-pip-version-check', $wheel.FullName,
        'pytest>=8.3,<9', 'pyyaml>=6,<7', 'fastapi>=0.115,<1', 'python-multipart>=0.0.12,<1', 'httpx>=0.27,<1')
    $actual = (& $py -c 'import sys, ama17_data; print(sys.version.split()[0], ama17_data.__version__, ama17_data.__file__)').Trim()
    Write-Host "py$ver -> $actual"
    $env:AMA17_DATA_FROM_WHEEL = '1'
    try {
        Push-Location $repo
        Invoke-Checked $py @('-m', 'pytest', '-q', '-p', 'no:cacheprovider', 'tests/unit/data', 'tests/unit/mock')
    } finally { Pop-Location; Remove-Item Env:AMA17_DATA_FROM_WHEEL }
    $out = Join-Path $work "py$($ver -replace '\.', '')-out"
    Invoke-Checked $py (@('-m', 'ama17_data') + $small + @('--out', $out)) | Out-Null
    $wheelManifest = Get-FileHash (Join-Path $out 'manifest.json') -Algorithm SHA256
    if ($wheelManifest.Hash -ne $srcManifest.Hash) { throw "manifest from the wheel on $ver differs from src/data" }
    $results += [pscustomobject]@{ Python = $ver; Version = $version; Tests = 'passed'; ManifestSha256 = $wheelManifest.Hash.ToLowerInvariant() }
}
$results | Format-Table -AutoSize
Write-Host "src/data manifest sha256: $($srcManifest.Hash.ToLowerInvariant()) (identical on every Python above)"
