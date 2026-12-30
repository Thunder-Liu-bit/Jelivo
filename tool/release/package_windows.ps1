# Run after flutter build windows --release --dart-define=KELIVO_NO_IMPELLER=true|false.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Output,
  [string]$Compiler = 'ISCC.exe',
  [switch]$NoImpeller
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
$release = Join-Path $repo 'build\windows\x64\runner\Release'
$versionLine = Select-String -LiteralPath "$repo\pubspec.yaml" -Pattern '^version: (\d+\.\d+\.\d+)\+(\d+)$'
if (!$versionLine) { throw 'Expected a stable semantic version and build number' }
$version = $versionLine.Matches[0].Groups[1].Value
$build = $versionLine.Matches[0].Groups[2].Value
$suffix = if ($NoImpeller) { '-NoImpeller' } else { '' }
$expected = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(
    'KELIVO_NO_IMPELLER=' + $NoImpeller.IsPresent.ToString().ToLowerInvariant()))
if (!(Select-String -LiteralPath "$repo\windows\flutter\ephemeral\generated_config.cmake" -SimpleMatch $expected)) {
  throw 'Build and package renderer differ. Rebuild with the matching --dart-define.'
}
$compiled = Get-Content -LiteralPath "$repo\build\windows\x64\runner\jelivo.vcxproj" -Raw
if ($compiled.Contains('JELIVO_NO_IMPELLER') -ne $NoImpeller.IsPresent) {
  throw 'Native renderer and Dart build do not match'
}
$exe = Get-Item -LiteralPath "$release\jelivo.exe"
if ($exe.VersionInfo.ProductName -ne 'Jelivo' -or $exe.VersionInfo.FileVersion -notlike "$version*") {
  throw 'Jelivo Windows version information does not match pubspec.yaml'
}
$null = New-Item -ItemType Directory -Path $Output -Force
$Output = (Resolve-Path -LiteralPath $Output).Path
$bundle = Join-Path $repo ("build\jelivo-" + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $bundle
Copy-Item -LiteralPath $exe.FullName -Destination $bundle
Get-ChildItem -LiteralPath $release -File -Filter '*.dll' | Copy-Item -Destination $bundle
Copy-Item -LiteralPath "$release\data" -Destination $bundle -Recurse
foreach ($required in @('flutter_windows.dll','msvcp140.dll','vcruntime140.dll','data\app.so','data\flutter_assets\assets\jelivo-wechat.png')) {
  if (!(Test-Path -LiteralPath (Join-Path $bundle $required) -PathType Leaf)) { throw "Missing $required" }
}
$zip = Join-Path $Output "Jelivo_windows_$version+$build$suffix.zip"
if (Test-Path -LiteralPath $zip) { throw "Choose a new output folder. $zip already exists." }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zip)
& $Compiler "/DVersion=$version" "/DBuild=$build" "/DSuffix=$suffix" "/DBundle=$bundle" "/DOutput=$Output" "$PSScriptRoot\jelivo.iss"
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE" }
Write-Output "Jelivo $version+$build$suffix packaged from $bundle"
