[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$ApkPath,

    [switch]$AllowUnsigned,

    [string]$ExpectedSha256 = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ExpectedPackage = 'org.logosworship.app'
$ExpectedLabel = 'LogosWorship'
$ExpectedAbi = 'arm64-v8a'
$ForbiddenAbis = @('armeabi-v7a', 'x86_64', 'armeabi', 'x86')
$DefaultSdkBuildToolsRoot = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { Join-Path $env:LOCALAPPDATA 'Android\Sdk\build-tools' } else { '' }

function Write-Info {
    param([string]$Message)
    Write-Host "[INFO] $Message"
}

function Write-Pass {
    param([string]$Message)
    Write-Host "[PASS] $Message"
}

function Fail {
    param([string]$Message)
    Write-Error "[FAIL] $Message"
    exit 1
}

function Normalize-Sha256 {
    param([string]$Value)
    return (($Value -replace '[\s:]', '').ToLowerInvariant())
}

function Invoke-NativeCapture {
    param(
        [string]$Executable,
        [string[]]$Arguments
    )

    $prevPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & $Executable @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevPreference
    }

    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($item in $raw) {
        if ($null -ne $item) {
            $text = $item.ToString()
            foreach ($part in ($text -split "\r?\n")) {
                $lines.Add($part)
            }
        }
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Lines    = $lines.ToArray()
        Text     = ($lines.ToArray() -join "`n")
    }
}

function Get-SortedVersionDirs {
    param([string]$ParentDir)

    $dirs = Get-ChildItem -LiteralPath $ParentDir -Directory
    $scored = foreach ($d in $dirs) {
        $verPart = ($d.Name -split '-')[0]
        $parsed = $null
        try {
            $parsed = [version]$verPart
        }
        catch {
            $parsed = [version]'0.0.0'
        }
        $isStable = if ($d.Name -match '-') { 0 } else { 1 }
        [pscustomobject]@{
            FullName = $d.FullName
            Version  = $parsed
            IsStable = $isStable
            Name     = $d.Name
        }
    }

    return ($scored | Sort-Object -Property Version, IsStable, Name -Descending)
}

function Test-ApkSigningBlock {
    param([string]$FilePath)

    $stream = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $fileLen = $stream.Length
        if ($fileLen -lt 22) {
            throw "APK file is too small to contain a valid ZIP EOCD record."
        }

        $readLen = [int][Math]::Min($fileLen, 65535 + 22)
        [void]$stream.Seek($fileLen - $readLen, [System.IO.SeekOrigin]::Begin)
        $tail = New-Object byte[] $readLen
        $bytesRead = $stream.Read($tail, 0, $readLen)
        if ($bytesRead -ne $readLen) {
            throw "Failed to read ZIP tail bytes."
        }

        $eocdOffset = -1
        for ($i = $readLen - 22; $i -ge 0; $i--) {
            if ($tail[$i] -eq 0x50 -and $tail[$i + 1] -eq 0x4B -and $tail[$i + 2] -eq 0x05 -and $tail[$i + 3] -eq 0x06) {
                $eocdOffset = $i
                break
            }
        }
        if ($eocdOffset -lt 0) {
            throw "ZIP EOCD signature (PK 05 06) not found."
        }

        $cdOffset = [System.BitConverter]::ToUInt32($tail, $eocdOffset + 16)
        if ($cdOffset -lt 24) {
            return $false
        }

        [void]$stream.Seek([int64]$cdOffset - 16, [System.IO.SeekOrigin]::Begin)
        $magicBytes = New-Object byte[] 16
        $magicRead = $stream.Read($magicBytes, 0, 16)
        if ($magicRead -ne 16) {
            throw "Failed to read bytes before ZIP Central Directory."
        }

        $magicStr = [System.Text.Encoding]::ASCII.GetString($magicBytes)
        return ($magicStr -eq 'APK Sig Block 42')
    }
    finally {
        $stream.Dispose()
    }
}

# --- Validate APK path ---
if (-not (Test-Path -LiteralPath $ApkPath -PathType Leaf)) {
    Fail "APK file not found: $ApkPath"
}
$ResolvedApkPath = (Resolve-Path -LiteralPath $ApkPath).Path

# --- Resolve expected SHA-256 ---
$HasExpectedArg = $PSBoundParameters.ContainsKey('ExpectedSha256')
$ResolvedExpectedSha256 = ''
if ($HasExpectedArg) {
    $ResolvedExpectedSha256 = Normalize-Sha256 $ExpectedSha256
    if ([string]::IsNullOrEmpty($ResolvedExpectedSha256)) {
        Fail "-ExpectedSha256 was provided but is empty after normalization."
    }
}
elseif (-not [string]::IsNullOrWhiteSpace($env:LOGOSWORSHIP_CERT_SHA256)) {
    $ResolvedExpectedSha256 = Normalize-Sha256 $env:LOGOSWORSHIP_CERT_SHA256
}

if (-not [string]::IsNullOrEmpty($ResolvedExpectedSha256) -and $ResolvedExpectedSha256 -notmatch '^[0-9a-f]{64}$') {
    Fail "Expected SHA-256 is not a valid 64-character hex string after normalization: $ResolvedExpectedSha256"
}

# --- Locate Android build-tools (apksigner.bat & aapt2.exe) ---
$ResolvedBuildTools = ''
$Aapt2Path = ''
$ApkSignerPath = ''

if (-not [string]::IsNullOrWhiteSpace($env:BUILD_TOOLS)) {
    if (-not (Test-Path -LiteralPath $env:BUILD_TOOLS -PathType Container)) {
        Fail "BUILD_TOOLS directory does not exist: $($env:BUILD_TOOLS)"
    }
    $candAapt2 = Join-Path $env:BUILD_TOOLS 'aapt2.exe'
    $candApkSigner = Join-Path $env:BUILD_TOOLS 'apksigner.bat'
    if (-not (Test-Path -LiteralPath $candAapt2 -PathType Leaf) -or -not (Test-Path -LiteralPath $candApkSigner -PathType Leaf)) {
        Fail "aapt2.exe or apksigner.bat not found in BUILD_TOOLS: $($env:BUILD_TOOLS)"
    }
    $ResolvedBuildTools = $env:BUILD_TOOLS
    $Aapt2Path = $candAapt2
    $ApkSignerPath = $candApkSigner
}
else {
    $buildToolsParents = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT)) {
        $buildToolsParents.Add((Join-Path $env:ANDROID_SDK_ROOT 'build-tools'))
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_HOME)) {
        $candidate = Join-Path $env:ANDROID_HOME 'build-tools'
        if (-not $buildToolsParents.Contains($candidate)) {
            $buildToolsParents.Add($candidate)
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($DefaultSdkBuildToolsRoot) -and -not $buildToolsParents.Contains($DefaultSdkBuildToolsRoot)) {
        $buildToolsParents.Add($DefaultSdkBuildToolsRoot)
    }

    foreach ($parent in $buildToolsParents) {
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            continue
        }
        foreach ($verDir in (Get-SortedVersionDirs -ParentDir $parent)) {
            $candAapt2 = Join-Path $verDir.FullName 'aapt2.exe'
            $candApkSigner = Join-Path $verDir.FullName 'apksigner.bat'
            if ((Test-Path -LiteralPath $candAapt2 -PathType Leaf) -and (Test-Path -LiteralPath $candApkSigner -PathType Leaf)) {
                $ResolvedBuildTools = $verDir.FullName
                $Aapt2Path = $candAapt2
                $ApkSignerPath = $candApkSigner
                break
            }
        }
        if (-not [string]::IsNullOrEmpty($ResolvedBuildTools)) {
            break
        }
    }

    if ([string]::IsNullOrEmpty($ResolvedBuildTools)) {
        Fail "No valid build-tools directory containing both aapt2.exe and apksigner.bat was found."
    }
}

Write-Info "Using build-tools: $ResolvedBuildTools"

# --- Parse version from ../pubspec.yaml ---
$PubspecPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'pubspec.yaml'
if (-not (Test-Path -LiteralPath $PubspecPath -PathType Leaf)) {
    Fail "pubspec.yaml not found at: $PubspecPath"
}

$VersionValue = $null
foreach ($line in (Get-Content -LiteralPath $PubspecPath)) {
    if ($line -match '^version:\s*(.+)$') {
        $val = $Matches[1]
        $val = $val -replace '\s+#.*$', ''
        $val = $val.Trim()
        $val = $val -replace '^["'']|["'']$', ''
        $VersionValue = $val.Trim()
        break
    }
}

if ([string]::IsNullOrEmpty($VersionValue)) {
    Fail "No 'version:' field found in $PubspecPath"
}

if ($VersionValue -notmatch '^([^+\s]+)\+([0-9]+)$') {
    Fail "Malformed version in pubspec.yaml: '$VersionValue' (expected '<name>+<code>')"
}

$ExpectedVersionName = $Matches[1]
$ExpectedVersionCode = $Matches[2]
Write-Info "Expected package: $ExpectedPackage (versionName='$ExpectedVersionName', versionCode='$ExpectedVersionCode')"

# --- Metadata verification via aapt2 ---
Write-Info "Inspecting APK badging with aapt2..."
$badging = Invoke-NativeCapture -Executable $Aapt2Path -Arguments @('dump', 'badging', $ResolvedApkPath)
if ($badging.ExitCode -ne 0) {
    Write-Host $badging.Text
    Fail "aapt2 dump badging failed with exit code $($badging.ExitCode)."
}

$expectedPkgPrefix = "package: name='$ExpectedPackage' versionCode='$ExpectedVersionCode' versionName='$ExpectedVersionName'"
$packageLine = $badging.Lines | Where-Object { $_ -like 'package: *' } | Select-Object -First 1
if (-not $packageLine) {
    Fail "No 'package:' line found in aapt2 badging output."
}
if ($packageLine -ne $expectedPkgPrefix -and -not $packageLine.StartsWith("$expectedPkgPrefix ")) {
    Fail "Package metadata mismatch. Expected prefix: [$expectedPkgPrefix], Actual: [$packageLine]"
}
Write-Pass "Package metadata matches: $expectedPkgPrefix"

$expectedLabelLine = "application-label:'$ExpectedLabel'"
if (-not ($badging.Lines | Where-Object { $_ -ceq $expectedLabelLine } | Select-Object -First 1)) {
    $actualLabel = $badging.Lines | Where-Object { $_ -like 'application-label:*' } | Select-Object -First 1
    if (-not $actualLabel) { $actualLabel = '<missing>' }
    Fail "Application label mismatch. Expected: [$expectedLabelLine], Actual: [$actualLabel]"
}
Write-Pass "Application label matches: $ExpectedLabel"

$nativeCodeLine = $badging.Lines | Where-Object { $_ -like 'native-code:*' } | Select-Object -First 1
if (-not $nativeCodeLine) {
    Fail "No 'native-code:' line found in aapt2 badging output."
}
$expectedNativeCodeLine = "native-code: '$ExpectedAbi'"
if ($nativeCodeLine -cne $expectedNativeCodeLine) {
    Fail "ABI mismatch in aapt2 badging. Expected: [$expectedNativeCodeLine], Actual: [$nativeCodeLine]"
}
Write-Pass "aapt2 native-code is exclusively '$ExpectedAbi'"

# --- Inspect APK zip entries for ABI and native libs ---
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipEntries = New-Object System.Collections.Generic.List[string]
$archive = [System.IO.Compression.ZipFile]::OpenRead($ResolvedApkPath)
try {
    foreach ($entry in $archive.Entries) {
        $zipEntries.Add(($entry.FullName -replace '\\', '/'))
    }
}
finally {
    $archive.Dispose()
}

foreach ($forbiddenAbi in $ForbiddenAbis) {
    $hit = $zipEntries | Where-Object { $_.StartsWith("lib/$forbiddenAbi/", [System.StringComparison]::Ordinal) } | Select-Object -First 1
    if ($hit) {
        Fail "Forbidden ABI directory found in APK: lib/$forbiddenAbi/"
    }
}

$unexpectedLib = $zipEntries | Where-Object {
    $_.StartsWith('lib/', [System.StringComparison]::Ordinal) -and
    -not $_.EndsWith('/') -and
    -not $_.StartsWith("lib/$ExpectedAbi/", [System.StringComparison]::Ordinal)
} | Select-Object -First 1
if ($unexpectedLib) {
    Fail "Unexpected native library outside lib/${ExpectedAbi}/: $unexpectedLib"
}

$flutterLib = "lib/$ExpectedAbi/libflutter.so"
$appLib = "lib/$ExpectedAbi/libapp.so"
if (-not ($zipEntries | Where-Object { $_ -ceq $flutterLib } | Select-Object -First 1)) {
    Fail "Missing Flutter engine library: $flutterLib"
}
if (-not ($zipEntries | Where-Object { $_ -ceq $appLib } | Select-Object -First 1)) {
    Fail "Missing Dart AOT library: $appLib"
}
Write-Pass "APK lib/ contains only '$ExpectedAbi' with libflutter.so and libapp.so"

# --- Signature verification ---
$verify = Invoke-NativeCapture -Executable $ApkSignerPath -Arguments @('verify', '--verbose', '--min-sdk-version', '23', '--print-certs', $ResolvedApkPath)

if ($AllowUnsigned) {
    Write-Info "Running in -AllowUnsigned mode: verifying APK has no signature."
    if ($verify.ExitCode -eq 0) {
        Write-Host $verify.Text
        Fail "Expected unsigned APK, but apksigner verify succeeded (debug or arbitrary signature present)."
    }

    if ($verify.Text -notmatch '(?i)DOES NOT VERIFY|Missing META-INF') {
        Write-Host $verify.Text
        Fail "apksigner failed, but output did not confirm unsigned state (expected 'DOES NOT VERIFY' or 'Missing META-INF')."
    }

    $sigMetaEntry = $zipEntries | Where-Object {
        $_ -match '(?i)^META-INF/([^/]+\.(RSA|DSA|EC|SF)|SIG-[^/]+)$'
    } | Select-Object -First 1
    if ($sigMetaEntry) {
        Fail "JAR signature entry found in supposedly unsigned APK: $sigMetaEntry"
    }

    $hasSigBlock = Test-ApkSigningBlock -FilePath $ResolvedApkPath
    if ($hasSigBlock) {
        Fail "APK Signing Block ('APK Sig Block 42') found in supposedly unsigned APK."
    }

    if (-not [string]::IsNullOrEmpty($ResolvedExpectedSha256)) {
        Write-Info "Skipping certificate SHA-256 comparison in -AllowUnsigned mode."
    }

    Write-Pass "APK is verified unsigned (metadata and ARM64 ABI checks passed)."
    exit 0
}

# Signed mode
if ($verify.ExitCode -ne 0) {
    Write-Host $verify.Text
    Fail "apksigner verify failed with exit code $($verify.ExitCode)."
}

$requiredSchemeLines = @(
    'Verified using v1 scheme (JAR signing): true',
    'Verified using v2 scheme (APK Signature Scheme v2): true',
    'Verified using v3 scheme (APK Signature Scheme v3): true'
)
foreach ($schemeLine in $requiredSchemeLines) {
    if (-not ($verify.Lines | Where-Object { $_ -ceq $schemeLine } | Select-Object -First 1)) {
        Write-Host $verify.Text
        Fail "Missing required signature scheme verification: [$schemeLine]"
    }
}
Write-Pass "Signature schemes v1, v2, and v3 are all verified true."

if (-not ($verify.Lines | Where-Object { $_ -ceq 'Number of signers: 1' } | Select-Object -First 1)) {
    Write-Host $verify.Text
    Fail "Expected exactly 'Number of signers: 1'."
}
if ($verify.Lines | Where-Object { $_ -match '^Signer #2\b' } | Select-Object -First 1) {
    Write-Host $verify.Text
    Fail "Unexpected Signer #2 detected."
}
if ($verify.Text -match '(?i)proof-of-rotation') {
    Write-Host $verify.Text
    Fail "Unexpected proof-of-rotation lineage detected."
}
if ($verify.Text -match '(?i)CN\s*=\s*Android Debug') {
    Write-Host $verify.Text
    Fail "APK is signed with Android Debug certificate (forbidden)."
}
Write-Pass "Single signer verified; no Signer #2, proof-of-rotation, or Android Debug CN."

$signerDn = $verify.Lines | Where-Object { $_ -match '^(Signer #1|V[0-9.]+ Signer:) certificate DN:' } | Select-Object -First 1
if ($signerDn) {
    Write-Info $signerDn
}

$shaLines = @($verify.Lines | Where-Object { $_ -match '^(Signer #1|V[0-9.]+ Signer:) certificate SHA-256 digest:\s*(.+)$' })
if ($shaLines.Count -ne 1) {
    Write-Host $verify.Text
    Fail "Expected exactly 1 certificate SHA-256 digest line from apksigner output, found $($shaLines.Count)."
}
$null = $shaLines[0] -match '^(Signer #1|V[0-9.]+ Signer:) certificate SHA-256 digest:\s*(.+)$'
$actualSha256 = Normalize-Sha256 $Matches[2]
if ($actualSha256 -notmatch '^[0-9a-f]{64}$') {
    Fail "Extracted certificate SHA-256 is invalid: $actualSha256"
}

Write-Info "Certificate SHA-256: $actualSha256"

if (-not [string]::IsNullOrEmpty($ResolvedExpectedSha256)) {
    if ($actualSha256 -cne $ResolvedExpectedSha256) {
        Fail "Certificate SHA-256 mismatch. Expected: $ResolvedExpectedSha256, Actual: $actualSha256"
    }
    Write-Pass "Certificate SHA-256 matches expected value."
}
else {
    Write-Info "No expected SHA-256 provided (-ExpectedSha256 or LOGOSWORSHIP_CERT_SHA256); fingerprint printed only."
}

Write-Pass "APK verification succeeded: $ResolvedApkPath"
