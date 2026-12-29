# Puts the release together: VIbe-Together-<version>.zip and SHA256SUMS.txt in dist\. Needs the plugin
# (cargo build --release -p vibe-together) and the bundled parts (tools/build-parts.ps1).
#   powershell -File tools/package.ps1 [-Work work] [-Plugin target\release\vibe_together.dll]
param([string]$Work = 'work', [string]$Plugin = 'target\release\vibe_together.dll')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$Work = (Resolve-Path $Work).Path
$Plugin = (Resolve-Path $Plugin).Path
Set-Location $root
$version = [regex]::Match([IO.File]::ReadAllText("$root\Cargo.toml"), '(?m)^version\s*=\s*"([^"]+)"').Groups[1].Value
$name = "VIbe-Together-$version"
$stage = "$root\dist\$name"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
$dirs = 'plugins', 'scripts\vibe_together', 'ViceHook\scripts\vibe_together', 'ViceHook\scripts\lib', 'loaders\ViceHook', 'loaders\VISE',
  'licences\body-editor', 'licences\vi-mp', 'licences\vise', 'licences\vicehook'
foreach ($d in $dirs) { New-Item -ItemType Directory -Force "$stage\$d" | Out-Null }

# The mod itself is the same for both loaders; only the folders differ
foreach ($to in "$stage\plugins", "$stage\ViceHook") {
  Copy-Item $Plugin "$to\vibe-together.asi"
  Copy-Item -Recurse "$Work\out\editor\*" $to
  Copy-Item "$Work\out\vimp\*" $to
}
foreach ($to in "$stage\scripts", "$stage\ViceHook\scripts") {
  Copy-Item scripts\vibe_together.luau $to
  Copy-Item scripts\vibe_together\icon.png, scripts\vibe_together\Inter.ttf "$to\vibe_together\"
}
Copy-Item scripts\lib\*.luau "$stage\ViceHook\scripts\lib\"  # VISE has its own

# The loaders, as published
$x = "$Work\vicehook-release"
if (!(Test-Path "$x\NOTICE.md")) {
  New-Item -ItemType Directory -Force $x | Out-Null
  & "$env:SystemRoot\System32\tar.exe" -xf "$Work\ViceHook-0.37.0-windows-x64.zip" -C $x bin/ViceHook.dll bin/ViceLuau.asi LICENSE NOTICE.md
  if ($LASTEXITCODE) { throw 'the ViceHook release could not be opened' }
}
Copy-Item "$x\bin\ViceHook.dll", "$x\bin\ViceLuau.asi" "$stage\loaders\ViceHook\"
Copy-Item "$x\LICENSE", "$x\NOTICE.md" "$stage\licences\vicehook\"
Copy-Item "$Work\VISE-Runner-Bundle-1.2.1-windows-x64.zip" "$stage\loaders\VISE\"
Copy-Item "$Work\vise\LICENSE" "$stage\licences\vise\"

Copy-Item "$Work\editor\LICENSE", "$Work\editor\NOTICE*.md", body\modmee.patch, body\vibe_ext.inc "$stage\licences\body-editor\"
Copy-Item "$Work\vimp\LICENSE", "$Work\vimp\THIRD_PARTY.md", vimp\vimp-vibe.patch, vimp\vimp_vibe.inc "$stage\licences\vi-mp\"
Copy-Item -Recurse "$Work\vimp\third_party\licenses" "$stage\licences\vi-mp\"
Copy-Item LICENSE, NOTICE.md, README.md, plugin\assets\Inter-OFL.txt $stage
node tools\neutral.mjs fix "$stage\licences"
node tools\neutral.mjs check $stage
if ($LASTEXITCODE) { Write-Host 'the files above still hold a name: look at them before publishing' }

$zip = "$root\dist\$name.zip"
if (Test-Path $zip) { Remove-Item $zip }
Push-Location $stage
& "$env:SystemRoot\System32\tar.exe" -a -cf $zip *
$code = $LASTEXITCODE
Pop-Location
if ($code) { throw 'the zip could not be made' }
$sum = "$((Get-FileHash $zip -Algorithm SHA256).Hash.ToLower())  $name.zip`n"
[IO.File]::WriteAllText("$root\dist\SHA256SUMS.txt", $sum)
Write-Host "$zip`n$sum"
