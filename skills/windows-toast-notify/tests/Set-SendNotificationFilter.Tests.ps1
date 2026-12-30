Describe 'Set-SendNotificationFilter.ps1' {
    BeforeAll {
        $script = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts' 'Set-SendNotificationFilter.ps1'
        $config = Join-Path $TestDrive 'kdeconnect_sendnotifications\config'
        New-Item -ItemType Directory -Force -Path (Split-Path $config -Parent) | Out-Null
        [IO.File]::WriteAllText($config, "[applications]`r`nsize=0`r`n")

        function Get-FilterList {
            (& $script -List -ConfigPath $config | Out-String)
        }
    }

    It 'splits a comma-joined -App scalar with stray quotes and deduplicates names' -Skip:(-not $IsWindows) {
        & $script -App "'Outlook','Zalo','Outlook'" -Disable -ConfigPath $config | Out-Null
        $list = Get-FilterList
        $list | Should -Match 'Outlook\s+False'
        $list | Should -Match 'Zalo\s+False'
        $list | Should -Not -Match "'Outlook'"
        (Get-Content $config)[1] | Should -Be 'size=2'
    }

    It 'disables every app in a comma-joined -App scalar under pwsh -File' -Skip:(-not $IsWindows) {
        & $script -App 'Telegram','Telegram Desktop','Outlook' -Disable -ConfigPath $config | Out-Null
        & $script -App 'Telegram','Telegram Desktop','Outlook' -Enable -ConfigPath $config | Out-Null
        pwsh -NoProfile -File $script -App "Telegram,Telegram Desktop" -Disable -ConfigPath $config | Out-Null
        $LASTEXITCODE | Should -Be 0
        $list = Get-FilterList
        $list | Should -Match 'Telegram\s+False'
        $list | Should -Match 'Telegram Desktop\s+False'
        $list | Should -Match 'Outlook\s+True'
    }

    It 'rejects a stray positional word instead of mis-binding -DeviceId' -Skip:(-not $IsWindows) {
        $before = Get-FilterList
        # Raw command line reproduces pwsh -File splitting a quoted array with a space.
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = (Get-Command pwsh).Source
        $psi.Arguments = "-NoProfile -File `"$script`" -App 'Telegram','Telegram Desktop' -Disable -ConfigPath `"$config`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $p = [Diagnostics.Process]::Start($psi)
        $stderr = $p.StandardError.ReadToEnd()
        $p.WaitForExit()
        $p.ExitCode | Should -Not -Be 0
        $stderr | Should -Match 'positional parameter'
        (Get-FilterList) | Should -Be $before
    }
}
