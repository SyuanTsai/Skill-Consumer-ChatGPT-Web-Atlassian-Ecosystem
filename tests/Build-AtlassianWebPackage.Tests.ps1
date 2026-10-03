Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Describe 'Atlassian Web package and loader contract' {
    BeforeAll {
        $script:ConsumerRoot = Split-Path -Parent $PSScriptRoot
$script:BuilderPath = Join-Path $script:ConsumerRoot 'scripts/build-atlassian-web-package.ps1'
$script:ContractPath = Join-Path $script:ConsumerRoot 'catalog/web-projection-contract.json'

function Write-TestJson {
    param([string] $Path, [object] $Value)
    $parentPath = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $parentPath -Force | Out-Null
    $json = (($Value | ConvertTo-Json -Depth 20) -replace "`r`n", "`n") + "`n"
    [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Get-TestSha256 {
    param([byte[]] $Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Invoke-TestGit {
    param([string] $RepositoryPath, [string[]] $Arguments)
    $git = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $process.StartInfo.FileName = $git
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.ArgumentList.Add('-c')
    $process.StartInfo.ArgumentList.Add("safe.directory=$RepositoryPath")
    $process.StartInfo.ArgumentList.Add('-C')
    $process.StartInfo.ArgumentList.Add($RepositoryPath)
    foreach ($argument in $Arguments) { $process.StartInfo.ArgumentList.Add($argument) }
    if (-not $process.Start()) { throw 'Could not start git for a test fixture.' }
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    $exitCode = $process.ExitCode
    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $process.Dispose()
    if ($exitCode -ne 0) { throw "Git fixture command failed: $stderr" }
    return [pscustomobject]@{ exitCode = $exitCode; stdout = $stdout; stderr = $stderr }
}

function Get-BuilderFunctionDefinitions {
    param([Parameter(Mandatory)] [string[]] $Names)
    $source = Get-Content -Raw -LiteralPath $script:BuilderPath
    $definitions = [System.Collections.Generic.List[string]]::new()
    foreach ($name in $Names) {
        $pattern = "(?ms)^function $([System.Text.RegularExpressions.Regex]::Escape($name)) \{.*?^\}"
        $match = [System.Text.RegularExpressions.Regex]::Match($source, $pattern)
        if (-not $match.Success) { throw "Builder function '$name' was not found." }
        $definitions.Add($match.Value)
    }
    return [string]::Join([Environment]::NewLine, $definitions.ToArray())
}

function New-TestUploadArchive {
    param([Parameter(Mandatory)] [string] $Path)
    Add-Type -AssemblyName System.IO.Compression
    $file = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $zip = [System.IO.Compression.ZipArchive]::new($file, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($item in @(
                [pscustomobject]@{ path = 'SKILL.md'; text = '# Original Skill content' },
                [pscustomobject]@{ path = 'references/guide-v1.0.md'; text = 'Original reference content' }
            )) {
                $entry = $zip.CreateEntry($item.path)
                $stream = $entry.Open()
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($item.text)
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally { $stream.Dispose() }
            }
        }
        finally { $zip.Dispose() }
    }
    finally { $file.Dispose() }
}

function New-AtlassianFixture {
    param(
        [switch] $StaleContentHash,
        [switch] $MissingDependency,
        [switch] $UnsafeSourcePath,
        [switch] $DuplicateSkillId,
        [switch] $WrongSource,
        [switch] $UnknownSchema,
        [switch] $WrongArchiveHash,
        [string[]] $ExtraArchivePaths = @(),
        [string[]] $DuplicatePackagePaths = @()
    )

    $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $centralPath = Join-Path $root 'central'
    $catalogPath = Join-Path $centralPath 'catalog/skills-catalog.json'
    $pinsPath = Join-Path $centralPath 'catalog/skills-catalog.sources.json'
    $lockPath = Join-Path $centralPath 'catalog/skills-catalog-lock.json'
    $archivePath = Join-Path $root 'source.zip'
    $sourceCommit = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $repoUrl = 'https://github.com/example/Skill-Atlassian-Ecosystem.git'
    $packageFiles = [ordered]@{
        'SKILL.md' = [System.Text.Encoding]::UTF8.GetBytes("---`nname: work-with-jira`ndescription: Fixture Skill`n---`n`n# Fixture`n")
        'agents/openai.yaml' = [System.Text.Encoding]::UTF8.GetBytes("interface:`n  display_name: Fixture`n")
        'references/web-capability-contract.json' = [System.Text.Encoding]::UTF8.GetBytes("{`"schemaVersion`":1}`n")
    }
    foreach ($extraPath in $ExtraArchivePaths) {
        $packageFiles[$extraPath] = [System.Text.Encoding]::UTF8.GetBytes("Fixture content for $extraPath`n")
    }
    Add-Type -AssemblyName System.IO.Compression
    $file = [System.IO.File]::Open($archivePath, [System.IO.FileMode]::CreateNew)
    try {
        $zip = [System.IO.Compression.ZipArchive]::new($file, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($name in $packageFiles.Keys) {
                $entry = $zip.CreateEntry("Skill-Atlassian-Ecosystem-$sourceCommit/skills/work-with-jira/$name", [System.IO.Compression.CompressionLevel]::Optimal)
                $entry.LastWriteTime = [DateTimeOffset]::new(2026, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
                $stream = $entry.Open()
                try { $stream.Write($packageFiles[$name], 0, $packageFiles[$name].Length) } finally { $stream.Dispose() }
            }
            foreach ($name in $DuplicatePackagePaths) {
                $entry = $zip.CreateEntry("Skill-Atlassian-Ecosystem-$sourceCommit/skills/work-with-jira/$name", [System.IO.Compression.CompressionLevel]::Optimal)
                $stream = $entry.Open()
                try {
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes('duplicate path fixture')
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally { $stream.Dispose() }
            }
        }
        finally { $zip.Dispose() }
    }
    finally { $file.Dispose() }

    $sourceFiles = @($packageFiles.Keys | ForEach-Object {
        [pscustomobject]@{ path = [string]$_; sha256 = Get-TestSha256 $packageFiles[$_] }
    })
    $orderedPaths = [string[]]@($sourceFiles | ForEach-Object { [string]$_.path })
    [System.Array]::Sort($orderedPaths, [System.StringComparer]::Ordinal)
    $hashByPath = @{}
    foreach ($item in $sourceFiles) { $hashByPath[[string]$item.path] = [string]$item.sha256 }
    $inventoryText = [string]::Concat(@($orderedPaths | ForEach-Object { "skills/work-with-jira/$_`t$($hashByPath[$_])`n" }))
    $contentHash = Get-TestSha256 ([System.Text.Encoding]::UTF8.GetBytes($inventoryText))
    if ($StaleContentHash) { $contentHash = '0000000000000000000000000000000000000000000000000000000000000000' }
    $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($WrongArchiveHash) { $archiveHash = '0000000000000000000000000000000000000000000000000000000000000000' }

    $skillSourcePath = if ($UnsafeSourcePath) { 'skills/../work-with-jira' } else { 'skills/work-with-jira' }
    $sourceRepo = if ($WrongSource) { 'https://github.com/example/Elsewhere.git' } else { $repoUrl }
    $dependencySkills = @(
        [ordered]@{
            id = 'configure-jira-api-access'
            group = 'atlassian-work-management'
            source = [ordered]@{ sourceId = 'atlassian-ecosystem'; path = 'skills/configure-jira-api-access'; targetPath = '.agents/skills/configure-jira-api-access' }
            profiles = @()
            compatibility = [ordered]@{ platforms = @('any'); shells = @(); requiredCapabilities = @(); anyOfCapabilities = @() }
            dependencies = @()
            lifecycle = [ordered]@{ status = 'active'; aliases = @() }
        }
    )
    $workSkill = [ordered]@{
        id = 'work-with-jira'
        group = 'atlassian-work-management'
        source = [ordered]@{ sourceId = 'atlassian-ecosystem'; path = $skillSourcePath; targetPath = '.agents/skills/work-with-jira' }
        profiles = @('atlassian')
        compatibility = [ordered]@{
            platforms = @('any')
            shells = @()
            requiredCapabilities = @()
            anyOfCapabilities = @(@(
                [ordered]@{ kind = 'connector'; id = 'jira-cloud-connector'; state = 'configured' },
                [ordered]@{ kind = 'environment'; id = 'jira-cloud-api'; state = 'configured' }
            ))
        }
        dependencies = @([ordered]@{
            skillId = 'configure-jira-api-access'
            type = 'conditional'
            condition = [ordered]@{ capability = 'jira-cloud-api'; operator = 'missing-or-invalid' }
            fallback = [ordered]@{ capability = 'jira-cloud-connector'; description = 'Use a configured Jira connector.' }
        })
        lifecycle = [ordered]@{ status = 'active'; aliases = @() }
    }
    $catalogSkills = @($dependencySkills) + @($workSkill)
    if ($MissingDependency) { $catalogSkills = @($workSkill) }
    if ($DuplicateSkillId) { $catalogSkills += $workSkill }
    $schema = if ($UnknownSchema) { 99 } else { 2 }
    $catalog = [ordered]@{
        schemaVersion = 2
        catalogId = 'syuantsai-agent-skills'
        sources = @([ordered]@{ id = 'atlassian-ecosystem'; repository = $sourceRepo })
        profiles = @([ordered]@{ id = 'atlassian'; description = 'Fixture'; default = $false; includes = @('work-with-jira'); excludes = @() })
        skills = $catalogSkills
    }
    $catalogDirectory = Split-Path -Parent $catalogPath
    New-Item -ItemType Directory -Path $catalogDirectory -Force | Out-Null
    Write-TestJson $catalogPath $catalog
    $catalogHash = (Get-FileHash -LiteralPath $catalogPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $pins = [ordered]@{
        schemaVersion = 1
        catalogId = 'syuantsai-agent-skills'
        sources = @([ordered]@{ id = 'atlassian-ecosystem'; requestedRef = 'main'; requestedRefType = 'branch'; resolvedCommit = $sourceCommit; resolvedVersion = 'main@aaaaaaaa' })
    }
    Write-TestJson $pinsPath $pins
    $lockSkills = @(
        [ordered]@{ id = 'configure-jira-api-access'; sourceId = 'atlassian-ecosystem'; sourcePath = 'skills/configure-jira-api-access'; contentSha256 = ('1' * 64); targetPath = '.agents/skills/configure-jira-api-access' },
        [ordered]@{ id = 'work-with-jira'; sourceId = 'atlassian-ecosystem'; sourcePath = $skillSourcePath; contentSha256 = $contentHash; targetPath = '.agents/skills/work-with-jira' }
    )
    if ($MissingDependency) { $lockSkills = @($lockSkills | Where-Object { $_.id -ceq 'work-with-jira' }) }
    if ($DuplicateSkillId) { $lockSkills += $lockSkills | Where-Object { $_.id -ceq 'work-with-jira' } }
    $lock = [ordered]@{
        schemaVersion = $schema
        catalogId = 'syuantsai-agent-skills'
        catalogSha256 = $catalogHash
        sources = @([ordered]@{
            id = 'atlassian-ecosystem'
            repository = $sourceRepo
            requestedRef = 'main'
            requestedRefType = 'branch'
            resolvedCommit = $sourceCommit
            resolvedVersion = 'main@aaaaaaaa'
            archiveSha256 = $archiveHash
        })
        skills = $lockSkills
    }
    Write-TestJson $lockPath $lock

    New-Item -ItemType Directory -Path $centralPath -Force | Out-Null
    $null = Invoke-TestGit $centralPath @('init', '--quiet', '--initial-branch=main')
    $null = Invoke-TestGit $centralPath @('config', 'user.name', 'Fixture')
    $null = Invoke-TestGit $centralPath @('config', 'user.email', 'fixture@example.test')
    $null = Invoke-TestGit $centralPath @('remote', 'add', 'origin', 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git')
    $null = Invoke-TestGit $centralPath @('add', '--', 'catalog/skills-catalog.json', 'catalog/skills-catalog.sources.json', 'catalog/skills-catalog-lock.json')
    $null = Invoke-TestGit $centralPath @('commit', '--quiet', '-m', 'fixture central lock')
    $centralCommit = ([string](Invoke-TestGit $centralPath @('rev-parse', 'HEAD')).stdout).Trim()
    $selectionPath = Join-Path $root 'group-selection.json'
    Write-TestJson $selectionPath ([ordered]@{
        schemaVersion = 2
        consumerId = 'chatgpt-web-atlassian-ecosystem'
        source = [ordered]@{ id = 'atlassian-ecosystem'; repository = $repoUrl }
        allowlistedSkills = @('work-with-jira')
        authority = [ordered]@{ repository = 'https://github.com/SyuanTsai/SyuanTsai-AI-Instructions.git'; commit = $centralCommit; catalogPath = 'catalog/skills-catalog.json'; sourcePinsPath = 'catalog/skills-catalog.sources.json'; lockPath = 'catalog/skills-catalog-lock.json' }
        packageOwnership = [ordered]@{ sourcePathPattern = 'skills/<skill-id>'; consumerMayCopySkillPackage = $false; sourceRevisionResolution = 'central-lock-only' }
        webAcceptance = [ordered]@{ host = 'chatgpt-web-work'; localLoaderRoundtrip = 'required'; hostUpload = 'separate-user-action' }
    })
    return [pscustomobject]@{ root = $root; centralPath = $centralPath; archivePath = $archivePath; selectionPath = $selectionPath }
}

function Invoke-AtlassianBuilder {
    param([object] $Fixture, [string] $OutputDirectory)
    $arguments = @(
        '-NoLogo', '-NoProfile', '-File', $script:BuilderPath,
        '-CentralRepositoryPath', $Fixture.centralPath,
        '-SelectionPath', $Fixture.selectionPath,
        '-ProjectionContractPath', $script:ContractPath,
        '-OutputDirectory', $OutputDirectory,
        '-SourceArchivePath', $Fixture.archivePath
    )
    $output = @(& (Get-Command pwsh -CommandType Application | Select-Object -First 1).Source @arguments 2>&1)
    return [pscustomobject]@{ exitCode = $LASTEXITCODE; output = ($output -join "`n") }
}

    }

    # Scenario: A selected central Lock and its immutable source archive contain exactly one approved Skill.
    # Purpose: Keep the source, deterministic upload projection, and local loader readback tied to one provenance chain.
    It 'UnitT10_Builds a reproducible one-Skill package and readback' {
        $fixture = New-AtlassianFixture
        $firstPath = Join-Path $fixture.root 'out-first'
        $secondPath = Join-Path $fixture.root 'out-second'
        $first = Invoke-AtlassianBuilder $fixture $firstPath
        $second = Invoke-AtlassianBuilder $fixture $secondPath
        $first.exitCode | Should -Be 0 -Because $first.output
        $second.exitCode | Should -Be 0 -Because $second.output
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $firstPath 'package-manifest.json') | ConvertFrom-Json
        $manifest.allowlistedSkills | Should -HaveCount 1
        $manifest.allowlistedSkills[0] | Should -Be 'work-with-jira'
        $manifest.source.contentSha256 | Should -Be $manifest.projection.sourceContentSha256
        $manifest.projection.inventorySha256 | Should -Be $manifest.loaderReadback.inventorySha256
        $manifest.loaderReadback.status | Should -Be 'passed'
        Test-Path -LiteralPath (Join-Path $firstPath 'source.codeload.zip') | Should -BeFalse
        (Get-FileHash -LiteralPath (Join-Path $firstPath 'upload.zip') -Algorithm SHA256).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $secondPath 'upload.zip') -Algorithm SHA256).Hash
        (Get-FileHash -LiteralPath (Join-Path $firstPath 'readback.zip') -Algorithm SHA256).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $secondPath 'readback.zip') -Algorithm SHA256).Hash
    }

    # Scenario: The selected central repository is cloned through GitHub SSH with the same owner and repository.
    # Purpose: Accept the user's normal central checkout while still binding the immutable Lock to that repository.
    It 'UnitT15_Builds from the equivalent GitHub SSH central origin' {
        $fixture = New-AtlassianFixture
        $null = Invoke-TestGit $fixture.centralPath @('remote', 'set-url', 'origin', 'git@github.com:SyuanTsai/SyuanTsai-AI-Instructions.git')
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Be 0 -Because $result.output
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $outputPath 'package-manifest.json') | ConvertFrom-Json
        $manifest.centralAuthority.commit | Should -Match '^[0-9a-f]{40}$'
    }

    # Scenario: The central checkout has an SSH origin for a different GitHub repository.
    # Purpose: Keep repository identity validation when SSH is accepted as a transport.
    It 'UnitT16_Rejects a different GitHub SSH central origin' {
        $fixture = New-AtlassianFixture
        $null = Invoke-TestGit $fixture.centralPath @('remote', 'set-url', 'origin', 'git@github.com:example/wrong-repository.git')
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'origin'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: The central Lock content hash no longer describes the immutable package archive.
    # Purpose: Stop stale or substituted Skill content before writing a package output.
    It 'UnitT20_Fails closed on a stale source content hash' {
        $fixture = New-AtlassianFixture -StaleContentHash
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'content hash'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: The selected Skill references a conditional setup dependency missing from central Catalog and Lock.
    # Purpose: Preserve the source dependency contract while keeping the consumer allowlist to one Skill.
    It 'UnitT30_Fails closed when a conditional dependency is missing' {
        $fixture = New-AtlassianFixture -MissingDependency
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'dependency'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: Central Catalog and Lock contain a source path with traversal segments.
    # Purpose: Reject paths that could escape the selected canonical Skill package.
    It 'UnitT40_Fails closed on an unsafe source path' {
        $fixture = New-AtlassianFixture -UnsafeSourcePath
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'path'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    It 'UnitT41_Fails closed when a source archive path is normalized by Windows' {
        $fixture = New-AtlassianFixture -ExtraArchivePaths @('foo.')
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0 -Because $result.output
        $result.output | Should -Match 'unsafe'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    It 'UnitT42_Rejects unsafe Windows portable path segments without opening paths' {
        $definitions = Get-BuilderFunctionDefinitions -Names @('Assert-SafePortablePath')
        . ([scriptblock]::Create($definitions))

        foreach ($path in @('foo.', 'foo ', 'bad?.txt', 'bad"name.txt', 'bad|name.txt', 'AUX.txt', 'NUL.txt', 'COM1.txt', 'LPT9.log', 'CONIN$.txt', 'folder/../escape.md')) {
            { Assert-SafePortablePath -Value $path -Context 'Test archive path' } | Should -Throw
        }

        foreach ($path in @('SKILL.md', 'agents/openai.yaml', 'references/contract-v1.0.json', 'guides/a b.md')) {
            { Assert-SafePortablePath -Value $path -Context 'Test archive path' } | Should -Not -Throw
        }
    }

    It 'UnitT43_Fails closed on case-colliding archive paths' {
        $fixture = New-AtlassianFixture -DuplicatePackagePaths @('skill.md')
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0 -Because $result.output
        $result.output | Should -Match 'case-colliding'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    It 'UnitT44_Fails closed on source archive path traversal' {
        $fixture = New-AtlassianFixture -ExtraArchivePaths @('../escape.md')
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0 -Because $result.output
        $result.output | Should -Match 'unsafe'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    It 'UnitT45_Reads loader content and path inventory back from the installed files' {
        $functionText = Get-BuilderFunctionDefinitions -Names @(
            'Get-Sha256Bytes',
            'Assert-SafePortablePath',
            'Read-ZipEntryBytes',
            'Read-InstalledFileBytes',
            'Invoke-LocalLoaderReadback',
            'Write-DeterministicZip'
        )
        . ([scriptblock]::Create($functionText))

        $uploadPath = Join-Path $TestDrive ("upload-$([guid]::NewGuid().ToString('N')).zip")
        $installRoot = Join-Path $TestDrive ("install-$([guid]::NewGuid().ToString('N'))")
        New-TestUploadArchive -Path $uploadPath

        Mock Read-InstalledFileBytes {
            param([string] $Path)
            if ([System.IO.Path]::GetFileName($Path) -ceq 'SKILL.md') {
                [System.IO.File]::WriteAllText($Path, 'Content changed on installed filesystem.', [System.Text.UTF8Encoding]::new($false))
            }
            return [System.IO.File]::ReadAllBytes($Path)
        }

        $readback = @(Invoke-LocalLoaderReadback -UploadPath $uploadPath -InstallRoot $installRoot -SkillId 'work-with-jira')
        $diskFiles = @(Get-ChildItem -LiteralPath $installRoot -File -Recurse)
        $diskPaths = @($diskFiles | ForEach-Object { [System.IO.Path]::GetRelativePath($installRoot, $_.FullName).Replace('\', '/') } | Sort-Object -CaseSensitive)
        $readbackPaths = @($readback | ForEach-Object path | Sort-Object -CaseSensitive)
        $readbackPaths | Should -Be $diskPaths
        $readback.Count | Should -Be $diskFiles.Count
        $diskPaths | Should -Contain 'SKILL.md'
        $diskPaths | Should -Contain 'references/guide-v1.0.md'

        foreach ($diskFile in $diskFiles) {
            $relativePath = [System.IO.Path]::GetRelativePath($installRoot, $diskFile.FullName).Replace('\', '/')
            $returned = @($readback | Where-Object { $_.path -ceq $relativePath })
            $returned | Should -HaveCount 1
            $diskBytes = [System.IO.File]::ReadAllBytes($diskFile.FullName)
            $returned[0].byteLength | Should -Be $diskBytes.Length
            $returned[0].sha256 | Should -Be (Get-TestSha256 $diskBytes)
            [Convert]::ToBase64String([byte[]]$returned[0].bytes) | Should -Be ([Convert]::ToBase64String($diskBytes))
        }

        $skillReadback = @($readback | Where-Object { $_.path -ceq 'SKILL.md' })[0]
        [System.Text.Encoding]::UTF8.GetString([byte[]]$skillReadback.bytes) | Should -Be 'Content changed on installed filesystem.'
        Should -Invoke Read-InstalledFileBytes -Times 2 -Exactly

        $readbackZipPath = Join-Path $TestDrive ("readback-$([guid]::NewGuid().ToString('N')).zip")
        $readbackZipFiles = @($readback | ForEach-Object { [pscustomobject]@{ path = [string]$_.readbackPath; bytes = [byte[]]$_.bytes; byteLength = [long]$_.byteLength; sha256 = [string]$_.sha256 } })
        Write-DeterministicZip -Path $readbackZipPath -Files $readbackZipFiles -PrefixProperty 'path'
        $readbackArchive = [System.IO.Compression.ZipFile]::OpenRead($readbackZipPath)
        try {
            $zipEntries = @($readbackArchive.Entries | Sort-Object -Property FullName -CaseSensitive)
            $zipEntries.Count | Should -Be $diskFiles.Count
            foreach ($zipEntry in $zipEntries) {
                $expectedFile = @($readback | Where-Object { $_.readbackPath -ceq $zipEntry.FullName })
                $expectedFile | Should -HaveCount 1
                $zipBytes = Read-ZipEntryBytes -Entry $zipEntry
                $zipBytes.Length | Should -Be $expectedFile[0].byteLength
                (Get-Sha256Bytes -Bytes $zipBytes) | Should -Be $expectedFile[0].sha256
                [Convert]::ToBase64String($zipBytes) | Should -Be ([Convert]::ToBase64String([byte[]]$expectedFile[0].bytes))
            }
            $skillZipEntry = @($zipEntries | Where-Object { $_.FullName -ceq 'work-with-jira/SKILL.md' })[0]
            [System.Text.Encoding]::UTF8.GetString([byte[]](Read-ZipEntryBytes -Entry $skillZipEntry)) | Should -Be 'Content changed on installed filesystem.'
        }
        finally { $readbackArchive.Dispose() }
    }

    # Scenario: The same Unicode paths are packaged under Windows cultures with different collation rules.
    # Purpose: Keep ZIP entry order and artifact bytes stable for a pinned package.
    It 'UnitT46_Writes Unicode ZIP entries in ordinal order across cultures' {
        $functionText = Get-BuilderFunctionDefinitions -Names @('Write-DeterministicZip')
        . ([scriptblock]::Create($functionText))
        $files = @(
            [pscustomobject]@{ path = 'ä.txt'; bytes = [System.Text.Encoding]::UTF8.GetBytes('umlaut') }
            [pscustomobject]@{ path = 'z.txt'; bytes = [System.Text.Encoding]::UTF8.GetBytes('zed') }
        )
        $originalCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
        $hashes = @()
        try {
            foreach ($cultureName in @('en-US', 'sv-SE')) {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo($cultureName)
                $archivePath = Join-Path $TestDrive ("ordinal-$cultureName-$([guid]::NewGuid().ToString('N')).zip")
                Write-DeterministicZip -Path $archivePath -Files $files -PrefixProperty 'path'
                $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
                try { @($archive.Entries | ForEach-Object FullName) | Should -Be @('z.txt', 'ä.txt') }
                finally { $archive.Dispose() }
                $hashes += (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
            }
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture }
        $hashes[0] | Should -Be $hashes[1]
    }

    # Scenario: A local loader reads the same Unicode package under different Windows cultures.
    # Purpose: Keep the readback inventory order stable in the generated manifest.
    It 'UnitT47_Returns loader readback files in ordinal order across cultures' {
        $functionText = Get-BuilderFunctionDefinitions -Names @(
            'Get-Sha256Bytes', 'Assert-SafePortablePath', 'Read-ZipEntryBytes',
            'Read-InstalledFileBytes', 'Invoke-LocalLoaderReadback', 'Write-DeterministicZip'
        )
        . ([scriptblock]::Create($functionText))
        $files = @(
            [pscustomobject]@{ path = 'SKILL.md'; bytes = [System.Text.Encoding]::UTF8.GetBytes('skill') }
            [pscustomobject]@{ path = 'ä.txt'; bytes = [System.Text.Encoding]::UTF8.GetBytes('umlaut') }
            [pscustomobject]@{ path = 'z.txt'; bytes = [System.Text.Encoding]::UTF8.GetBytes('zed') }
        )
        $originalCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            foreach ($cultureName in @('en-US', 'sv-SE')) {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo($cultureName)
                $archivePath = Join-Path $TestDrive ("loader-$cultureName-$([guid]::NewGuid().ToString('N')).zip")
                $installRoot = Join-Path $TestDrive ("loader-install-$cultureName-$([guid]::NewGuid().ToString('N'))")
                Write-DeterministicZip -Path $archivePath -Files $files -PrefixProperty 'path'
                $readback = @(Invoke-LocalLoaderReadback -UploadPath $archivePath -InstallRoot $installRoot -SkillId 'work-with-jira')
                @($readback | ForEach-Object path) | Should -Be @('SKILL.md', 'z.txt', 'ä.txt')
            }
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $originalCulture }
    }

    # Scenario: Two Catalog or Lock records claim the same stable Skill ID.
    # Purpose: Prevent ambiguous first-wins or last-wins selection.
    It 'UnitT50_Fails closed on a duplicate stable Skill ID' {
        $fixture = New-AtlassianFixture -DuplicateSkillId
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'duplicate'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: The central Lock declares a schema version this consumer has not implemented.
    # Purpose: Avoid guessing how a future source mapping should be projected.
    It 'UnitT60_Fails closed on an unknown central Lock schema' {
        $fixture = New-AtlassianFixture -UnknownSchema
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'schema'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: The selected source ID resolves to a different repository from the consumer selection.
    # Purpose: Prevent packaging from an unapproved or substituted source owner.
    It 'UnitT70_Fails closed when the selected source repository differs' {
        $fixture = New-AtlassianFixture -WrongSource
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'source'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: A source archive's bytes differ from its central Lock archive hash.
    # Purpose: Bind package content to the immutable source archive rather than a mutable branch or filename.
    It 'UnitT80_Fails closed when the source archive hash is stale' {
        $fixture = New-AtlassianFixture -WrongArchiveHash
        $outputPath = Join-Path $fixture.root 'out'
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        $result.output | Should -Match 'archive hash'
        Test-Path -LiteralPath $outputPath | Should -BeFalse
    }

    # Scenario: The requested output directory already contains a private file.
    # Purpose: Refuse replacement while preserving the user's existing bytes.
    It 'UnitT90_Refuses to overwrite an existing output directory' {
        $fixture = New-AtlassianFixture
        $outputPath = Join-Path $fixture.root 'out'
        New-Item -ItemType Directory -Path $outputPath | Out-Null
        $marker = Join-Path $outputPath 'private.txt'
        [System.IO.File]::WriteAllText($marker, 'keep-existing')
        $result = Invoke-AtlassianBuilder $fixture $outputPath
        $result.exitCode | Should -Not -Be 0
        Get-Content -Raw -LiteralPath $marker | Should -Be 'keep-existing'
    }
}
