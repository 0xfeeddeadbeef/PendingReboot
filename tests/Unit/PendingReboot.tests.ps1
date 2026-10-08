#region HEADER
$script:projectPath = "$PSScriptRoot\..\.." | Convert-Path
$script:modulePath = Get-ChildItem -Path "$script:projectPath\*\*.psd1" | Where-Object -FilterScript {
        ($_.Directory.Name -match 'source|src' -or $_.Directory.Name -eq $_.BaseName) -and
        $(try { Test-ModuleManifest -Path $_.FullName -ErrorAction Stop } catch { $false })
    } | Select-Object -First 1 -ExpandProperty FullName
$script:projectName = (Split-Path -Path $script:modulePath -Leaf) -replace '\.psd1$'

Remove-Module -Name $script:projectName -Force -ErrorAction 'SilentlyContinue'
Import-Module $script:modulePath -Force -ErrorAction 'Stop'
#endregion HEADER

InModuleScope $script:projectName {
    Describe 'Test-PendingReboot' {
        Context 'CMM Client Utilities error handling' {
            It 'Attempts to query CCM Client Utilities but fails with a warning' {
                Mock -CommandName Invoke-CimMethod -ParameterFilter { $MethodName -eq 'DetermineifRebootPending' } -MockWith {
                    throw 'this is a test (CCM)'
                }
                Test-PendingReboot -ErrorVariable err
                $err.Count | Should -Not -Be 0
            }
        }

        Context 'Generic error handling' {
            It 'Attempts to query the registry via CIM but fails with error' {
                Mock -CommandName Invoke-CimMethod -MockWith { throw 'this is a test' }
                Test-PendingReboot -ErrorVariable err
                $err.Count | Should -Not -Be 0
            }
        }

        Context 'Testing specific number of Invoke-CimMethod cmdlet calls' {
            BeforeAll {
                Mock -Verifiable -CommandName Invoke-CimMethod -MockWith {}
            }

            It 'Queries the registry/CCM via Invoke-CimMethod, seven times' {
                Test-PendingReboot
                Assert-MockCalled -CommandName Invoke-CimMethod -Times 7 -Exactly -Scope It
            }

            It 'Queries the registry/CCM via Invoke-CimMethod, skipping PendingFileRenameOperations, six times' {
                Test-PendingReboot -SkipPendingFileRenameOperationsCheck
                Assert-MockCalled -CommandName Invoke-CimMethod -Times 6 -Exactly -Scope It
            }

            It 'Queries the registry via Invoke-CimMethod, skipping CCM Client Utilities, six times' {
                Test-PendingReboot -SkipConfigurationManagerClientCheck
                Assert-MockCalled -CommandName Invoke-CimMethod -Times 6 -Exactly -Scope It
            }

            It 'Queries the registry via Invoke-CimMethod, skipping both PFRO and CCM, five times' {
                Test-PendingReboot -SkipConfigurationManagerClientCheck -SkipPendingFileRenameOperationsCheck
                Assert-MockCalled -CommandName Invoke-CimMethod -Times 5 -Exactly -Scope It
            }

            It 'Queries the registry/CCM via Invoke-CimMethod with Alternate Credentials, seven times' {
                Mock -CommandName New-CimSession -MockWith { 'MockCimSession' }
                Mock -CommandName Remove-CimSession -MockWith {}
                $password = ConvertTo-SecureString -String 'superSecretPassword' -AsPlainText -Force
                $psCredential = New-Object -TypeName System.Management.Automation.PSCredential -ArgumentList @('userName', $password)
                Test-PendingReboot -Credential $psCredential
                Assert-MockCalled -CommandName Invoke-CimMethod -Times 7 -Exactly -ParameterFilter { $CimSession }
                Assert-MockCalled -CommandName New-CimSession -Times 1 -Exactly
                Assert-MockCalled -CommandName Remove-CimSession -Times 1 -Exactly
            }
        }

        Context 'PSCustomObject Output all true' {
            BeforeAll {
                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Component Based Servicing\" } -MockWith {
                    return @{
                        sNames = @('CapabilityIndex', 'RebootPending', 'ComponentDetect', 'DelayedPackages', 'Features on Demand')
                    }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Auto Update\" } -MockWith {
                    return @{
                        sNames = @('CommitRequired', 'LastOnlineScanTimeForAppCategory', 'Power', 'RebootRequired', 'RequestedAppCategories')
                    }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Netlogon" } -MockWith {
                    return @{
                        sNames = @('JoinDomain', 'AvoidSpnSet')
                    }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*ActiveComputerName\" } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*\ComputerName\" } -MockWith {
                    return @{ sValue = 'NewComputerName' }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Session Manager\" } -MockWith {
                    return @{
                        sValue = "OldName, NewName"
                    }
                }

                Mock -Verifiable -CommandName Invoke-CimMethod -ParameterFilter { $MethodName -eq 'DetermineifRebootPending' } -MockWith {
                    return @{
                        ReturnValue         = 0
                        IsHardRebootPending = $true
                        RebootPending       = $true
                    }
                }
            }

            It 'Queries registry and returns a PSCustomObject (ComputerName & IsRebootPending)' {
                $result = Test-PendingReboot
                $result.ComputerName    | Should -Be $env:COMPUTERNAME
                $result.IsRebootPending | Should -Be $true
            }

            It 'Queries registry and returns a PSCustomObject (Detailed)' {
                $result = Test-PendingReboot -Detailed
                $result.ComputerName                     | Should -Be $env:COMPUTERNAME
                $result.ComponentBasedServicing          | Should -Be $true
                $result.PendingComputerRenameDomainJoin  | Should -Be $true
                $result.PendingFileRenameOperations      | Should -Be $true
                $result.PendingFileRenameOperationsValue | Should -Be "OldName, NewName"
                $result.SystemCenterConfigManager        | Should -Be $true
                $result.WindowsUpdateAutoUpdate          | Should -Be $true
                $result.IsRebootPending                  | Should -Be $true
            }
        }

        Context 'PSCustomObject Output all false' {
            BeforeAll {
                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Component Based Servicing\" } -MockWith {
                    return @{
                        sNames = @('CapabilityIndex', 'ComponentDetect', 'DelayedPackages', 'Features on Demand')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Auto Update\" } -MockWith {
                    return @{
                        sNames = @('CommitRequired', 'LastOnlineScanTimeForAppCategory', 'Power', 'RequestedAppCategories')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Netlogon" } -MockWith {
                    return @{
                        sNames = @('Parameters')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*ActiveComputerName\" } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*\ComputerName\" } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Session Manager\" } -MockWith {
                    return @{
                        sValue = $null
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $MethodName -eq 'DetermineifRebootPending' } -MockWith {
                    return @{
                        ReturnValue         = 0
                        IsHardRebootPending = $false
                        RebootPending       = $false
                    }
                }
            }

            It 'Queries registry and returns a PSCustomObject (ComputerName & IsRebootPending)' {
                $result = Test-PendingReboot
                $result.ComputerName    | Should -Be $env:COMPUTERNAME
                $result.IsRebootPending | Should -Be $false
            }

            It 'Queries registry and returns a PSCustomObject (Detailed)' {
                $result = Test-PendingReboot -Detailed
                $result.ComputerName                     | Should -Be $env:COMPUTERNAME
                $result.ComponentBasedServicing          | Should -Be $false
                $result.PendingComputerRenameDomainJoin  | Should -Be $false
                $result.PendingFileRenameOperations      | Should -Be $false
                $result.PendingFileRenameOperationsValue | Should -Be $null
                $result.SystemCenterConfigManager        | Should -Be $false
                $result.WindowsUpdateAutoUpdate          | Should -Be $false
                $result.IsRebootPending                  | Should -Be $false
            }
        }

        Context 'Different output values from multiple ComputerName parameter values' {
            BeforeAll {
                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Component Based Servicing\" -and $ComputerName -eq 'WKS01'} -MockWith {
                    return @{
                        sNames = @('CapabilityIndex', 'ComponentDetect', 'DelayedPackages', 'Features on Demand')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Component Based Servicing\" -and $ComputerName -eq 'WKS02'} -MockWith {
                    return @{
                        sNames = @('CapabilityIndex', 'ComponentDetect', 'DelayedPackages', 'Features on Demand', 'RebootPending')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Auto Update\" -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{
                        sNames = @('CommitRequired', 'LastOnlineScanTimeForAppCategory', 'Power', 'RequestedAppCategories')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Auto Update\" -and $ComputerName -eq 'WKS02' } -MockWith {
                    return @{
                        sNames = @('CommitRequired', 'LastOnlineScanTimeForAppCategory', 'Power', 'RebootRequired', 'RequestedAppCategories')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Netlogon" -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{
                        sNames = @('Parameters')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Netlogon" -and $ComputerName -eq 'WKS02' } -MockWith {
                    return @{
                        sNames = @('AvoidSpnSet', 'JoinDomain', 'Parameters')
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*ActiveComputerName\" -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*ActiveComputerName\" -and $ComputerName -eq 'WKS02' } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*\ComputerName\" -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{ sValue = 'ActiveComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*\ComputerName\" -and $ComputerName -eq 'WKS02' } -MockWith {
                    return @{ sValue = 'NewComputerName' }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Session Manager\" -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{
                        sValue = $null
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $Arguments.sSubKeyName -like "*Session Manager\" -and $ComputerName -eq 'WKS02' } -MockWith {
                    return @{
                        sValue = 'NewName, OldName'
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $MethodName -eq 'DetermineifRebootPending' -and $ComputerName -eq 'WKS01' } -MockWith {
                    return @{
                        ReturnValue         = 0
                        IsHardRebootPending = $false
                        RebootPending       = $false
                    }
                }

                Mock -CommandName Invoke-CimMethod -ParameterFilter { $MethodName -eq 'DetermineifRebootPending' -and $ComputerName -eq 'WKS02' } -MockWith {
                    throw 'CCM is not present on WKS02'
                }
            }

            It 'Queries registry and returns a PSCustomObject (ComputerName & IsRebootPending)' {
                $result = Test-PendingReboot -ComputerName 'WKS01', 'WKS02'
                $result[0].ComputerName    | Should -Be 'WKS01'
                $result[0].IsRebootPending | Should -Be $false

                $result[1].ComputerName    | Should -Be 'WKS02'
                $result[1].IsRebootPending | Should -Be $true
            }

            It 'Queries registry and returns a PSCustomObject (Detailed)' {
                $result = Test-PendingReboot -ComputerName 'WKS01', 'WKS02' -Detailed
                $result[0].ComputerName                     | Should -Be 'WKS01'
                $result[0].ComponentBasedServicing          | Should -Be $false
                $result[0].PendingComputerRenameDomainJoin  | Should -Be $false
                $result[0].PendingFileRenameOperations      | Should -Be $false
                $result[0].PendingFileRenameOperationsValue | Should -Be $null
                $result[0].SystemCenterConfigManager        | Should -Be $false
                $result[0].WindowsUpdateAutoUpdate          | Should -Be $false
                $result[0].IsRebootPending                  | Should -Be $false

                $result[1].ComputerName                     | Should -Be 'WKS02'
                $result[1].ComponentBasedServicing          | Should -Be $true
                $result[1].PendingComputerRenameDomainJoin  | Should -Be $true
                $result[1].PendingFileRenameOperations      | Should -Be $true
                $result[1].PendingFileRenameOperationsValue | Should -Be 'NewName, OldName'
                $result[1].SystemCenterConfigManager        | Should -Be $null
                $result[1].WindowsUpdateAutoUpdate          | Should -Be $true
                $result[1].IsRebootPending                  | Should -Be $true
            }
        }
    }
}
