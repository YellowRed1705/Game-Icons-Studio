# ============================================================
#  ShortcutTools.ps1 - .lnk scanning, parsing, icon updating
#  Uses native WScript.Shell COM (no WinForms / no WPF)
# ============================================================

$script:WshShell = $null

function Get-EmulatorLauncherFamily {
    <#
        Returns the emulator family for a plain launcher shortcut target.
        Shortcuts with arguments are ROM/game launch commands, not app launchers.
    #>
    param([string]$TargetPath = '',[string]$Arguments = '')
    if ([string]::IsNullOrWhiteSpace($TargetPath) -or -not [string]::IsNullOrWhiteSpace($Arguments)) { return '' }
    $leaf = [System.IO.Path]::GetFileNameWithoutExtension($TargetPath)
    switch -Regex ($leaf) {
        '^(?i:cemu)(?:[-_].*)?$' { return 'cemu' }
        '^(?i:ryujinx|ryubing)$' { return 'ryujinx' }
        '^(?i:eden)$' { return 'eden' }
        '^(?i:yuzu)$' { return 'yuzu' }
        '^(?i:dolphin)(?:-qt)?$' { return 'dolphin' }
        '^(?i:mgba)$' { return 'mgba' }
        '^(?i:melonds)$' { return 'melonds' }
        '^(?i:azahar)$' { return 'azahar' }
        '^(?i:citra)(?:-qt)?$' { return 'citra' }
        '^(?i:pcsx2)(?:-qt)?$' { return 'pcsx2' }
    }
    return ''
}

function Get-WshShell {
    if ($null -eq $script:WshShell) {
        $script:WshShell = New-Object -ComObject WScript.Shell
    }
    return $script:WshShell
}

function Get-Shortcuts {
    param([Parameter(Mandatory)][string]$Folder)
    $results = New-Object System.Collections.Generic.List[object]
    $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.lnk','.url','.website') })
    foreach ($file in $files) {
        try {
            if ($file.Extension -in @('.url','.website')) {
                $info = Get-InternetShortcutInfo -Path $file.FullName
                if (-not (Test-SupportedLauncherUri -Url $info.Url)) {
                    Write-Log "Unsupported launcher protocol skipped: $($file.FullName) -> $($info.Url)" 'WARN'
                    continue
                }
                $results.Add([PSCustomObject]@{
                    Path=$info.Path; Name=$info.Name; Target=$info.Url; Arguments=''
                    WorkingDirectory=(Split-Path -Parent $info.Path)
                    IconLocation=if ($info.IconFile) { '"' + $info.IconFile + '",' + $info.IconIndex } else { '' }
                    InternetUrl=$info.Url; IsInternetShortcut=$true
                    NormalizedName=$null; Status='Pending'; Detail='Native Internet Shortcut'
                })
            } else {
                $lnk = Get-NativeShellLinkInfo -Path $file.FullName
                $results.Add([PSCustomObject]@{
                    Path=$file.FullName
                    Name=[System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Target=[string]$lnk.Target
                    Arguments=[string]$lnk.Arguments
                    WorkingDirectory=[string]$lnk.WorkingDirectory
                    IconLocation=([string]$lnk.IconPath + ',' + [string]$lnk.IconIndex)
                    NormalizedName=$null
                    Status='Pending'
                    Detail=''
                    IsGeneratedFileShortcut=$false
                })
            }
        } catch {
            Write-Log "Invalid or unreadable shortcut skipped: $($file.FullName) ($($_.Exception.Message))" 'WARN'
            $results.Add([PSCustomObject]@{
                Path=$file.FullName; Name=[System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                Target=''; Arguments=''; WorkingDirectory=''; IconLocation=''; NormalizedName=$null
                Status='Failed'; Detail=$_.Exception.Message
            })
        }
    }
    return $results
}

function Test-ValidIcoFile {
    <#
        Validate the complete ICO directory and every embedded image entry.
        A valid four-byte ICO signature alone is not enough: Windows can
        persist such a path successfully while Explorer displays a blank icon.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }

    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -lt 22) { return $false }
        if ([BitConverter]::ToUInt16($bytes,0) -ne 0 -or
            [BitConverter]::ToUInt16($bytes,2) -ne 1) { return $false }

        $count = [BitConverter]::ToUInt16($bytes,4)
        if ($count -le 0) { return $false }
        $directoryLength = 6 + (16 * $count)
        if ($directoryLength -gt $bytes.Length) { return $false }

        for ($index = 0; $index -lt $count; $index++) {
            $entryOffset = 6 + (16 * $index)
            $width = if ($bytes[$entryOffset] -eq 0) { 256 } else { [int]$bytes[$entryOffset] }
            $height = if ($bytes[$entryOffset + 1] -eq 0) { 256 } else { [int]$bytes[$entryOffset + 1] }
            $imageSize = [long][BitConverter]::ToUInt32($bytes,$entryOffset + 8)
            $imageOffset = [long][BitConverter]::ToUInt32($bytes,$entryOffset + 12)

            if ($imageSize -lt 8 -or $imageSize -gt [int]::MaxValue -or
                $imageOffset -lt $directoryLength -or $imageOffset -gt $bytes.Length -or
                ($imageOffset + $imageSize) -gt $bytes.Length) {
                return $false
            }

            $isPng = $imageSize -ge 24 -and
                $bytes[$imageOffset] -eq 137 -and $bytes[$imageOffset + 1] -eq 80 -and
                $bytes[$imageOffset + 2] -eq 78 -and $bytes[$imageOffset + 3] -eq 71 -and
                $bytes[$imageOffset + 4] -eq 13 -and $bytes[$imageOffset + 5] -eq 10 -and
                $bytes[$imageOffset + 6] -eq 26 -and $bytes[$imageOffset + 7] -eq 10

            if ($isPng) {
                if ([System.Text.Encoding]::ASCII.GetString($bytes,[int]$imageOffset + 12,4) -ne 'IHDR') { return $false }
                $pngWidth = [int](($bytes[$imageOffset + 16] -shl 24) -bor ($bytes[$imageOffset + 17] -shl 16) -bor ($bytes[$imageOffset + 18] -shl 8) -bor $bytes[$imageOffset + 19])
                $pngHeight = [int](($bytes[$imageOffset + 20] -shl 24) -bor ($bytes[$imageOffset + 21] -shl 16) -bor ($bytes[$imageOffset + 22] -shl 8) -bor $bytes[$imageOffset + 23])
                if ($pngWidth -ne $width -or $pngHeight -ne $height) { return $false }

                # Decode the PNG payload as well as checking its container header.
                # The elevated PowerShell 5.1 worker does not load IconTools.ps1.
                # Load GDI+ here so ICO validation behaves identically in both paths.
                Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue | Out-Null
                $payload = New-Object byte[] ([int]$imageSize)
                [Array]::Copy($bytes,[int]$imageOffset,$payload,0,[int]$imageSize)
                $imageStream = [System.IO.MemoryStream]::new($payload)
                $decodedImage = $null
                try {
                    $decodedImage = [System.Drawing.Image]::FromStream($imageStream,$true,$true)
                    if ($decodedImage.Width -ne $width -or $decodedImage.Height -ne $height) { return $false }
                } finally {
                    if ($null -ne $decodedImage) { $decodedImage.Dispose() }
                    $imageStream.Dispose()
                }
            } else {
                # Legacy BMP/DIB ICO entries store a BITMAPINFOHEADER (or larger)
                # and normally double biHeight for the XOR + AND image masks.
                if ($imageSize -lt 40) { return $false }
                $headerSize = [long][BitConverter]::ToUInt32($bytes,[int]$imageOffset)
                if ($headerSize -lt 40 -or $headerSize -gt $imageSize) { return $false }
                $dibWidth = [BitConverter]::ToInt32($bytes,[int]$imageOffset + 4)
                $dibHeight = [BitConverter]::ToInt32($bytes,[int]$imageOffset + 8)
                $dibPlanes = [BitConverter]::ToUInt16($bytes,[int]$imageOffset + 12)
                $bitCount = [BitConverter]::ToUInt16($bytes,[int]$imageOffset + 14)
                $absoluteHeight = [Math]::Abs([long]$dibHeight)
                if ($dibWidth -ne $width -or
                    ($absoluteHeight -ne $height -and $absoluteHeight -ne (2 * $height)) -or
                    $dibPlanes -ne 1 -or $bitCount -le 0) {
                    return $false
                }
            }
        }
        return $true
    } catch {
        return $false
    }
}

function Get-ShortcutIconPathFromLocation {
    param([AllowEmptyString()][string]$IconLocation)
    if ([string]::IsNullOrWhiteSpace($IconLocation)) { return '' }
    $value = $IconLocation.Trim()
    if ($value -match '^"(?<path>.*)",-?\d+$') { return [string]$matches['path'] }
    if ($value -match '^(?<path>.*),-?\d+$') { return ([string]$matches['path']).Trim('"') }
    return $value.Trim('"')
}

function Test-ShortcutAccessDeniedException {
    param([Parameter(Mandatory)][System.Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [System.UnauthorizedAccessException] -or
            $current -is [System.Security.SecurityException]) {
            return $true
        }
        try {
            if (([int]$current.HResult -band 0xFFFF) -eq 5) { return $true }
        } catch { }
        if ([string]$current.Message -match '(?i)(access is denied|access denied|permission denied|unauthorized access|e_accessdenied)') {
            return $true
        }
        $current = $current.InnerException
    }
    return $false
}

function Test-CurrentProcessIsAdministrator {
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Invoke-ElevatedShortcutIconUpdates {
    <#
        Undo/Restore and protected .lnk updates use the same native Unicode
        worker as the main apply pipeline.
    #>
    param([Parameter(Mandatory)][object[]]$Updates)

    $operations = @(
        foreach ($update in $Updates) {
            $shortcutPath = [System.IO.Path]::GetFullPath([string]$update.ShortcutPath)
            if ([System.IO.Path]::GetExtension($shortcutPath) -ine '.lnk') {
                throw "Elevated shortcut update accepts only .lnk files: $shortcutPath"
            }
            if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) {
                throw "Shortcut not found: $shortcutPath"
            }
            if ($update.PSObject.Properties.Name -contains 'IconLocation') {
                [PSCustomObject]@{
                    Action = 'RestoreLink'
                    Path = $shortcutPath
                    IconLocation = [string]$update.IconLocation
                }
            } else {
                $icoPath = [System.IO.Path]::GetFullPath([string]$update.IcoPath)
                if (-not (Test-ValidIcoFile -Path $icoPath)) { throw "Icon file is missing or invalid: $icoPath" }
                [PSCustomObject]@{
                    Action = 'UpdateLink'
                    Path = $shortcutPath
                    IcoPath = $icoPath
                }
            }
        }
    )
    if ($operations.Count -eq 0) { return @() }

    $workerResults = @(Invoke-ElevatedShortcutFileOperations -Operations $operations)
    $mapped = New-Object System.Collections.Generic.List[object]
    foreach ($update in $Updates) {
        $shortcutPath = [System.IO.Path]::GetFullPath([string]$update.ShortcutPath)
        $result = $workerResults | Where-Object {
            [string]::Equals([string]$_.Path,$shortcutPath,[System.StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1
        $mapped.Add([PSCustomObject]@{
            ShortcutPath = $shortcutPath
            Success = ($null -ne $result -and [bool]$result.Success)
            Error = if ($null -ne $result) { [string]$result.Error } else { 'The Unicode elevated worker returned no result for this shortcut.' }
        })
    }
    return $mapped.ToArray()
}


function Set-ShortcutIcon {
    <#
        Changes only the icon location through the Unicode IShellLinkW API.
        Original launch metadata is read back and verified by the native layer.
    #>
    param(
        [Parameter(Mandatory)][string]$ShortcutPath,
        [Parameter(Mandatory)][string]$IcoPath,
        [ValidateRange(1,6)][int]$MaxAttempts = 4
    )
    if (-not (Test-Path -LiteralPath $ShortcutPath -PathType Leaf)) { throw "Shortcut not found: $ShortcutPath" }
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }

    $fullShortcut = [System.IO.Path]::GetFullPath($ShortcutPath)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $lastException = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $originalAttributes = [System.IO.File]::GetAttributes($fullShortcut)
        $wasReadOnly = (($originalAttributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
        try {
            if ($wasReadOnly) {
                [System.IO.File]::SetAttributes($fullShortcut,($originalAttributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
            }
            $null = Set-NativeShellLinkIcon -Path $fullShortcut -IconPath $fullIco -IconIndex 0
            if ($attempt -gt 1) {
                Write-Log "Unicode Shell Link icon update succeeded on retry $attempt/${MaxAttempts}: $fullShortcut" 'WARN'
            }
            return $true
        } catch {
            $lastException = $_.Exception
            if (Test-ShortcutAccessDeniedException -Exception $lastException) {
                throw [System.UnauthorizedAccessException]::new("ACCESS_DENIED: $($lastException.Message)",$lastException)
            }
            if ($attempt -lt $MaxAttempts) {
                Write-Log "IShellLinkW update attempt $attempt/$MaxAttempts failed for '$fullShortcut': $($lastException.Message). Retrying." 'WARN'
                Start-Sleep -Milliseconds (250 * $attempt)
            }
        } finally {
            if ($wasReadOnly -and (Test-Path -LiteralPath $fullShortcut -PathType Leaf)) {
                try { [System.IO.File]::SetAttributes($fullShortcut,$originalAttributes) } catch {
                    Write-Log "Could not restore original file attributes on '$fullShortcut': $($_.Exception.Message)" 'WARN'
                }
            }
        }
    }
    $lastMessage = if ($lastException) { $lastException.Message } else { 'Unknown Shell Link error.' }
    throw "Could not persist the custom icon after $MaxAttempts attempts: $fullShortcut. Last error: $lastMessage"
}

function Set-FileCustomIconShortcut {
    <#
        Creates a Unicode-safe companion Shell Link for files whose own icon
        is controlled by a Windows file association.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$ShortcutPath,
        [Parameter(Mandatory)][string]$IcoPath,
        [string]$LaunchTargetPath = '',
        [string]$LaunchArguments = '',
        [string]$LaunchWorkingDirectory = ''
    )
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { throw "Source file not found: $FilePath" }
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }

    $fullFile = [System.IO.Path]::GetFullPath($FilePath)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $fullShortcut = [System.IO.Path]::GetFullPath($ShortcutPath)
    $extension = [System.IO.Path]::GetExtension($fullFile).ToLowerInvariant()
    $directory = [System.IO.Path]::GetDirectoryName($fullFile)
    $target = ''
    $arguments = ''
    $workingDirectory = $directory

    if (-not [string]::IsNullOrWhiteSpace($LaunchTargetPath)) {
        if (-not (Test-Path -LiteralPath $LaunchTargetPath -PathType Leaf)) { throw "Configured emulator or launcher was not found: $LaunchTargetPath" }
        $target = [System.IO.Path]::GetFullPath($LaunchTargetPath)
        $arguments = [string]$LaunchArguments
        if (-not [string]::IsNullOrWhiteSpace($LaunchWorkingDirectory)) { $workingDirectory = [string]$LaunchWorkingDirectory }
        else { $workingDirectory = [System.IO.Path]::GetDirectoryName($target) }
    } elseif ($extension -in @('.ps1','.psm1','.psd1')) {
        $engine = ''
        try { $engine = (Get-Command pwsh.exe -ErrorAction Stop).Source } catch { }
        if ([string]::IsNullOrWhiteSpace($engine)) {
            try { $engine = (Get-Command powershell.exe -ErrorAction Stop).Source } catch { }
        }
        if ([string]::IsNullOrWhiteSpace($engine)) { throw 'PowerShell executable was not found.' }
        $target = $engine
        $arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $fullFile + '"'
    } elseif ($extension -in @('.bat','.cmd')) {
        $target = [string]$env:ComSpec
        if ([string]::IsNullOrWhiteSpace($target)) { $target = Join-Path $env:SystemRoot 'System32\cmd.exe' }
        $arguments = '/d /c ""' + $fullFile + '""'
    } else {
        $target = $fullFile
    }

    $null = New-NativeShellLink -ShortcutPath $fullShortcut -Target $target -Arguments $arguments -WorkingDirectory $workingDirectory -IconPath $fullIco -IconIndex 0
    $verify = Get-NativeShellLinkInfo -Path $fullShortcut
    if ([string]$verify.Target -ine $target -or [string]$verify.Arguments -ne $arguments -or
        [string]$verify.WorkingDirectory -ine $workingDirectory -or [string]$verify.IconPath -ine $fullIco) {
        throw "Unicode Shell Link verification failed for: $fullShortcut"
    }
    return $true
}

function Get-CurrentIconFile {
    <#
        Extracts the file part of an IconLocation string ("C:\path\x.ico,0").
        Returns $null when the icon lives inside an EXE/DLL or path is empty.
    #>
    param([string]$IconLocation)

    if ([string]::IsNullOrWhiteSpace($IconLocation)) { return $null }

    $pathPart = ($IconLocation -split ',')[0].Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($pathPart)) { return $null }

    $ext = [System.IO.Path]::GetExtension($pathPart).ToLowerInvariant()
    if ($ext -ne '.ico') { return $null }
    if (-not (Test-Path $pathPart)) { return $null }

    return $pathPart
}

function Get-NormalizedGameName {
    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            if ($extension -in @('.url','.website')) {
                $info = Get-InternetShortcutInfo -Path $fullPath
                if (-not (Test-SupportedLauncherUri -Url $info.Url)) { throw "Unsupported or unregistered launcher URI: $($info.Url)" }
                $results.Add([PSCustomObject]@{
                    Path=$fullPath; Name=$stem; Target=$info.Url; Arguments=''; WorkingDirectory=$dir
                    IconLocation=if ($info.IconFile) { '"' + $info.IconFile + '",' + $info.IconIndex } else { '' }
                    InternetUrl=$info.Url; IsInternetShortcut=$true; NormalizedName=$null; Status='Pending'; Detail='Native Internet Shortcut'
                })
                continue
            }
            if ($extension -ieq '.lnk') {
                $lnk = Get-NativeShellLinkInfo -Path $fullPath
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.Target
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = ([string]$lnk.IconPath + ',' + [string]$lnk.IconIndex)
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = Get-NativeShellLinkInfo -Path $shortcutPath
                $isSame = ([string]$existing.Target -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    if ($Url -notmatch '^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*):') { return $false }
    $scheme = ([string]$matches['scheme']).ToLowerInvariant()
    $knownSchemes = @(
        'http','https','steam','uplay','ubisoft','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy'
    )
    if ($scheme -in $knownSchemes) { return $true }
    # Unknown protocols are permitted only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads native Internet Shortcuts. The parser verifies the
        [InternetShortcut] section and preserves the original launcher URI.
    #>
    param([Parameter(Mandatory)][string]$Folder)
    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.url','.website') })
    foreach ($file in $files) {
        try {
            $info = Get-InternetShortcutInfo -Path $file.FullName
            if (-not (Test-SupportedLauncherUri -Url $info.Url)) { continue }
            $found.Add([PSCustomObject]@{
                Path = $info.Path
                Name = $info.Name
                Url = [string]$info.Url
                IconFile = [string]$info.IconFile
                IconIndex = [int]$info.IconIndex
                Scheme = [string]$info.Scheme
            })
        } catch {
            Write-Log "Could not read Internet Shortcut '$($file.FullName)': $($_.Exception.Message)" 'WARN'
        }
    }
    return $found
}
function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = Get-NativeShellLinkInfo -Path $lnkPath
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.Target -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $iconPath = if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            [System.IO.Path]::GetFullPath([string]$Shortcut.IconFile)
        } else {
            Join-Path $env:WINDIR 'explorer.exe'
        }
        $null = New-NativeShellLink -ShortcutPath $lnkPath -Target (Join-Path $env:WINDIR 'explorer.exe') -Arguments ('"' + [string]$Shortcut.Url + '"') -WorkingDirectory $env:WINDIR -IconPath $iconPath -IconIndex ([int]$Shortcut.IconIndex)

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = Get-NativeShellLinkInfo -Path $lnkPath
        if ([string]$verify.Target -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = Get-NativeShellLinkInfo -Path $file.FullName
                $target = [string]$shortcut.Target
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
