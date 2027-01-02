param([string]$GameDir)
$ErrorActionPreference='Stop'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$root=Join-Path $env:APPDATA 'MinecraftVanillaPlus'
if ($GameDir) {$dirs=@(Get-Item -LiteralPath $GameDir)} else {$dirs=@(Get-ChildItem -LiteralPath $root -Directory | Where-Object {$_.Name -like '26.4.1-*' -and (Test-Path (Join-Path $_.FullName 'mods'))})}
if (!$dirs.Count) {throw 'No existing instance found. Specify -GameDir.'}
$headers=@{'User-Agent'='VanillaPlusNavigation/1.0'}
$filter='?loaders=%5B%22fabric%22%5D&game_versions=%5B%2226.4.1%22%5D'
$seen=@{}
if (Get-Process -Name 'java','javaw' -ErrorAction SilentlyContinue) {throw 'Close Minecraft and launchers first.'}
$files=@{}
function Resolve-Mod([string]$Project,[string]$Version='') {
 if ($seen.ContainsKey($Project)) {if ($Version -and $seen[$Project] -ne $Version) {throw "Conflicting dependency: $Project"}; return}
 if ($Version) {$v=Invoke-RestMethod -Headers $headers -Uri "https://api.modrinth.com/v2/version/$Version"} else {
 $rows=Invoke-RestMethod -Headers $headers -Uri "https://api.modrinth.com/v2/project/$Project/version$filter"
 $v=$rows | Where-Object {$_.version_type -eq 'release'} | Select-Object -First 1
 }
 if (!$v -or $v.game_versions -notcontains '26.4.1' -or $v.loaders -notcontains 'fabric') {throw "No compatible release: $Project"}
 $seen[$Project]=$v.id
 $seen[$v.project_id]=$v.id
 foreach ($d in $v.dependencies) {if ($d.dependency_type -eq 'required') {if (!$d.project_id) {throw 'Unresolved dependency'}; Resolve-Mod $d.project_id $d.version_id}}
 $f=$v.files | Where-Object {$_.primary} | Select-Object -First 1
 if (!$f) {$f=$v.files | Select-Object -First 1}
 if ($f.filename -notmatch '^[^/\\:]+[.]jar$' -or ([uri]$f.url).Host -ne 'cdn.modrinth.com' -or $f.hashes.sha512 -notmatch '^[a-f0-9]{128}$') {throw 'Invalid download'}
 $files[$v.project_id]=$f
}
Resolve-Mod 'zoomify'
Resolve-Mod 'xaeros-minimap'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$stage=Join-Path $env:TEMP ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $stage | Out-Null
try {
 foreach ($f in $files.Values) {
 $p=Join-Path $stage $f.filename
 Invoke-WebRequest -UseBasicParsing -Uri $f.url -OutFile $p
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
 foreach ($f in $files.Values) {
 $p=Join-Path $stage $f.filename
 $id=Get-ModId $p
 if (!$id) {throw "Missing Fabric metadata: $p"}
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
Write-Host 'Zoom: C. Waypoints: B / U. Settings: Y. Verify radar is disabled in settings.'
