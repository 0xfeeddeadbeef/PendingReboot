#region HEADER
BeforeDiscovery {
    $script:projectPath = "$PSScriptRoot\..\.." | Convert-Path
    $script:modulePath = Get-ChildItem -Path "$script:projectPath\*\*.psd1" | Where-Object -FilterScript {
            ($_.Directory.Name -match 'source|src' -or $_.Directory.Name -eq $_.BaseName) -and
            $(try { Test-ModuleManifest -Path $_.FullName -ErrorAction Stop } catch { $false })
        } | Select-Object -First 1 -ExpandProperty FullName
    $script:projectName = (Split-Path -Path $script:modulePath -Leaf) -replace '\.psd1$'
    $script:sourceDir = Split-Path -Path $script:modulePath -Parent
    $script:testCase = Get-ChildItem -Path $script:sourceDir -Include *.ps1, *.psm1, *.psd1 -Recurse | ForEach-Object { @{file = $_} }
}

BeforeAll {
    $script:projectPath = "$PSScriptRoot\..\.." | Convert-Path
    $script:modulePath = Get-ChildItem -Path "$script:projectPath\*\*.psd1" | Where-Object -FilterScript {
            ($_.Directory.Name -match 'source|src' -or $_.Directory.Name -eq $_.BaseName) -and
            $(try { Test-ModuleManifest -Path $_.FullName -ErrorAction Stop } catch { $false })
        } | Select-Object -First 1 -ExpandProperty FullName
    $script:projectName = (Split-Path -Path $script:modulePath -Leaf) -replace '\.psd1$'

    Remove-Module -Name $script:projectName -Force -ErrorAction 'SilentlyContinue'
    Import-Module $script:modulePath -Force -ErrorAction 'Stop'
}
#endregion HEADER

Describe 'Module Manifest Tests' {
    It 'Passes Test-ModuleManifest' {
        Test-ModuleManifest -Path $script:modulePath | Should -Not -BeNullOrEmpty
        $? | Should -Be $true
    }
}

Describe "General project validation: $($script:projectName)" {
    It "Script <file> should be valid powershell" -TestCases $script:testCase {
        param($file)

        $file.fullname | Should -Exist

        $contents = Get-Content -Path $file.fullname -ErrorAction Stop
        $errors = $null
        $null = [System.Management.Automation.PSParser]::Tokenize($contents, [ref]$errors)
        $errors.Count | Should -Be 0
    }
}
