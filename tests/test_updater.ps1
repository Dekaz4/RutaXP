param([string]$FixtureRoot, [string]$Assembly, [string]$Case)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Web.Extensions
Add-Type -Path $Assembly
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$FixtureRoot=[IO.Path]::GetFullPath($FixtureRoot)
if (-not $FixtureRoot.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)) { throw 'Tests require a temporary fixture directory.' }
[IO.Directory]::CreateDirectory($FixtureRoot) | Out-Null

function Assert-True { param($Value,[string]$Message) if (-not $Value) { throw $Message } }
function Assert-Throws { param([scriptblock]$Body) $failed=$false; try { & $Body | Out-Null } catch { $failed=$true }; Assert-True $failed 'Expected rejection.' }
function Put { param([string]$Path,[string]$Text) [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null;[IO.File]::WriteAllText($Path,$Text,(New-Object Text.UTF8Encoding($false))) }
function File-Hash { param([string]$Path) $hash=[Security.Cryptography.SHA256]::Create();$input=[IO.File]::OpenRead($Path);try { return [BitConverter]::ToString($hash.ComputeHash($input)).Replace('-','').ToLowerInvariant() } finally { $input.Dispose();$hash.Dispose() } }
function Seal { param([string]$Root)
    $lines=@('# Fixture')
    foreach($file in [IO.Directory]::GetFiles($Root,'*',[IO.SearchOption]::AllDirectories) | Sort-Object) {
        if ([IO.Path]::GetFileName($file) -eq 'manifest.sha256') { continue }
        $lines += (File-Hash $file)+'  '+$file.Substring($Root.Length+1).Replace('\','/')
    }
    [IO.File]::WriteAllLines((Join-Path $Root 'manifest.sha256'),[string[]]$lines,(New-Object Text.UTF8Encoding($false)))
}
function New-Addon { param([string]$Root,[string]$Version='0.9.0',[string]$Label='old')
    Put (Join-Path $Root 'RutaXP.toc') "## Interface: 16001`n## Version: $Version`nCore.lua`nSub\ui.lua`n"
    Put (Join-Path $Root 'Core.lua') ("-- "+$Label)
    Put (Join-Path $Root 'Sub\ui.lua') '-- fixture ui'
    Put (Join-Path $Root 'Source\guide.json') '{"fixture":true}'
    Seal $Root;return $Root
}
function New-Client { param([string]$Name)
    $client=Join-Path $FixtureRoot ($Name+'\_classic_beta_')
    $addons=Join-Path $client 'Interface\AddOns'
    [IO.Directory]::CreateDirectory($addons) | Out-Null
    Put (Join-Path $client 'WTF\Account\untouched.lua') '-- never touch WTF'
    Put (Join-Path $addons 'OtherAddon\keep.lua') '-- other addon'
    return $addons
}
function Zip-Addon { param([string]$Source,[string]$Extra='')
    $memory=New-Object IO.MemoryStream
    $zip=[IO.Compression.ZipArchive]::new($memory,[IO.Compression.ZipArchiveMode]::Create,$true)
    foreach($file in [IO.Directory]::GetFiles($Source,'*',[IO.SearchOption]::AllDirectories)) {
        $entry=$zip.CreateEntry('RutaXP/'+$file.Substring($Source.Length+1).Replace('\','/'))
        $output=$entry.Open();try { $bytes=[IO.File]::ReadAllBytes($file);$output.Write($bytes,0,$bytes.Length) } finally { $output.Dispose() }
    }
    if($Extra) { $entry=$zip.CreateEntry($Extra);$output=$entry.Open();$output.WriteByte(1);$output.Dispose() }
    $zip.Dispose();$bytes=$memory.ToArray();$memory.Dispose();return ,$bytes
}
function New-Package { param([string]$Source,[string]$Version='0.10.0',[byte[]]$Bytes=$null)
    if ($null -eq $Bytes) { $Bytes=Zip-Addon $Source }
    $name='RutaXP-'+$Version+'-addon.zip';$tag='v'+$Version
    $base='https://github.com/Dekaz4/RutaXP/releases/download/'+$tag+'/'
    $sum=[RutaXPUpdater.UpdaterCore]::Hash($Bytes)+'  '+$name+"`n"
    $meta=@{tag_name=$tag;draft=$false;prerelease=$false;assets=@(
        @{name=$name;size=$Bytes.Length;browser_download_url=$base+$name},
        @{name='SHA256SUMS.txt';size=[Text.Encoding]::UTF8.GetByteCount($sum);browser_download_url=$base+'SHA256SUMS.txt'})}
    $json=(New-Object Web.Script.Serialization.JavaScriptSerializer).Serialize($meta)
    return @{Archive=$Bytes;Sum=$sum;Meta=$json;Name=$name;ZipUrl=$base+$name;SumUrl=$base+'SHA256SUMS.txt';Release=[RutaXPUpdater.UpdaterCore]::ParseRelease($json)}
}
function Use-Package { param($Package)
    $script:Responses=@{}
    $script:Responses[[RutaXPUpdater.UpdaterCore]::LatestUrl]=[Text.Encoding]::UTF8.GetBytes($Package.Meta)
    $script:Responses[$Package.ZipUrl]=$Package.Archive
    $script:Responses[$Package.SumUrl]=[Text.Encoding]::UTF8.GetBytes($Package.Sum)
    $script:FetchCount=0;$script:Offline=$false;$script:Running=$false;$script:StartDuringDownload=$false
    $script:Fetch=[Func[string,long,byte[]]] { param($url,$maximum)
        $script:FetchCount++
        if($script:Offline){throw 'Offline fixture; no network is used.'}
        if($script:StartDuringDownload -and $script:FetchCount -eq 3){$script:Running=$true}
        if(-not $script:Responses.ContainsKey($url)){throw ('Unexpected URL: '+$url)}
        return [byte[]]$script:Responses[$url]
    }
    $script:IsRunning=[Func[bool]] { return $script:Running }
}
function Update { param([string]$Addons,[bool]$Repair=$false,[string]$Floor=$null,[Action]$Before=$null)
    if($Floor -eq ''){$Floor=$null}
    return [RutaXPUpdater.UpdaterCore]::Update($Addons,$Repair,$Floor,$script:Fetch,$script:IsRunning,$Before)
}
function Assert-Old { param([string]$Target) [RutaXPInstaller.InstallerCore]::Manifest($Target) | Out-Null;Assert-True ([IO.File]::ReadAllText((Join-Path $Target 'Core.lua')) -eq '-- old') 'Previous addon was changed.' }
function Assert-Wtf { param([string]$Addons)
    $client=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($Addons))
    Assert-True ([IO.File]::ReadAllText((Join-Path $client 'WTF\Account\untouched.lua')) -eq '-- never touch WTF') 'WTF changed.'
    Assert-True ([IO.File]::ReadAllText((Join-Path $Addons 'OtherAddon\keep.lua')) -eq '-- other addon') 'Another addon changed.'
}
function Complete-FixtureSuite { param([string]$Root, [string]$PackageRoot)
    # Simulate the constructor's committed result so the launcher can validate the recorded version and modules.
    $toc = [IO.File]::ReadAllText((Join-Path $PackageRoot 'RutaXP.toc')) + "`n## X-RutaXP-Embedded: OpenMap, ForeverDungeonJournal, RXPGuides`n"
    $toc += "## X-RutaXP-Journey-UI: 4.00.13" + [Environment]::NewLine
    foreach ($scriptFile in @('Modules/Journey/ui/UI.lua','Modules/Journey/ui/TaskDetailContainers.lua','Modules/Journey/lib/TomCats/Arrows.lua')) {
        Put (Join-Path $Root $scriptFile) '-- presentation'
        $toc += $scriptFile + [Environment]::NewLine
    }
    Put (Join-Path $Root 'RutaXP.toc') $toc
    foreach ($name in @('OpenMap','ForeverDungeonJournal','RXPGuides')) { Put (Join-Path $Root ('Modules\'+$name+'\local.lua')) '-- personal' }
    Seal $Root
}
function Test-LauncherMenu { param([string]$Scenario)
    # The first argument to Run is empty so the same entry point reads menu keystrokes as a double click.
    $settings = Join-Path $FixtureRoot 'LocalAppData\RutaXP'
    $fresh = Join-Path $FixtureRoot 'New game\World of Warcraft\_forever_'
    if ($Scenario -eq 'menu_multiple') { $fresh = Join-Path $FixtureRoot 'New game\World of Warcraft\_classic_beta_' }
    $freshAddons = Join-Path $fresh 'Interface\AddOns'
    if ($Scenario -eq 'menu_change') {
        # A manually selected legacy client remains usable when returning to the same menu.
        [IO.Directory]::CreateDirectory($freshAddons) | Out-Null
    } else {
        Put (Join-Path $fresh 'WowClassicT.exe') 'Forever fixture'
    }
    $retail = Join-Path $FixtureRoot 'Other game\_retail_'
    Put (Join-Path $retail 'Wow.exe') 'Retail fixture'
    $remembered = Join-Path $FixtureRoot 'previous location'
    $choices = New-Object 'Collections.Generic.List[string]'
    $folders = New-Object 'Collections.Generic.Queue[string]'
    $keys = "1`n"
    switch ($Scenario) {
        'menu_upgrade' {
            # A recipe change has no delta. Existing launchers must hand the
            # complete package to the new helper with the original option 1.
            $current = New-Addon (Join-Path $freshAddons 'RutaXP') '1.2.35'
            Complete-FixtureSuite $current $current
            [IO.File]::Delete((Join-Path $current 'Core.lua'))
            [RutaXPUpdater.ClientSettings]::Save($settings, 'client', $freshAddons)
        }
        { $_ -in 'menu_detect', 'menu_moved' } {
            # A previous installation left AddOns behind, but the only executable is in the fresh game.
            if ($Scenario -eq 'menu_moved') { [RutaXPUpdater.ClientSettings]::Save($settings, 'client', $addons) }
            $choices.Add($addons)
            $choices.Add([RutaXPUpdater.UpdaterCore]::ResolveClient($fresh))
        }
        'menu_browse' {
            $folders.Enqueue($retail)
            $folders.Enqueue([IO.Path]::GetDirectoryName($fresh))
        }
        'menu_cancel' {
            [RutaXPUpdater.ClientSettings]::Save($settings, 'client', $remembered)
            $choices.Add($addons)
            $folders.Enqueue($retail)
            $folders.Enqueue('')
            $keys = "1`n0`n"
        }
        'menu_multiple' {
            Put (Join-Path ([IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($addons))) 'WowClassicB.exe') 'Forever fixture'
            $choices.Add($addons)
            $choices.Add([RutaXPUpdater.UpdaterCore]::ResolveClient($fresh))
            $keys = "1`n2`n"
        }
        'menu_change' {
            [RutaXPUpdater.ClientSettings]::Save($settings, 'client', $addons)
            $folders.Enqueue($fresh)
            $keys = "4`n1`n"
        }
    }
    $discover = [Func[Collections.Generic.List[string]]] { return ,$choices }
    $browse = [Func[string]] {
        $selection = $folders.Dequeue()
        if (!$selection) { return [System.Management.Automation.Language.NullString]::Value }
        return $selection
    }
    $setup = [Action[Diagnostics.ProcessStartInfo]] {
        param($launch)
        Assert-True ($launch.Arguments -ceq ('--addons "' + $freshAddons + '"')) 'The installer received the wrong game folder.'
        Assert-True ([IO.File]::ReadAllText($launch.FileName) -ceq 'verified fixture') 'Menu did not use the packaged suite installer.'
        if ($Scenario -eq 'menu_upgrade') {
            $updated = New-Addon $current $package.Release.Version 'new'
            Complete-FixtureSuite $updated $launch.WorkingDirectory
        } else {
            $installed = [RutaXPInstaller.InstallerCore]::InstallFromDirectory($launch.WorkingDirectory, $freshAddons)
            Complete-FixtureSuite $installed.Target $launch.WorkingDirectory
        }
    }
    $reader = [IO.StringReader]::new($keys)
    $original = [Console]::In
    try {
        [Console]::SetIn($reader)
        $status = [RutaXPUpdater.Program]::Run(
            [string[]]@(), $settings, $discover, $browse, $script:Fetch, $setup, $script:IsRunning)
    } finally {
        [Console]::SetIn($original)
        $reader.Dispose()
    }
    Assert-True ($status -eq 0) 'Menu did not finish normally.'
    Assert-True ($folders.Count -eq 0) 'Menu did not process all folder selections.'
    Assert-Old $target
    Assert-Wtf $addons
    Assert-True (![IO.Directory]::Exists((Join-Path $retail 'Interface'))) 'Menu wrote into Retail.'
    $savedClient = [RutaXPUpdater.ClientSettings]::Load($settings, 'client')
    $latest = [RutaXPUpdater.ClientSettings]::Load($settings, 'latest')
    if ($Scenario -eq 'menu_cancel') {
        Assert-True ($script:FetchCount -eq 0) 'Cancelling triggered a download.'
        Assert-True ($savedClient -eq $remembered -and !$latest) 'Cancelling changed the remembered settings.'
        Assert-True (![IO.Directory]::Exists((Join-Path $fresh 'Interface'))) 'Cancelling created AddOns.'
    } else {
        Assert-True ($savedClient -eq $freshAddons -and $latest -eq $package.Release.Version) 'Menu did not remember the installed client and version.'
        $installed = Join-Path $freshAddons 'RutaXP'
        [RutaXPInstaller.InstallerCore]::Manifest($installed) | Out-Null
        Assert-True ([IO.File]::ReadAllText((Join-Path $installed 'Core.lua')) -ceq '-- new') 'Option 1 did not install the package in the chosen game.'
    }
}
function Fixture-FileAccess { param([string]$Path)
    # Windows may reorder equivalent inherited allow ACEs while applying the DACL.
    $acl=[IO.File]::GetAccessControl($Path)
    $rules=$acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) | ForEach-Object {
        '{0},{1},{2},{3}' -f $_.IdentityReference.Value, $_.AccessControlType, $_.FileSystemRights, $_.IsInherited
    } | Sort-Object
    return "$($acl.AreAccessRulesProtected):" + ($rules -join '|')
}
function Patch-ZipLength { param([byte[]]$Bytes,[uint32]$Length)
    $copy=[byte[]]$Bytes.Clone()
    for($i=0;$i -lt $copy.Length-46;$i++) {
        if($copy[$i] -eq 80 -and $copy[$i+1] -eq 75 -and $copy[$i+2] -eq 1 -and $copy[$i+3] -eq 2) {
            [Array]::Copy([BitConverter]::GetBytes($Length),0,$copy,$i+24,4);break
        }
    }
    return ,$copy
}

try {
    $version = if ($Case -eq 'menu_upgrade') { '1.3.0' } else { '0.10.0' }
    $source=New-Addon (Join-Path $FixtureRoot 'source') $version 'new'
    if ($Case -like 'menu_*') { Put (Join-Path $source 'Instalar_Suite_RutaXP.exe') 'verified fixture'; Seal $source }
    $package=New-Package $source $version
    $addons=New-Client 'Game';$target=New-Addon (Join-Path $addons 'RutaXP') '0.9.0' 'old'
    Use-Package $package
    switch($Case) {
        { $_ -like 'menu_*' } { Test-LauncherMenu $Case }
        'suite_handoff' {
            $script:launches = 0
            $script:installSuite = $false
            $show = [Action[Diagnostics.ProcessStartInfo]] {
                param($launch)
                $script:launches++
                Assert-True ($launch.Arguments -ceq ('--addons "'+$addons+'"')) 'Automatic installation should take only the selected client.'
                Assert-True (!$launch.UseShellExecute) 'The handoff should launch the verified executable directly.'
                Assert-True ([IO.Path]::GetFileName($launch.FileName) -ceq 'Instalar_Suite_RutaXP.exe') 'Wrong executable.'
                Assert-True ($launch.WorkingDirectory -eq [IO.Path]::GetDirectoryName($launch.FileName)) 'Wrong working directory.'
                Assert-True (!$launch.FileName.StartsWith($addons,[StringComparison]::OrdinalIgnoreCase)) 'Executed a file from the game folder.'
                Assert-True ([IO.File]::ReadAllText($launch.FileName) -ceq 'verified fixture') 'Did not use the helper from the verified package.'
                if (!$script:installSuite) { throw 'The simulated native installer failed before activation.' }
                if ($script:launches -le 2) { Assert-Old $target }
                else { Assert-True ([IO.File]::ReadAllText((Join-Path $target 'Modules\OpenMap\local.lua')) -ceq '-- personal') 'The updater replaced the previous suite with a public shell.' }
                Complete-FixtureSuite $target $source
            }
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show) }
            Assert-Old $target
            Put (Join-Path $source 'Instalar_Suite_RutaXP.exe') 'verified fixture'
            Seal $source
            $package = New-Package $source
            Use-Package $package
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show) }
            Assert-Old $target
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,[Action[Diagnostics.ProcessStartInfo]]{param($ignored)}) }
            Assert-Old $target
            $script:installSuite = $true
            $first = [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show)
            Assert-True $first.Changed 'First update did not activate the suite.'
            $current = [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show)
            Assert-True $current.Changed 'An equal-version update did not run the integrated installer.'
            Put (Join-Path $target 'Instalar_Suite_RutaXP.exe') 'locally replaced and resealed'
            Seal $target
            $fixed = [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show)
            Assert-True $fixed.Changed 'An update should use the verified installer even when the game folder contains a different helper.'
            $personal = [RutaXPUpdater.UpdaterCore]::Update($addons,$true,$null,$script:Fetch,$script:IsRunning,$null,$show)
            Assert-True $personal.Changed 'Repair should activate the suite through its own transaction.'
            $stream = [IO.MemoryStream]::new($package.Archive)
            try {
                $bundled = [RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$null,$show)
                Assert-True $bundled.Changed 'Bundled setup should activate the suite through its own transaction.'
            } finally { $stream.Dispose() }
            $script:Responses[$package.SumUrl] = [Text.Encoding]::UTF8.GetBytes(('0'*64)+'  '+$package.Name)
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show) }
            Assert-True ($script:launches -eq 6) 'Missing, unverified, or duplicate launcher invocation.'
            $script:bundledBytes = $package.Archive
            $script:bundleReads = 0
            $openBundle = [Func[IO.Stream]] {
                $script:bundleReads++
                return [IO.MemoryStream]::new($script:bundledBytes, $false)
            }
            Use-Package $package
            $script:Responses.Remove($package.ZipUrl)
            $reused = [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show,$openBundle)
            Assert-True ($reused.LatestVerified -and $script:FetchCount -eq 2 -and $script:launches -eq 7) 'An identical bundled ZIP should use the official checksum and still run suite verification.'
            Assert-True ($script:bundleReads -eq 1) 'The matching embedded archive was not opened.'

            foreach ($sameSize in @($false,$true)) {
                Use-Package $package
                $script:bundledBytes = if ($sameSize) { $package.Archive.Clone() } else { [byte[]](1,2,3) }
                $script:bundledBytes[0] = 0
                $online = [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$show,$openBundle)
                Assert-True ($online.LatestVerified -and $script:FetchCount -eq 3) 'A stale or damaged bundle must fall back to the verified online ZIP.'
            }
            Use-Package $package
            $script:bundledBytes = $package.Archive
            $repaired = [RutaXPUpdater.UpdaterCore]::Update($addons,$true,$null,$script:Fetch,$script:IsRunning,$null,$show,$openBundle)
            Assert-True ($repaired.LatestVerified -and $script:FetchCount -eq 3 -and $script:bundleReads -eq 3) 'Repair must download even when this installer embeds the exact release.'
            $silentHelper = [Action[Diagnostics.ProcessStartInfo]] { param($ignored) }
            $tocPath = Join-Path $target 'RutaXP.toc'
            $completeToc = [IO.File]::ReadAllText($tocPath)
            Put $tocPath ($completeToc.Replace('X-RutaXP-Journey-UI','X-Other-UI'))
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$silentHelper) }
            $arrow = 'Modules/Journey/lib/TomCats/Arrows.lua'
            Put $tocPath ($completeToc.Replace($arrow,'# removed'))
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$silentHelper) }
            Put $tocPath $completeToc
            [IO.File]::Delete((Join-Path $target $arrow))
            Assert-Throws { [RutaXPUpdater.UpdaterCore]::Update($addons,$false,$null,$script:Fetch,$script:IsRunning,$null,$silentHelper) }
            Assert-Wtf $addons
        }
        'personal' {
            $tocPath = Join-Path $target 'RutaXP.toc'
            $oldToc = [IO.File]::ReadAllText($tocPath)
            foreach ($version in @('0.9.0','0.10.0')) {
                Put $tocPath (($oldToc.Replace('0.9.0',$version)) + "`n## X-RutaXP-Embedded: OpenMap, ForeverDungeonJournal, RXPGuides`n")
                Seal $target
                Assert-Throws { Update $addons }
                Assert-Throws { Update $addons $true }
                $stream = [IO.MemoryStream]::new([byte[]]$script:Responses[$package.ZipUrl])
                try { Assert-Throws { [RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$null) } } finally { $stream.Dispose() }
                Assert-True ($script:FetchCount -eq 0) 'A public update attempted to download before detecting a personal suite.'
                Assert-True ([IO.File]::ReadAllText($tocPath).Contains('X-RutaXP-Embedded')) 'The embedded suite was replaced.'
            }
            Put $tocPath $oldToc
            [IO.Directory]::CreateDirectory((Join-Path $target 'Modules\RXPGuides')) | Out-Null
            Assert-Throws { Update $addons }
            Assert-Wtf $addons
        }
        'metadata' {
            Assert-True ([RutaXPUpdater.UpdaterCore]::CompareVersions('0.10.0','0.9.9') -gt 0) 'Version 10 must sort after 9.'
            Assert-True ([RutaXPUpdater.UpdaterCore]::CompareVersions('1.0.0','0.99.99') -gt 0) 'Major version comparison failed.'
            foreach($tag in @('v01.2.3','v1.2','v1.2.3-beta','v1.2.3/evil')) { Assert-Throws {[RutaXPUpdater.UpdaterCore]::TagVersion($tag)} }
            foreach($url in @('http://github.com/Dekaz4/RutaXP/releases/download/v0.10.0/'+$package.Name,
                'https://github.com/Other/RutaXP/releases/download/v0.10.0/'+$package.Name,
                'https://github.com.evil.test/Dekaz4/RutaXP/releases/download/v0.10.0/'+$package.Name,
                $package.ZipUrl+'?redirect=evil','https://user@github.com/Dekaz4/RutaXP/releases/download/v0.10.0/'+$package.Name)) {
                Assert-Throws {[RutaXPUpdater.UpdaterCore]::ValidateAssetUrl($url,'v0.10.0',$package.Name)}
            }
            Assert-Throws {[RutaXPUpdater.UpdaterCore]::ParseRelease('{"tag_name":"v0.10.0","draft":false,"prerelease":false,"assets":[]}')}
            Assert-Throws {[RutaXPUpdater.UpdaterCore]::ParseRelease($package.Meta.Replace('SHA256SUMS.txt','not-checksums.txt'))}
            Assert-Throws {[RutaXPUpdater.UpdaterCore]::ParseRelease($package.Meta.Replace('"draft":false','"draft":true'))}
        }
        'update' {
            $result=Update $addons
            Assert-True ($result.Changed -and $result.LatestVerified -and $result.Version -eq '0.10.0') 'Update was not verified.'
            Assert-Old $result.Backup
            Assert-True ([RutaXPUpdater.UpdaterCore]::TocVersion($result.Target) -eq '0.10.0') 'Wrong version installed.'
            [RutaXPInstaller.InstallerCore]::Manifest($result.Target) | Out-Null
            Assert-Wtf $addons
        }
        'repair' {
            Update $addons | Out-Null;Use-Package $package
            $result=Update $addons
            Assert-True (-not $result.Changed -and $result.LatestVerified -and $script:FetchCount -eq 1) 'Equal valid version should only check metadata.'
            Use-Package $package;$result=Update $addons $true
            Assert-True ($result.Changed -and $script:FetchCount -eq 3) 'Repair must redownload the same version.'
            [IO.File]::AppendAllText((Join-Path $target 'Core.lua'),'corrupt')
            Use-Package $package;$result=Update $addons
            Assert-True $result.Changed 'A corrupt equal-version install must be repaired.'
            [RutaXPInstaller.InstallerCore]::Manifest($target) | Out-Null
            Assert-Wtf $addons
        }
        'download_failures' {
            $script:Offline=$true;Assert-Throws {Update $addons};Assert-Old $target
            Use-Package $package;$bad=[byte[]]$package.Archive.Clone();$bad[30]=$bad[30] -bxor 1;$script:Responses[$package.ZipUrl]=$bad
            Assert-Throws {Update $addons};Assert-Old $target
            Use-Package $package;Assert-Throws {Update $addons $false '0.11.0'};Assert-Old $target
            $old=New-Package $source '0.8.0';Use-Package $old
            Assert-Throws {Update $addons};Assert-Old $target
            Assert-Wtf $addons
        }
        'packages' {
            foreach($entry in @('RutaXP/../outside.txt','RutaXP/Core.lua','RutaXP/Sub/../../outside.txt','evil.exe','RutaXP/CON.txt')) {
                $p=New-Package $source '0.10.0' (Zip-Addon $source $entry);Use-Package $p
                Assert-Throws {Update $addons};Assert-Old $target
            }
            $p=New-Package $source '0.10.0' ([Text.Encoding]::UTF8.GetBytes('not a zip'));Use-Package $p
            Assert-Throws {Update $addons};Assert-Old $target
            [IO.File]::AppendAllText((Join-Path $source 'Core.lua'),'wrong manifest')
            $p=New-Package $source;Use-Package $p;Assert-Throws {Update $addons};Assert-Old $target
            $source=New-Addon $source '0.9.0' 'new'
            $p=New-Package $source '0.10.0';Use-Package $p;Assert-Throws {Update $addons};Assert-Old $target
            $source=New-Addon $source '0.10.0' 'new'
            Put (Join-Path $source 'Core.lua') ('x'*200000);Seal $source
            $bytes=Zip-Addon $source
            foreach($declared in @([uint32]0,[uint32]([RutaXPUpdater.UpdaterCore]::MaxEntryBytes+1))) {
                $p=New-Package $source '0.10.0' (Patch-ZipLength $bytes $declared);Use-Package $p
                Assert-Throws {Update $addons};Assert-Old $target
            }
            Assert-Wtf $addons
        }
        'rollback' {
            $fail=[Action] {throw 'Simulated failure after old folder was backed up.'}
            Assert-Throws {Update $addons $false $null $fail};Assert-Old $target
            Assert-True (@([IO.Directory]::GetDirectories($addons,'.RutaXP.*')).Count -eq 0) 'Successful rollback left temporary directories.'
            Use-Package $package;$start=[Action] {$script:Running=$true}
            Assert-Throws {Update $addons $false $null $start};Assert-Old $target
            Use-Package $package;$script:StartDuringDownload=$true
            Assert-Throws {Update $addons};Assert-Old $target
            Assert-Wtf $addons
        }
        'restore' {
            $account=[Security.Principal.SecurityIdentifier]::new('S-1-5-19')
            $access=[IO.Directory]::GetAccessControl($target)
            $access.SetAccessRuleProtection($true, $true)
            $access.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($account,'ReadAndExecute','ContainerInherit, ObjectInherit','None','Allow'))
            [IO.Directory]::SetAccessControl($target,$access)
            $core=Join-Path $target 'Core.lua'
            $fileAccess=[IO.File]::GetAccessControl($core)
            $fileAccess.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-5-20'),'Read','Allow'))
            [IO.File]::SetAccessControl($core,$fileAccess)
            (Get-Item -LiteralPath $core).IsReadOnly=$true
            $savedRootAcl=[IO.Directory]::GetAccessControl($target).GetSecurityDescriptorSddlForm('Access')
            $savedFileAcl=Fixture-FileAccess $core
            $result=Update $addons;$oldBackup=$result.Backup
            $store=[RutaXPInstaller.InstallerCore]::BackupStore($addons)
            Assert-True ([IO.Path]::GetDirectoryName($oldBackup) -eq $store) 'The public updater placed a backup in the game folder.'
            $bad=New-Addon (Join-Path $addons ('.RutaXP.backup.'+[guid]::NewGuid().ToString('N'))) '0.8.0' 'broken'
            [IO.File]::AppendAllText((Join-Path $bad 'Core.lua'),'corrupt')
            $copies=[RutaXPUpdater.UpdaterCore]::Backups($addons)
            Assert-True ($copies.Count -eq 1 -and $copies[0].Path -eq $oldBackup) 'Corrupt backup must not be offered.'
            foreach($name in @('..\RutaXP',$oldBackup,'.RutaXP.backup.not-a-guid')) { Assert-Throws {[RutaXPUpdater.UpdaterCore]::Restore($addons,$name,$script:IsRunning,$null)} }
            $foreign=New-Client 'OtherGame';$foreignName='.RutaXP.backup.'+[guid]::NewGuid().ToString('N')
            New-Addon (Join-Path $foreign $foreignName) '0.8.0' 'foreign' | Out-Null
            Assert-Throws {[RutaXPUpdater.UpdaterCore]::Restore($addons,$foreignName,$script:IsRunning,$null)}
            $restored=[RutaXPUpdater.UpdaterCore]::Restore($addons,$null,$script:IsRunning,$null)
            Assert-Old $target;Assert-Old $oldBackup
            foreach ($folder in @($target,$oldBackup)) {
                Assert-True ([IO.Directory]::GetAccessControl($folder).GetSecurityDescriptorSddlForm('Access') -ceq $savedRootAcl) 'Restoring must preserve the root protected DACL.'
                $file=Join-Path $folder 'Core.lua'
                Assert-True ((Fixture-FileAccess $file) -ceq $savedFileAcl) 'The file lost explicit or inherited permissions during restore.'
                Assert-True (Get-Item -LiteralPath $file).IsReadOnly 'Restoring must preserve original file attributes.'
            }
            Assert-True ([RutaXPUpdater.UpdaterCore]::TocVersion($restored.Backup) -eq '0.10.0') 'Restoring must also back up the current version.'
            [RutaXPInstaller.InstallerCore]::Manifest($restored.Backup) | Out-Null
            $legacyName='.RutaXP.backup.'+[guid]::NewGuid().ToString('N')
            $legacy=New-Addon (Join-Path $addons $legacyName) '0.8.0' 'legacy public backup'
            $found=@([RutaXPUpdater.UpdaterCore]::Backups($addons) | Where-Object Name -eq $legacyName)
            Assert-True ($found.Count -eq 1 -and $found[0].Path -eq $legacy) 'The updater must still find local legacy backups.'
            $legacyRestore=[RutaXPUpdater.UpdaterCore]::Restore($addons,$legacyName,$script:IsRunning,$null)
            Assert-True ([RutaXPUpdater.UpdaterCore]::TocVersion($target) -eq '0.8.0') 'The legacy copy did not restore.'
            Assert-True ([IO.Path]::GetDirectoryName($legacyRestore.Backup) -eq $store) 'Restoring a legacy copy must not create more copies under AddOns.'
            Assert-Wtf $addons
        }
        'settings' {
            $script:Running=$true;Assert-Throws {Update $addons}
            Assert-True ($script:FetchCount -eq 0) 'Running WoW should block before downloading.'
            Assert-Old $target
            $settings=Join-Path $FixtureRoot 'LocalAppData\RutaXP'
            [RutaXPUpdater.ClientSettings]::Save($settings,'client',$addons)
            Assert-True ([RutaXPUpdater.ClientSettings]::Load($settings,'client') -eq $addons) 'Client was not remembered.'
            $other=New-Client 'SecondComputer'
            foreach ($installedAddons in @($addons, $other)) {
                $clientRoot = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($installedAddons))
                Put (Join-Path $clientRoot 'WowClassicB.exe') 'Forever fixture'
            }
            $script:clientChoices = New-Object 'Collections.Generic.List[string]'
            $script:clientChoices.Add($other)
            $discover = [Func[Collections.Generic.List[string]]] { return ,$script:clientChoices }
            $neverDiscover = [Func[Collections.Generic.List[string]]] { throw 'unexpected discovery' }
            $neverAsk = [Func[Collections.Generic.List[string],string]] { param($choices) throw 'unexpected client prompt' }
            $pick = [Func[Collections.Generic.List[string],string]] { param($choices) return $choices[$choices.Count-1] }
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--update',$neverDiscover,$neverAsk) -eq $addons) 'Saved valid client must take precedence.'
            [RutaXPUpdater.ClientSettings]::Save($settings,'client',(Join-Path $FixtureRoot 'Moved'))
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--update',$discover,$neverAsk) -eq $other) 'An unavailable saved client must not block automatic discovery.'
            $emptyFlavor=Join-Path $FixtureRoot 'Removed\_forever_'
            [IO.Directory]::CreateDirectory($emptyFlavor) | Out-Null
            [RutaXPUpdater.ClientSettings]::Save($settings,'client',$emptyFlavor)
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--update',$discover,$neverAsk) -eq $other) 'An empty leftover Forever directory must not hide the available client.'
            [IO.File]::Delete((Join-Path $settings 'client.txt'))
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--update',$discover,$neverAsk) -eq $other) 'A single client on first run must not prompt.'
            $script:clientChoices.Add($addons)
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--update',$discover,$pick) -eq $addons) 'Ambiguous discovery must open the picker.'
            $script:clientChoices.RemoveAt(1)
            $explicitPick=[Func[Collections.Generic.List[string],string]]{param($choices) return $addons}
            Assert-True ([RutaXPUpdater.Program]::SelectClient($settings,'--choose-client',$discover,$explicitPick) -eq $addons) 'Option 4 must allow a different client even with just one discovery.'
            $noDialog = [Func[string]] { throw 'A command with an explicit client opened the folder picker.' }
            $status = [RutaXPUpdater.Program]::Run(
                [string[]]@('--choose-client','--client',$other), $settings, $neverDiscover, $noDialog, $script:Fetch, $null, $script:IsRunning)
            Assert-True ($status -eq 0 -and $script:FetchCount -eq 0) 'The choose-client command must exit without installing.'
            Assert-True ([RutaXPUpdater.ClientSettings]::Load($settings,'client') -eq $other) 'The choose-client command did not save its explicit path.'
            Assert-Throws {[RutaXPUpdater.ClientSettings]::Save($settings,'..\WTF','bad')}
            Assert-Throws {[RutaXPUpdater.ClientSettings]::Load($settings,'..\WTF')}
            Assert-Wtf $addons
        }
        'bundled' {
            $stream=[IO.MemoryStream]::new([byte[]]$package.Archive,$false)
            try {$result=[RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$null)} finally {$stream.Dispose()}
            Assert-True ($result.Changed -and -not $result.LatestVerified -and $script:FetchCount -eq 0) 'Offline install must not claim that latest was verified.'
            Assert-Old $result.Backup
            [IO.File]::AppendAllText((Join-Path $target 'Core.lua'),'corrupt')
            $stream=[IO.MemoryStream]::new([byte[]]$package.Archive,$false)
            try {$result=[RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$null)} finally {$stream.Dispose()}
            [RutaXPInstaller.InstallerCore]::Manifest($target) | Out-Null
            $older=New-Addon (Join-Path $FixtureRoot 'older bundle') '0.9.0' 'old';$bytes=Zip-Addon $older
            $stream=[IO.MemoryStream]::new([byte[]]$bytes,$false)
            try {Assert-Throws {[RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$null)}} finally {$stream.Dispose()}
            Assert-True ([RutaXPUpdater.UpdaterCore]::TocVersion($target) -eq '0.10.0') 'Offline bundle downgraded a newer installation.'
            $before=File-Hash (Join-Path $target 'Core.lua')
            $stream=[IO.MemoryStream]::new([byte[]]$package.Archive,$false);$fail=[Action]{throw 'Activation failed.'}
            try {Assert-Throws {[RutaXPUpdater.UpdaterCore]::InstallBundled($stream,$addons,$script:IsRunning,$fail)}} finally {$stream.Dispose()}
            Assert-True ((File-Hash (Join-Path $target 'Core.lua')) -eq $before) 'Offline rollback changed the installed copy.'
            Assert-Wtf $addons
        }
        default {throw ('Unknown case: '+$Case)}
    }
    Write-Output ('PASS '+$Case)
} catch {Write-Error ($_ | Out-String);exit 1}
