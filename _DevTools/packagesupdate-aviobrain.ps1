$ErrorActionPreference = 'Stop'

$solutionRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$excludedPathPattern = '(?i)(?:^|[\\/])(?:\.git|\.vs|bin|obj|packages|_DevTools)(?:[\\/]|$)'
$projects = @(Get-ChildItem -Path $solutionRoot -Recurse -Filter '*.csproj' -File | Where-Object {
    $_.FullName -notmatch $excludedPathPattern
})

if ($projects.Count -eq 0) {
    throw "No project files found under '$solutionRoot'."
}

$updates = @()
foreach ($project in $projects) {
    [xml]$projectXml = Get-Content -LiteralPath $project.FullName -Raw
    $packageIds = @($projectXml.SelectNodes("//*[local-name()='PackageReference']") | ForEach-Object {
        $packageId = $_.GetAttribute('Include')
        if (-not $packageId) {
            $packageId = $_.GetAttribute('Update')
        }
        if ($packageId -like 'AvioBrain.*') {
            $packageId
        }
    } | Sort-Object -Unique)

    foreach ($packageId in $packageIds) {
        $updates += [pscustomobject]@{
            Project = $project.FullName
            Package = $packageId
        }
    }
}

if ($updates.Count -eq 0) {
    Write-Host "No AvioBrain.* PackageReference entries found under '$solutionRoot'. Nothing to update."
    return
}

Push-Location $solutionRoot
try {
    foreach ($update in $updates) {
        Write-Host "Updating $($update.Package) in '$($update.Project)' to the latest stable version..."
        & dotnet add $update.Project package $update.Package
        if ($LASTEXITCODE -ne 0) {
            throw "dotnet add failed for '$($update.Package)' in '$($update.Project)' with exit code $LASTEXITCODE."
        }
    }
}
finally {
    Pop-Location
}

Write-Host "Updated $($updates.Count) AvioBrain package reference(s)."
