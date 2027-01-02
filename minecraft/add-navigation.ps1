param([string]$GameDir)
$ErrorActionPreference='Stop'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$root=Join-Path $env:APPDATA 'MinecraftVanillaPlus'
if ($GameDir) {$dirs=@(Get-Item -LiteralPath $GameDir)} else {$dirs=@(Get-ChildItem -LiteralPath $root -Directory | Where-Object {$_.Name -like '26.4.1-*' -and (Test-Path (Join-Path $_.FullName 'mods'))})}
if (!$dirs.Count) {throw 'No existing instance found. Specify -GameDir.'}
# Exact artifacts checked against the Modrinth API and Fabric metadata.
# No runtime dependency selection and no Forge/NeoForge downloads.
if (Get-Process -Name 'java','javaw' -ErrorAction SilentlyContinue) {throw 'Close Minecraft and Java-based launchers first.'}
foreach ($dir in $dirs) {
 if (-not (Test-Path -LiteralPath (Join-Path $dir.FullName 'mods') -PathType Container)) {throw "Missing mods directory: $($dir.FullName)"}
}
$files=@{
 'fabric-api' = [pscustomobject]@{filename='fabric-api-0.170.1+26.4.1.jar';url='https://cdn.modrinth.com/data/P7dR8mSH/versions/PBs6hru1/fabric-api-0.170.1%2B26.4.1.jar';hashes=@{sha512='376b56e67cd1fba6d07580b5fe905e7a8ae9b624aa19ea5014cee05e077c72153f50a03b6c23dc8f3f28069c86418260149201a787eb21a7aed4c07852d0f5f4'}}
 'logical_zoom' = [pscustomobject]@{filename='logical_zoom-0.0.38.jar';url='https://cdn.modrinth.com/data/8bOImuGU/versions/nx7m9CXg/logical_zoom-0.0.38.jar';hashes=@{sha512='8203c2cae3305eb625d1efa3120ebd06b46e96aa88d283ce215c49676524417ac8fe22a615373878e58b5d2778228cb00fc8eae3980a0b5e5572a1b2e7ebab12'}}
 'xaerominimap' = [pscustomobject]@{filename='xaerominimap-fabric-26.4.1-26.6.8.jar';url='https://cdn.modrinth.com/data/1bokaNcj/versions/FIBAGeKL/xaerominimap-fabric-26.4.1-26.6.8.jar';hashes=@{sha512='d61f846575868bae883afd2b16d12843b18e6c345381558a3263448c48c7a8897b3195db582728cbee011e28400d6a2811dd80a588fa689e2d617e9fe777290a'}}
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$stage=Join-Path $env:TEMP ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $stage | Out-Null
try {
 foreach ($f in $files.Values) {
 $p=Join-Path $stage $f.filename
 Invoke-WebRequest -UseBasicParsing -Uri $f.url -OutFile $p -TimeoutSec 120
 if ((Get-FileHash $p -Algorithm SHA512).Hash -ne $f.hashes.sha512) {throw 'Hash mismatch'}
 }
 function Get-ModId($path) {
 $z=[IO.Compression.ZipFile]::OpenRead($path)
 try {$e=$z.GetEntry('fabric.mod.json'); if ($e) {$r=[IO.StreamReader]::new($e.Open()); try {($r.ReadToEnd() | ConvertFrom-Json).id} finally {$r.Dispose()}}} finally {$z.Dispose()}
 }
 $undo=New-Object 'System.Collections.Generic.List[string]'
 $backups=@{}
 try {
 foreach ($dir in $dirs) {
 $mods=Join-Path $dir.FullName 'mods'
 $existing=@(Get-ChildItem $mods -Filter '*.jar' | ForEach-Object { [pscustomobject]@{File=$_;Id=(Get-ModId $_.FullName)}})
 foreach ($idExpected in $files.Keys) {
 $f=$files[$idExpected]
 $p=Join-Path $stage $f.filename
 $id=Get-ModId $p
 if ($id -ne $idExpected) {throw "Unexpected Fabric metadata: $p"}
 if ($id -eq 'logical_zoom' -and $existing.Id -contains 'zoomify') {Write-Host 'Keeping installed Zoomify'; continue}
 if ($existing.Id -contains $id) {Write-Host "Keeping existing $id (compatibility not guaranteed)"; continue}
 if (Test-Path (Join-Path $mods $f.filename)) {throw 'Filename collision'}
 $undo.Add((Join-Path $mods $f.filename))
 Copy-Item -LiteralPath $p -Destination $mods
 }
 $config=Join-Path $dir.FullName 'config'
 New-Item -ItemType Directory -Force $config | Out-Null
 $cfg=Join-Path $config 'xaerominimap.txt'
 $lines=@()
 if (Test-Path $cfg) {$bak=Join-Path $stage ([guid]::NewGuid().ToString()); Copy-Item $cfg $bak; $backups[$cfg]=$bak; $lines=@(Get-Content $cfg)} else {$undo.Add($cfg)}
 $settings=@{minimap='false';entityRadar='false';deathpoints='true';showIngameWaypoints='true';showWaypoints='true';oldDeathpoints='false'}
 foreach ($key in $settings.Keys) {$lines=@($lines | Where-Object {$_ -notmatch ('^'+[regex]::Escape($key)+':')}); $lines+= "${key}:$($settings[$key])"}
 [IO.File]::WriteAllLines($cfg,[string[]]$lines,[Text.UTF8Encoding]::new($false))
 Write-Host "Updated $($dir.FullName)"
 }
 } catch {foreach ($p in $undo) {if (Test-Path -LiteralPath $p) {Remove-Item -LiteralPath $p -Force}}; foreach ($p in $backups.Keys) {Copy-Item -LiteralPath $backups[$p] -Destination $p -Force}; throw}
} finally {Remove-Item -LiteralPath $stage -Recurse -Force}
Write-Host 'Zoom: C. Waypoints: B / U. Settings: Y. Check that the minimap and entity radar are disabled, and deathpoints and in-game waypoints enabled.'
