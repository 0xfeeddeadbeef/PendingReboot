# Code Review: `Test-PendingReboot`

**File:** [source/Public/Test-PendingReboot.ps1](../source/Public/Test-PendingReboot.ps1)
**Revision:** `317e544` on `feature/pwsh` ("Fix pending computer rename check")
**Reviewed:** 2026-10-08

Findings marked **Verified** were reproduced on a local Windows host (PowerShell 7, Pester 6.2.0). PSScriptAnalyzer reports no findings for this file.

## Summary

The function is readable, and moving it to CIM was the right call. However, four high-severity defects make its results unreliable:

- The computer-rename check can never return `True`.
- The function can close a CIM session owned by the caller.
- Variables from the caller's scope can leak into the result.
- Unreachable computers are dropped without an error.

Five of the 13 unit tests currently fail. The tests that pass mock the registry in ways that hide the rename bug.

| # | Severity | Finding | Verified |
|---|----------|---------|----------|
| 1 | High | Rename check uses `GetMultiStringValue` on a `REG_SZ` value, so it always returns `False` | Yes |
| 2 | High | `finally` block removes the caller's `$cimSession` | Yes |
| 3 | High | Skipped checks read same-named variables from the caller's scope, producing false positives | Yes |
| 4 | High | Per-computer failures go only to the Verbose stream; no object and no error are emitted | Yes |
| 5 | Medium | `-Switch:$false` is treated as if the switch were present | Yes |
| 6 | Medium | `StdRegProv` `ReturnValue` is ignored, so "access denied" reads as "no reboot pending" | No (code inspection) |
| 7 | Medium | `New-CimSession` failure is non-terminating and produces a misleading follow-up error | No (code inspection) |
| 8 | Medium | Each remote query opens a new WinRM connection (6–7 per computer) | No (code inspection) |
| 9 | Low | Post-processing of `PendingFileRenameOperations` discards the source/destination pairing | No (code inspection) |
| 10 | Low | A single splat hashtable is mutated in sequence, so the order of the blocks matters | No (code inspection) |
| 11 | Low | Comment-based help is inaccurate in several places | No (code inspection) |
| 12 | Low | Minor issues (see section) | No (code inspection) |

---

## High

### 1. Pending computer rename is never detected

[Test-PendingReboot.ps1#L185](../source/Public/Test-PendingReboot.ps1#L185) changes `MethodName` to `GetMultiStringValue` before both `ComputerName` reads. However, `...\ActiveComputerName\ComputerName` and `...\ComputerName\ComputerName` are `REG_SZ` values, not `REG_MULTI_SZ`. On this host:

```text
GetMultiStringValue -> ReturnValue 2147749893 (0x80041005 WBEM_E_TYPE_MISMATCH), sValue = $null
GetStringValue      -> ReturnValue 0,                                       sValue = KUNCHONG
```

Both reads return `$null`, so [line 192](../source/Public/Test-PendingReboot.ps1#L192) always evaluates `$null -ne $null` as `$false`. Before `317e544`, the code compared two `CimMethodResult` objects, which are always unequal. The commit therefore changed the bug from "always pending" to "never pending" without fixing it.

**Fix:** use `GetStringValue` for the two `ComputerName` reads. Then set `GetMultiStringValue` explicitly for the `PendingFileRenameOperations` read, which currently gets that method name only by accident (see #10).

### 2. The caller's `$cimSession` is closed

`$cimSession` is assigned only when `-Credential` is bound ([line 162](../source/Public/Test-PendingReboot.ps1#L162)). In all other cases, `if ($cimSession)` in the `finally` block ([line 260](../source/Public/Test-PendingReboot.ps1#L260)) looks the name up through dynamic scoping. For a module function, that lookup reaches the global scope. `$cimSession` is a very common variable name in interactive sessions.

```powershell
$cimSession = New-CimSession ...   # Sessions before: 1
Test-PendingReboot                 # Sessions after:  0
```

**Fix:** set `$cimSession = $null` at the top of each loop iteration, before the `if`.

### 3. Skipped checks pick up variables from the caller's scope

`$registryPendingFileRenameOperations`, `$registryPendingFileRenameOperationsBool`, `$sccmClientSDK` and `$systemCenterConfigManager` are assigned only inside the conditional blocks ([L195-L203](../source/Public/Test-PendingReboot.ps1#L195-L203), [L206-L223](../source/Public/Test-PendingReboot.ps1#L206-L223)). When a check is skipped, the names resolve to the caller's scope:

```powershell
$systemCenterConfigManager = $true
$registryPendingFileRenameOperationsBool = $true
Test-PendingReboot -SkipConfigurationManagerClientCheck -SkipPendingFileRenameOperationsCheck -Detailed
# SystemCenterConfigManager   : True
# PendingFileRenameOperations : True
# IsRebootPending             : True    <-- false positive
```

Under `Set-StrictMode -Version Latest`, the same code throws instead.

**Fix:** initialize every result variable at the start of each iteration. Together with #2, this also guards against leaks between iterations if the code is refactored later.

### 4. Failures are swallowed

The outer `catch` ([line 256](../source/Public/Test-PendingReboot.ps1#L256)) writes only `Write-Verbose`. When the caller passes three computers and one is unreachable, they get two objects and no indication that anything went wrong:

```text
Test-PendingReboot -ComputerName nonexistent.invalid 2>&1  -> 0 objects, 0 error records
```

`-ErrorVariable` does capture the exceptions that were caught internally. That is why the unit tests pass (see [Tests](#tests)), but users who don't pass `-ErrorVariable` see nothing.

**Fix:** report a non-terminating error that identifies the target computer:

```powershell
catch
{
    $PSCmdlet.WriteError([System.Management.Automation.ErrorRecord]::new(
        $_.Exception, 'TestPendingRebootFailed',
        [System.Management.Automation.ErrorCategory]::ConnectionError, $computer))
}
```

This changes behavior that callers can observe, so it needs a CHANGELOG entry.

---

## Medium

### 5. `-Switch:$false` is treated as present

[Lines 195](../source/Public/Test-PendingReboot.ps1#L195), [206](../source/Public/Test-PendingReboot.ps1#L206) and [232](../source/Public/Test-PendingReboot.ps1#L232) test `$PSBoundParameters.ContainsKey(...)`. That returns `$true` for `-SkipPendingFileRenameOperationsCheck:$false`, a form that is common when parameters are splatted or forwarded from a wrapper. Verified: with `:$false`, the PFRO check is still skipped.

**Fix:** test the switch values directly (`if (-not $SkipPendingFileRenameOperationsCheck)`, `if ($Detailed)`).

`ContainsKey('Credential')` has a related problem: `-Credential ([pscredential]::Empty)` still creates a session with empty credentials.

### 6. `StdRegProv` return codes are ignored

None of the registry calls check `ReturnValue`. A remote non-admin caller typically gets `ReturnValue = 5` (access denied) with `sNames`/`sValue` set to `$null`. Each check then reads as `False`, and the function reports `IsRebootPending = False`. That false negative is the worst failure mode for this function.

**Fix:** treat `0` as success, and `1`/`2` (value/key not found) as "indicator absent". Raise an error for any other value.

### 7. `New-CimSession` failure is reported through a misleading error

[Line 162](../source/Public/Test-PendingReboot.ps1#L162) calls `New-CimSession` without `-ErrorAction Stop`. When authentication or the connection fails, the cmdlet writes a non-terminating error and returns `$null`. The next `Invoke-CimMethod -CimSession $null` then fails parameter binding, and that second error is the one that reaches the `catch`.

**Fix:** add `-ErrorAction Stop`.

### 8. One WinRM connection per query

For remote targets without `-Credential`, every `Invoke-CimMethod -ComputerName` call opens and tears down its own connection. That is 6–7 connections per computer, which is noticeably slow across large lists.

**Fix:** always create one `CimSession` per remote computer (with or without credentials) and reuse it. Consider also:

- an optional `-CimSession` parameter, so callers can reuse their own sessions or DCOM options;
- `-OperationTimeoutSec`, so one hung host can't stall the pipeline.

---

## Low / maintainability

### 9. `PendingFileRenameOperationsValue` is no longer the raw registry value

[Lines 199-201](../source/Public/Test-PendingReboot.ps1#L199-L201) remove blank entries and duplicates. `PendingFileRenameOperations` is stored as (source, destination) pairs, and an empty destination means "delete". The filtering loses that pairing. The help says this property exists so that callers can filter out false positives from antivirus software, which requires the pairing.

**Fix:** keep the raw array in `PendingFileRenameOperationsValue`, and use the filtered form only to compute the Boolean. Also note that `Select-Object -Unique` compares case-sensitively, so paths that differ only in case are not de-duplicated.

### 10. Order-dependent shared splat

One hashtable is mutated through the whole block: `MethodName` is changed at L185, and `NameSpace`, `ClassName` and `Arguments` at L208-L211. The PFRO query works only because it runs after the switch to `GetMultiStringValue`. The mixed `Namespace`/`NameSpace` casing works only because hashtable keys are case-insensitive.

**Fix:** move the registry access into a small private helper, for example `Get-RegistryKeyName` / `Get-RegistryValue`, that takes the session, hive, key and value name, and checks `ReturnValue`. That would fix #1, #6 and this issue together.

### 11. Comment-based help inaccuracies

- [Line 76](../source/Public/Test-PendingReboot.ps1#L76): typo `CommputerName`.
- [Line 79](../source/Public/Test-PendingReboot.ps1#L79): with `-SkipPendingFileRenameOperationsCheck`, the property is `$null`, not `False`.
- The `.DESCRIPTION` property list uses `WindowsUpdate` and `CCMClientSDK`, but the actual output properties are `WindowsUpdateAutoUpdate` and `SystemCenterConfigManager`.
- [`.LINK`](../source/Public/Test-PendingReboot.ps1#L85): the first line is not a URI, so `Get-Help -Online` can't use it. Most of the TechNet/MSDN blog URLs have been retired.
- No `.INPUTS` or `.OUTPUTS` section, and no `[OutputType()]` attribute.

### 12. Minor issues

- `$pendingDomainJoin` is included in `$pendingComputerRename` ([line 192](../source/Public/Test-PendingReboot.ps1#L192)) and then OR-ed again in `$isRebootPending` ([line 227](../source/Public/Test-PendingReboot.ps1#L227)). The result is correct, but the second OR is redundant.
- `$isLocal` ([L150-L153](../source/Public/Test-PendingReboot.ps1#L150-L153)) does not recognize the local FQDN, `127.0.0.1` or `::1`. Those inputs go through WinRM.
- Local target with `-Credential`: the function opens a WinRM loopback session, which fails if WinRM is disabled. DCOM rejects credentials on local connections, so consider ignoring `-Credential` when the target is local (with a Verbose message).
- The verbose message at [line 256](../source/Public/Test-PendingReboot.ps1#L256) is not localized, unlike the one at L221. It also writes `$Computer` where the rest of the code uses `$computer`.
- The output objects have no `PSTypeName`, so a format file can't target them.
- The manifest declares `CompatiblePSEditions = 'Core'`, but `Invoke-CimMethod` does not exist on non-Windows PowerShell. This should be documented as Windows-only.

---

## Coverage gaps (enhancements)

These indicators are widely used by other pending-reboot tools but are not checked here. Treat them as candidates, not defects:

- `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress` and `PackagesPending`
- `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\PostRebootReporting`
- `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\PendingFileRenameOperations2`
- `HKLM\SOFTWARE\Microsoft\Updates\UpdateExeVolatile` (non-zero)
- `HKLM\SOFTWARE\Microsoft\ServerManager\CurrentRebootAttempts`

---

## Tests

Run against [tests/Unit/PendingReboot.tests.ps1](../tests/Unit/PendingReboot.tests.ps1) with Pester 6.2.0: **8 passed, 5 failed**.

- **5 failures:** every test that uses `Assert-MockCalled` ([L40](../tests/Unit/PendingReboot.tests.ps1#L40), [L45](../tests/Unit/PendingReboot.tests.ps1#L45), [L50](../tests/Unit/PendingReboot.tests.ps1#L50), [L55](../tests/Unit/PendingReboot.tests.ps1#L55), [L64](../tests/Unit/PendingReboot.tests.ps1#L64)) fails with `CommandNotFoundException ... Should operator 'Be' is not registered`. [RequiredModules.psd1](../RequiredModules.psd1) pins `pester = 'latest'`, so CI will hit the same failures. Replace these calls with `Should -Invoke`.
- **The mocks hide bug #1.** The `*ComputerName\` mocks return `sValue` whatever the method name is, so the `REG_SZ` type mismatch never surfaces. Every scenario where the rename check is `True` also mocks a domain join (`JoinDomain`/`AvoidSpnSet`), so the rename check is never tested on its own.
- **The error-handling tests give false confidence.** "fails with a warning" passes even though the function emits no warning and no error record. The `$err.Count -ne 0` assertion is satisfied by the exception that was caught internally. The CCM error test also mocks only `DetermineifRebootPending`, so the other six calls query the real host's registry.
- **The PFRO mock** returns a single string (`"OldName, NewName"`) instead of a `REG_MULTI_SZ` array, so the filtering and de-duplication code is not exercised.
- **Missing cases:**
  - the local-target branch (`''`, `'.'`, `'localhost'` must not pass `-ComputerName`);
  - `-Switch:$false`;
  - caller-scope isolation (#2, #3);
  - non-zero `ReturnValue` (#6);
  - `New-CimSession` failure (#7).
- **Structure:** wrapping `Describe` in a top-level `InModuleScope` is discouraged in Pester 5+. Use `Mock -ModuleName PendingReboot`, or call `InModuleScope` inside `It`/`BeforeAll`.

---

## Suggested order of work

1. Fix #1, #2 and #3. Each is a small change, and they are the correctness bugs.
2. Fix #4 and #5. Both change behavior that callers can observe, so add CHANGELOG entries.
3. Migrate the tests to `Should -Invoke`, fix the mocks so they match real `StdRegProv` behavior, and add regression tests for #1–#5.
4. Extract the registry helper (#10), which also covers #6. Then do the session reuse in #8.
