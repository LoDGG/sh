param([switch]$Shaders,[switch]$PerformanceOnly)
$ErrorActionPreference='Stop'
if ($Shaders -and $PerformanceOnly) { throw 'Choose one profile.' }
$flavour=if($Shaders){'Shaders'}elseif($PerformanceOnly){'Performance'}else{'Leger'}
$game='26.4.1'
$download=Join-Path $env:USERPROFILE 'Downloads'
if (!(Test-Path $download)) {$download=$env:USERPROFILE}
$pack=Join-Path $download "Aventure-a-deux-$game-$flavour.mrpack"
$root=Join-Path $env:APPDATA 'MinecraftVanillaPlus'
New-Item -ItemType Directory -Force -Path $root | Out-Null
$target=Join-Path $root "$game-$flavour"
$stage=Join-Path $root ([guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $stage | Out-Null
try {
  $generator=Join-Path $stage 'generator.ps1'
  Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/LoDGG/sh/99a7994b035ad292eab7715ec3138d15e0342c10/minecraft/create-client-pack.ps1' -OutFile $generator
  & $generator -Shaders:$Shaders -PerformanceOnly:$PerformanceOnly
  Remove-Item -LiteralPath $generator
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $zip=[IO.Compression.ZipFile]::OpenRead($pack)
  try {
    $reader=New-Object IO.StreamReader($zip.GetEntry('modrinth.index.json').Open())
    try {$index=$reader.ReadToEnd() | ConvertFrom-Json} finally {$reader.Dispose()}
  } finally {$zip.Dispose()}
  if ($index.dependencies.minecraft -ne $game -or !$index.dependencies.'fabric-loader') {throw 'Invalid pack version'}
  foreach($f in $index.files){
    if($f.path -notmatch '^(mods|resourcepacks|shaderpacks)/[^/\\:]+$' -or $f.path -match '/\.\.?$'){throw 'Unsafe path'}
    $url=[uri]$f.downloads[0]
    if($url.Scheme -ne 'https' -or $url.Host -ne 'cdn.modrinth.com'){throw 'Unexpected download host'}
    $dest=Join-Path $stage $f.path
    New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $dest -TimeoutSec 180
    if((Get-FileHash -LiteralPath $dest -Algorithm SHA512).Hash -ne $f.hashes.sha512){throw "Hash mismatch: $($f.path)"}
    Write-Host "Verified: $($f.path)"
  }
  $index | ConvertTo-Json -Depth 20 | Set-Content -Encoding UTF8 (Join-Path $stage 'pack-manifest.json')
  if(Test-Path $target){throw "Instance already exists: $target. Rename it before reinstalling; saves are not overwritten."}
  Move-Item -LiteralPath $stage -Destination $target
  Write-Host "Game directory: $target"
  Write-Host "Minecraft: $game / Fabric loader: $($index.dependencies.'fabric-loader')"
  Write-Host 'In SKlauncher create a Fabric installation with these versions and set its game directory to the path above.'
  Set-Clipboard -Value $target
  Write-Host 'Game directory copied to clipboard.'
} finally {if(Test-Path $stage){Remove-Item -LiteralPath $stage -Recurse -Force}}
