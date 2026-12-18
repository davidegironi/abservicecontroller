[CmdletBinding()]
param(
    [string]$ProjectRoot,
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$scriptDirectory = $PSScriptRoot
if (-not $scriptDirectory) {
    $scriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if (-not $ProjectRoot) {
    $ProjectRoot = Split-Path -Parent $scriptDirectory
}
$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
    throw "Project root does not exist: '$ProjectRoot'."
}

if (-not $OutputPath) {
    $OutputPath = Join-Path $ProjectRoot 'License\LICENSE-THIRDPARTY.md'
} elseif (-not [System.IO.Path]::IsPathRooted($OutputPath)) {
    $OutputPath = Join-Path $ProjectRoot $OutputPath
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)

$excludedPathPattern = '(?i)(?:^|[\\/])(?:\.git|\.vs|bin|obj|packages|_DevTools)(?:[\\/]|$)'
$projects = @(Get-ChildItem -Path $ProjectRoot -Recurse -Filter '*.csproj' -File | Where-Object {
    $_.FullName -notmatch $excludedPathPattern
})
if ($projects.Count -eq 0) {
    throw "No project files found under '$ProjectRoot'."
}

function Get-NuGetLicenseMetadata {
    param([string]$PackageId, [string]$Version)

    $packagePath = Join-Path (Join-Path (Join-Path $env:USERPROFILE '.nuget\packages') $PackageId.ToLowerInvariant()) $Version.ToLowerInvariant()
    if (Test-Path -LiteralPath $packagePath -PathType Container) {
        $nuspec = Get-ChildItem -LiteralPath $packagePath -Filter '*.nuspec' -File | Select-Object -First 1
        if ($nuspec) {
            try {
                [xml]$spec = Get-Content -LiteralPath $nuspec.FullName -Raw
                $licenseNode = $spec.SelectSingleNode("//*[local-name()='metadata']/*[local-name()='license']")
                if ($licenseNode) {
                    $licenseValue = $licenseNode.InnerText.Trim()
                    $licenseType = $licenseNode.GetAttribute('type')
                    if ($licenseType -eq 'expression' -and $licenseValue) {
                        return [pscustomobject]@{ License = $licenseValue; Status = 'NuGet expression; verify package terms' }
                    }
                    if ($licenseType -eq 'file' -and $licenseValue) {
                        $licenseFile = Join-Path $packagePath $licenseValue
                        if (Test-Path -LiteralPath $licenseFile -PathType Leaf) {
                            return [pscustomobject]@{ License = "Package license file: $licenseValue"; Status = 'License file found in NuGet cache; not copied' }
                        }
                        return [pscustomobject]@{ License = "Package license file: $licenseValue"; Status = 'License file missing from cache; manual review required' }
                    }
                }
                $licenseUrlNode = $spec.SelectSingleNode("//*[local-name()='metadata']/*[local-name()='licenseUrl']")
                if ($licenseUrlNode -and $licenseUrlNode.InnerText.Trim()) {
                    return [pscustomobject]@{ License = $licenseUrlNode.InnerText.Trim(); Status = 'URL only; manual review required' }
                }
            } catch {
                return [pscustomobject]@{ License = 'Metadata could not be parsed'; Status = 'Manual review required' }
            }
        }
    }
    return [pscustomobject]@{ License = 'Not found in local NuGet metadata'; Status = 'Manual review required' }
}

function Get-ProjectAssetsInventory {
    param([string]$ProjectPath)

    $assetsPath = Join-Path (Split-Path -Parent $ProjectPath) 'obj\project.assets.json'
    if (-not (Test-Path -LiteralPath $assetsPath -PathType Leaf)) {
        throw "Restored assets file not found: '$assetsPath'."
    }
    try {
        $assets = Get-Content -LiteralPath $assetsPath -Raw | ConvertFrom-Json
    } catch {
        throw "Could not parse restored assets file '$assetsPath': $_"
    }

    $frameworks = @()
    foreach ($dependencyGroup in $assets.projectFileDependencyGroups.PSObject.Properties) {
        $target = $assets.targets.PSObject.Properties[$dependencyGroup.Name]
        if (-not $target) { continue }
        $directIds = @($dependencyGroup.Value | ForEach-Object {
            if ($_ -match '^([^\s]+)') { $matches[1] }
        })
        $directPackages = @()
        $transitivePackages = @()
        foreach ($targetPackage in $target.Value.PSObject.Properties) {
            if ($targetPackage.Value.type -ne 'package') { continue }
            $separator = $targetPackage.Name.LastIndexOf('/')
            if ($separator -lt 1) { continue }
            $packageId = $targetPackage.Name.Substring(0, $separator)
            $resolvedVersion = $targetPackage.Name.Substring($separator + 1)
            $package = [pscustomobject]@{ id = $packageId; resolvedVersion = $resolvedVersion; requestedVersion = $null }
            if ($directIds -contains $packageId) {
                $directPackages += $package
            } else {
                $transitivePackages += $package
            }
        }
        $frameworks += [pscustomobject]@{
            framework = $dependencyGroup.Name
            topLevelPackages = @($directPackages)
            transitivePackages = @($transitivePackages)
        }
    }
    if ($frameworks.Count -eq 0) {
        throw "No target frameworks found in restored assets file '$assetsPath'."
    }
    return [pscustomobject]@{ projects = @([pscustomobject]@{ frameworks = @($frameworks) }) }
}

$entries = @{}
$legacyProjects = @()
$projectWarnings = @()
$assetsFallbackProjects = @()
$projectCount = 0
foreach ($project in $projects) {
    $projectCount++
    try {
        $projectXmlText = Get-Content -LiteralPath $project.FullName -Raw
        if (-not $projectXmlText -or -not $projectXmlText.Trim()) {
            $projectWarnings += "$($project.Name): empty project file skipped"
            continue
        }
        [xml]$projectXml = $projectXmlText
    } catch {
        $projectWarnings += "$($project.Name): invalid project XML skipped"
        continue
    }
    $hasPackageReferences = $projectXml.SelectNodes("//*[local-name()='PackageReference']").Count -gt 0
    $packagesConfig = Join-Path $project.DirectoryName 'packages.config'

    if ($hasPackageReferences) {
        $jsonOutput = & dotnet list $project.FullName package --include-transitive --format json 2>&1
        $listExitCode = $LASTEXITCODE
        $inventory = $null
        if ($listExitCode -ne 0) {
            Write-Host "Restoring '$($project.Name)' before retrying NuGet inventory..."
            $restoreOutput = & dotnet restore $project.FullName --verbosity quiet 2>&1
            $restoreExitCode = $LASTEXITCODE
            if ($restoreExitCode -ne 0) {
                $restoreDetails = ($restoreOutput | ForEach-Object { [string]$_ }) -join [System.Environment]::NewLine
                throw "dotnet restore failed for '$($project.FullName)' (exit code $restoreExitCode): $restoreDetails"
            }
            $jsonOutput = & dotnet list $project.FullName package --include-transitive --format json 2>&1
            $listExitCode = $LASTEXITCODE
            if ($listExitCode -ne 0) {
                $listDetails = ($jsonOutput | ForEach-Object { [string]$_ }) -join [System.Environment]::NewLine
                try {
                    $inventory = Get-ProjectAssetsInventory -ProjectPath $project.FullName
                    $assetsFallbackProjects += [string]$project.Name
                    Write-Host "Using restored project.assets.json for '$($project.Name)' because dotnet list package could not read this project."
                } catch {
                    throw "dotnet list package failed after restore for '$($project.FullName)' (exit code $listExitCode): $listDetails`nAssets fallback failed: $_"
                }
            }
        }
        if (-not $inventory) {
            $jsonText = $jsonOutput -join [System.Environment]::NewLine
            try {
                $inventory = $jsonText | ConvertFrom-Json
            } catch {
                throw "Could not parse dotnet package inventory for '$($project.FullName)': $_"
            }
        }

        foreach ($framework in $inventory.projects[0].frameworks) {
            foreach ($packageGroup in @(@{ Name = 'topLevelPackages'; Type = 'Direct' }, @{ Name = 'transitivePackages'; Type = 'Transitive' })) {
                foreach ($package in $framework.($packageGroup.Name)) {
                    $version = $package.resolvedVersion
                    if (-not $version) { $version = $package.requestedVersion }
                    if (-not $version) { $version = 'unknown' }
                    $key = "$($package.id)|$version"
                    if (-not $entries.ContainsKey($key)) {
                        $entries[$key] = @{ Package = $package.id; Version = $version; Types = @(); Frameworks = @(); Projects = @() }
                    }
                    $entry = $entries[$key]
                    $entry.Types += $packageGroup.Type
                    $entry.Frameworks += [string]$framework.framework
                    $entry.Projects += [string]$project.Name
                }
            }
        }
    } elseif (Test-Path -LiteralPath $packagesConfig -PathType Leaf) {
        [xml]$config = Get-Content -LiteralPath $packagesConfig -Raw
        $legacyProjects += [string]$project.Name
        foreach ($package in $config.SelectNodes("//*[local-name()='packages']/*[local-name()='package']")) {
            $packageId = $package.GetAttribute('id')
            $version = $package.GetAttribute('version')
            $framework = $package.GetAttribute('targetFramework')
            if (-not $framework) { $framework = 'unspecified' }
            $key = "$packageId|$version"
            if (-not $entries.ContainsKey($key)) {
                $entries[$key] = @{ Package = $packageId; Version = $version; Types = @(); Frameworks = @(); Projects = @() }
            }
            $entry = $entries[$key]
            $entry.Types += 'Direct (packages.config)'
            $entry.Frameworks += $framework
            $entry.Projects += [string]$project.Name
        }
    }
}

if ($entries.Count -eq 0) {
    throw "No NuGet package references were found under '$ProjectRoot'; output was not generated."
}

function ConvertTo-MarkdownCell {
    param([object]$Value)
    return (([string]$Value -replace '\|', '\|' -replace '[\r\n]+', ' ').Trim())
}

$lines = New-Object 'System.Collections.Generic.List[string]'
$lines.Add('# Third-party notices')
$lines.Add('')
$lines.Add('Generated from the NuGet dependency graphs for projects under this ABAPIHF folder.')
$lines.Add('This is an inventory aid, not a legal review or a check for newer package versions.')
$lines.Add('NuGet license metadata is a starting point only. Confirm applicable license and NOTICE obligations before distribution.')
$lines.Add('Existing license text files under `License/Third-Party` are not modified by this script.')
$lines.Add('')
$lines.Add("Projects scanned: $projectCount. Package/version entries: $($entries.Count).")
if ($projectWarnings.Count -gt 0) {
    $warningList = ($projectWarnings | Sort-Object -Unique) -join '; '
    $lines.Add("Projects skipped: $warningList.")
}
if ($assetsFallbackProjects.Count -gt 0) {
    $fallbackList = ($assetsFallbackProjects | Sort-Object -Unique) -join ', '
    $lines.Add("Package inventory fallback: restored project.assets.json was used for $fallbackList because dotnet list package could not read those projects.")
}
if ($legacyProjects.Count -gt 0) {
    $legacyList = ($legacyProjects | Sort-Object -Unique) -join ', '
    $lines.Add("Legacy packages.config projects: $legacyList. Only listed direct packages are included; transitive dependencies are not expanded for these projects.")
}
$lines.Add('')
$lines.Add('| Package | Version | Dependency type | Target framework(s) | Project(s) | NuGet license metadata | Review status |')
$lines.Add('| --- | --- | --- | --- | --- | --- | --- |')
foreach ($key in ($entries.Keys | Sort-Object)) {
    $entry = $entries[$key]
    $metadata = Get-NuGetLicenseMetadata -PackageId $entry.Package -Version $entry.Version
    $types = ($entry.Types | Sort-Object -Unique) -join ', '
    $frameworks = ($entry.Frameworks | Sort-Object -Unique) -join ', '
    $projectNames = ($entry.Projects | Sort-Object -Unique) -join ', '
    $lines.Add('| ' + (ConvertTo-MarkdownCell $entry.Package) + ' | ' + (ConvertTo-MarkdownCell $entry.Version) + ' | ' + (ConvertTo-MarkdownCell $types) + ' | ' + (ConvertTo-MarkdownCell $frameworks) + ' | ' + (ConvertTo-MarkdownCell $projectNames) + ' | ' + (ConvertTo-MarkdownCell $metadata.License) + ' | ' + (ConvertTo-MarkdownCell $metadata.Status) + ' |')
}

$outputDirectory = Split-Path -Parent $OutputPath
$thirdPartyRoot = Join-Path $ProjectRoot 'License\Third-Party'
$existingLicenseFiles = @()
if (Test-Path -LiteralPath $thirdPartyRoot -PathType Container) {
    $outputDirectoryUri = [System.Uri]::new($outputDirectory + [System.IO.Path]::DirectorySeparatorChar)
    $existingLicenseFiles = @(Get-ChildItem -LiteralPath $thirdPartyRoot -Recurse -Filter 'License.txt' -File | ForEach-Object {
        $displayPath = $_.FullName.Substring($ProjectRoot.Length).TrimStart([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
        $displayPath = $displayPath.Replace([System.IO.Path]::DirectorySeparatorChar, '/')
        $linkPath = $outputDirectoryUri.MakeRelativeUri([System.Uri]::new($_.FullName)).ToString()
        [pscustomobject]@{ Display = $displayPath; Link = $linkPath }
    } | Sort-Object Display)
}
$lines.Add('')
$lines.Add('## Existing bundled license text files')
$lines.Add('')
if ($existingLicenseFiles.Count -eq 0) {
    $lines.Add('No `License.txt` files were found under `License/Third-Party`.')
} else {
    foreach ($licenseFile in $existingLicenseFiles) {
        $lines.Add('- [' + $licenseFile.Display + '](' + $licenseFile.Link + ')')
    }
}
$lines.Add('')
$lines.Add('## Review notes')
$lines.Add('')
$lines.Add('- Rows marked for manual review need a confirmed license identifier or source and any required attribution/NOTICE text.')
$lines.Add('- This inventory includes test and sample projects found under the folder as well as library/service projects; assess the actual release contents before shipping notices.')
$lines.Add('- Manually copied DLLs, bundled source, and non-NuGet components are not inferred by this script and need separate review.')
$lines.Add('- The script does not copy, replace, or delete license texts.')
$lines.Add('')

if (-not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
Set-Content -LiteralPath $OutputPath -Value $lines -Encoding UTF8
Write-Host "Generated $($entries.Count) package/version entries from $projectCount project(s): $OutputPath"
