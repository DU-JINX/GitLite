[CmdletBinding()]
param(
    [string]$DotnetPath = "",
    [string]$RuntimeIdentifier = "win-x64"
)

$ErrorActionPreference = "Stop"
$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$projectPath = Join-Path $repositoryRoot "Windows\GitLite.Windows\GitLite.Windows.csproj"
$publishDirectory = Join-Path $repositoryRoot "dist\$RuntimeIdentifier"
$archivePath = Join-Path $repositoryRoot "dist\GitLite-Windows-x64.zip"

if ([string]::IsNullOrWhiteSpace($DotnetPath)) {
    $dotnetCommand = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($null -ne $dotnetCommand) {
        $DotnetPath = $dotnetCommand.Source
    } else {
        $standardDotnetPath = Join-Path $env:ProgramFiles "dotnet\dotnet.exe"
        if (Test-Path -LiteralPath $standardDotnetPath) {
            $DotnetPath = $standardDotnetPath
        }
    }
}
if ([string]::IsNullOrWhiteSpace($DotnetPath) -or -not (Test-Path -LiteralPath $DotnetPath)) {
    throw "The .NET 8 SDK was not found. Install it or pass -DotnetPath."
}

$resolvedPublishDirectory = [System.IO.Path]::GetFullPath($publishDirectory)
$resolvedDistDirectory = [System.IO.Path]::GetFullPath((Join-Path $repositoryRoot "dist"))
if (-not $resolvedPublishDirectory.StartsWith($resolvedDistDirectory, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to clean a path outside the repository dist directory: $resolvedPublishDirectory"
}

if (Test-Path -LiteralPath $publishDirectory) {
    Remove-Item -LiteralPath $publishDirectory -Recurse -Force
}
if (Test-Path -LiteralPath $archivePath) {
    Remove-Item -LiteralPath $archivePath -Force
}
New-Item -ItemType Directory -Force -Path $publishDirectory | Out-Null

& $DotnetPath publish $projectPath `
    --configuration Release `
    --runtime $RuntimeIdentifier `
    --self-contained true `
    --output $publishDirectory `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:EnableCompressionInSingleFile=true `
    -p:DebugType=None
if ($LASTEXITCODE -ne 0) {
    throw "The Windows release build failed with exit code $LASTEXITCODE."
}

Copy-Item -LiteralPath (Join-Path $repositoryRoot "README.md") -Destination $publishDirectory
Compress-Archive -Path (Join-Path $publishDirectory "*") -DestinationPath $archivePath -CompressionLevel Optimal

$temporaryVerifyDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ("GitLite-verify-" + [Guid]::NewGuid().ToString("N"))
try {
    Expand-Archive -LiteralPath $archivePath -DestinationPath $temporaryVerifyDirectory
    $executablePath = Join-Path $temporaryVerifyDirectory "GitLite.exe"
    if (-not (Test-Path -LiteralPath $executablePath)) {
        throw "The Windows archive is missing GitLite.exe."
    }
} finally {
    if (Test-Path -LiteralPath $temporaryVerifyDirectory) {
        $resolvedTemporaryDirectory = [System.IO.Path]::GetFullPath($temporaryVerifyDirectory)
        $resolvedSystemTemporaryRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
        if ($resolvedTemporaryDirectory.StartsWith($resolvedSystemTemporaryRoot, [System.StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedTemporaryDirectory).StartsWith("GitLite-verify-")) {
            Remove-Item -LiteralPath $resolvedTemporaryDirectory -Recurse -Force
        }
    }
}

Write-Output $archivePath
