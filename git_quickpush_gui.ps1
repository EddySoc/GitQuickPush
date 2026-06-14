# GUI versie van git_quickpush - kies een git-projectmap en push naar GitHub
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:SettingsPath = Join-Path $PSScriptRoot "git_quickpush_gui.settings.json"
$script:LastGitOutput = @()

function Load-GuiSettings {
    if (-not (Test-Path $script:SettingsPath)) {
        return @{}
    }

    try {
        $raw = Get-Content -Path $script:SettingsPath -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return @{}
        }

        $data = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        if ($null -eq $data) {
            return @{}
        }

        return @{
            GitHubUsername = [string]$data.GitHubUsername
        }
    } catch {
        return @{}
    }
}

function Save-GuiSettings {
    param([string]$GitHubUsername)

    $payload = @{
        GitHubUsername = $GitHubUsername
    }

    $json = $payload | ConvertTo-Json
    Set-Content -Path $script:SettingsPath -Value $json -Encoding UTF8
}

# ─── Hulpfunctie: tekst toevoegen aan logvenster ───────────────────────────
function Write-Log {
    param([string]$Text, [System.Drawing.Color]$Color = [System.Drawing.Color]::White)
    $txtLog.SelectionStart = $txtLog.TextLength
    $txtLog.SelectionLength = 0
    $txtLog.SelectionColor = $Color
    $txtLog.AppendText("$Text`r`n")
    $txtLog.ScrollToCaret()
    $form.Refresh()
}

# ─── Hulpfunctie: git-commando uitvoeren en output loggen ──────────────────
function Invoke-Git {
    param([string[]]$GitArgs)
    $result = & git @GitArgs 2>&1
    $script:LastGitOutput = @($result)
    foreach ($line in $result) {
        $color = if ($line -match '^error:|^fatal:') { [System.Drawing.Color]::Salmon }
                 elseif ($line -match '^hint:') { [System.Drawing.Color]::SkyBlue }
                 else { [System.Drawing.Color]::LightGray }
        Write-Log "  $line" $color
    }
    return $LASTEXITCODE
}

function Write-StagedFiles {
    param([switch]$UseLog)

    $stagedFiles = & git diff --cached --name-status 2>&1
    if ($LASTEXITCODE -ne 0) {
        if ($UseLog) {
            Write-Log "  Kon staged bestanden niet uitlezen." ([System.Drawing.Color]::Salmon)
        } else {
            Write-Output '  Kon staged bestanden niet uitlezen.'
        }
        return
    }

    if (-not $stagedFiles) {
        if ($UseLog) {
            Write-Log "  Geen bestanden in staging." ([System.Drawing.Color]::DarkGray)
        } else {
            Write-Output '  Geen bestanden in staging.'
        }
        return
    }

    foreach ($line in $stagedFiles) {
        $displayLine = $line
        if ($line -match '^(?<status>[A-Z\?]{1,2})\s+(?<path>.+)$') {
            $displayLine = "[$($Matches.status)] $($Matches.path)"
        }
        if ($UseLog) {
            Write-Log "  $displayLine" ([System.Drawing.Color]::LightGray)
        } else {
            Write-Output "  $displayLine"
        }
    }
}

function Save-WorkflowLogToRepo {
    param([string]$RepoPath)

    if ([string]::IsNullOrWhiteSpace($RepoPath) -or -not (Test-Path $RepoPath)) {
        return $null
    }

    $logFileName = 'GitQuickPush.log'
    $logPath = Join-Path $RepoPath $logFileName
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $content = @(
        "Git Quick Push log saved at: $timestamp"
        "Script: $PSCommandPath"
        ''
        $txtLog.Text
    ) -join "`r`n"

    try {
        Set-Content -Path $logPath -Value $content -Encoding UTF8
        return $logPath
    } catch {
        return $null
    }
}

function Handle-PushFailure {
    param([string]$OriginUrl)

    $outputText = ($script:LastGitOutput | ForEach-Object { [string]$_ }) -join "`n"
    if ($outputText -match "Repository not found|repository .* not found") {
        Write-Log "`nGitHub-repository niet gevonden; login/create-flow openen." ([System.Drawing.Color]::Salmon)

        if (-not [string]::IsNullOrWhiteSpace($OriginUrl)) {
            Write-Log "Maak deze repository eerst aan op GitHub:" ([System.Drawing.Color]::Khaki)
            Write-Log "  $OriginUrl" ([System.Drawing.Color]::Khaki)

            $repoName = $null
            if ($OriginUrl -match "https://github\.com/[^/]+/([^/]+?)(?:\.git)?/?$") {
                $repoName = $Matches[1]
            }

            $newRepoUrl = "https://github.com/new"
            if (-not [string]::IsNullOrWhiteSpace($repoName)) {
                $encodedName = [System.Uri]::EscapeDataString($repoName)
                $newRepoUrl = "https://github.com/new?name=$encodedName"
            }

            $openNow = [System.Windows.Forms.MessageBox]::Show(
                "Repository niet gevonden op GitHub.`n`nWil je nu de GitHub pagina openen om de repo aan te maken?",
                "Repository Niet Gevonden",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Information
            )

            if ($openNow -eq [System.Windows.Forms.DialogResult]::Yes) {
                try {
                    Start-Process $newRepoUrl | Out-Null
                    Write-Log "GitHub aanmaakpagina geopend: $newRepoUrl" ([System.Drawing.Color]::Khaki)
                } catch {
                    Write-Log "Kon browser niet openen. Open handmatig: $newRepoUrl" ([System.Drawing.Color]::Khaki)
                }
            }
        }

        return
    }

    if (Open-GitHubRepoCreateFlow -RemoteUrl $OriginUrl) {
        return
    }

    $outputText = ($script:LastGitOutput | ForEach-Object { [string]$_ }) -join "`n"
    if ($outputText -match 'could not read Username|Authentication failed|permission denied|support for password authentication|terminal prompts disabled|invalid username or password') {
        Write-Log "GitHub-authenticatie lijkt te ontbreken of te zijn verlopen." ([System.Drawing.Color]::Khaki)
        $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
        if ($ghCmd) {
            try {
                Start-Process pwsh -ArgumentList @(
                    '-NoExit',
                    '-Command',
                    'gh auth login; if ($LASTEXITCODE -eq 0) { gh auth status }'
                ) | Out-Null
                Write-Log "gh login-terminal geopend. Rond login af en probeer opnieuw." ([System.Drawing.Color]::Khaki)
            } catch {
                Write-Log "Kon gh login-terminal niet openen. Run handmatig: gh auth login" ([System.Drawing.Color]::Khaki)
            }
        } else {
            Write-Log "GitHub CLI (gh) is niet gevonden. Installeer gh of log in via Git Credential Manager." ([System.Drawing.Color]::Khaki)
        }
        return
    }

    Write-Log "`nPush mislukt! Controleer remote URL, branch en rechten." ([System.Drawing.Color]::Salmon)
}


function Open-GitHubRepoCreateFlow {
    param([string]$RemoteUrl)

    if ([string]::IsNullOrWhiteSpace($RemoteUrl)) {
        return $false
    }

    $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
    if (-not $ghCmd) {
        return $false
    }

    if ($RemoteUrl -notmatch 'https://github\.com/(?<owner>[^/]+)/(?<repo>[^/]+?)(?:\.git)?/?$') {
        return $false
    }

    $ownerName = $Matches['owner']
    $repoName = $Matches['repo']
    $target = "$ownerName/$repoName"

    $viewResult = & gh repo view $target 2>&1
    if ($LASTEXITCODE -eq 0) {
        return $false
    }

    $viewText = ($viewResult | ForEach-Object { [string]$_ }) -join "`n"
    if ($viewText -match 'not found|Could not resolve|authentication required|not logged in|no git remotes') {
        try {
            Start-Process pwsh -ArgumentList @(
                '-NoExit',
                '-Command',
                "gh auth login --web; gh auth status; gh repo create $target --public --confirm"
            ) | Out-Null
            Write-Log "GitHub repo bestaat nog niet of is niet zichtbaar; login/create-flow geopend." ([System.Drawing.Color]::Khaki)
            return $true
        } catch {
            try {
                Start-Process "https://github.com/login" | Out-Null
            } catch {
            }
            Write-Log "Kon gh create/login-terminal niet openen. Open GitHub login in de browser en run daarna: gh auth login --web" ([System.Drawing.Color]::Khaki)
            return $true
        }
    }

    return $false
}
function Test-FetchFirstFailure {
    $outputText = ($script:LastGitOutput | ForEach-Object { [string]$_ }) -join "`n"
    return ($outputText -match "fetch first|remote contains work that you do not|non-fast-forward|Updates were rejected")
}

function Sync-WithRemoteAndRetryPush {
    param(
        [string]$RepoPath,
        [string]$OriginUrl,
        [string]$PushBranch,
        [bool]$ForcePush
    )

    Write-Log "`nRemote heeft al commits. We halen die eerst binnen en proberen daarna opnieuw te pushen..." ([System.Drawing.Color]::Khaki)
    Write-Log "Dit kan README/LICENSE of andere startbestanden van GitHub samengevoegd laten worden." ([System.Drawing.Color]::Khaki)

    $pullResult = & git -C $RepoPath pull --no-rebase --allow-unrelated-histories origin $PushBranch 2>&1
    $script:LastGitOutput = @($pullResult)
    foreach ($line in $pullResult) {
        $color = if ($line -match '^error:|^fatal:') { [System.Drawing.Color]::Salmon }
                 elseif ($line -match '^hint:') { [System.Drawing.Color]::SkyBlue }
                 else { [System.Drawing.Color]::LightGray }
        Write-Log "  $line" $color
    }

    if ($LASTEXITCODE -ne 0) {
        Write-Log "`nGit pull is mislukt. Je moet de remote inhoud mogelijk handmatig samenvoegen." ([System.Drawing.Color]::Salmon)
        return $false
    }

    Write-Log "`nOpnieuw pushen..." ([System.Drawing.Color]::Cyan)
    if ($ForcePush) {
        $retryExit = Invoke-Git -GitArgs @("push", "--force", "-u", "origin", $PushBranch)
    } else {
        $retryExit = Invoke-Git -GitArgs @("push", "-u", "origin", $PushBranch)
    }

    if ($retryExit -ne 0) {
        Handle-PushFailure -OriginUrl $OriginUrl
        return $false
    }

    Write-Log "`nKlaar! Je wijzigingen staan nu op GitHub." ([System.Drawing.Color]::LightGreen)
    return $true
}

function Start-GitWorkflowJob {
    param(
        [string]$RepoPath,
        [string]$ProjectPath,
        [string]$CommitMsg,
        [string]$GitHubUsername,
        [string]$RemoteUrlInput,
        [bool]$ForcePush,
        [bool]$CommitOnly
    )

    $jobScript = {
        param(
            [string]$RepoPath,
            [string]$ProjectPath,
            [string]$CommitMsg,
            [string]$GitHubUsername,
            [string]$RemoteUrlInput,
            [bool]$ForcePush,
            [bool]$CommitOnly
        )

        $ErrorActionPreference = 'Stop'
        $workflowOutput = @()

        function Out-LogLine {
            param([string]$Text)
            Write-Output $Text
        }

        function Run-Git {
            param([string[]]$GitArgs)
            $result = & git @GitArgs 2>&1
            foreach ($line in $result) {
                $workflowOutput += [string]$line
                Write-Output $line
            }
            return $LASTEXITCODE
        }

        function Write-StagedFiles {
            $stagedFiles = & git diff --cached --name-status 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Output '  Kon staged bestanden niet uitlezen.'
                return
            }

            if (-not $stagedFiles) {
                Write-Output '  Geen bestanden in staging.'
                return
            }

            foreach ($line in $stagedFiles) {
                $displayLine = $line
                if ($line -match '^(?<status>[A-Z\?]{1,2})\s+(?<path>.+)$') {
                    $displayLine = "[$($Matches.status)] $($Matches.path)"
                }
                Write-Output "  $displayLine"
            }
        }

        function Open-GitHubRepoCreateFlow {
            param([string]$RemoteUrl)

            if ([string]::IsNullOrWhiteSpace($RemoteUrl)) {
                return $false
            }

            if ($RemoteUrl -notmatch 'https://github\.com/(?<owner>[^/]+)/(?<repo>[^/]+?)(?:\.git)?/?$') {
                Write-Output 'Preflight overgeslagen: remote is geen GitHub URL.'
                return $false
            }

            $ownerName = $Matches['owner']
            $repoName = $Matches['repo']
            $encodedRepoName = [System.Uri]::EscapeDataString($repoName)
            $createUrl = "https://github.com/new?name=$encodedRepoName"

            Write-Output 'Preflight: remote check via git ls-remote...'
            $probeResult = & git ls-remote --heads origin 2>&1
            foreach ($line in $probeResult) {
                $workflowOutput += [string]$line
                Write-Output $line
            }

            if ($LASTEXITCODE -eq 0) {
                Write-Output 'Preflight OK: remote repository is bereikbaar.'
                return $false
            }

            $probeText = ($probeResult | ForEach-Object { [string]$_ }) -join "`n"
            if ([string]::IsNullOrWhiteSpace($probeText)) {
                Write-Output 'Preflight: remote check faalde zonder fouttekst (mogelijk auth/netwerk/proxy probleem).'
                Write-Output 'Open login via: https://github.com/login'
                Write-Output 'Run daarna in terminal: gh auth login --web'
                Write-Output "Open aanmaakpagina na login: $createUrl"
                return $true
            }

            if ($probeText -match 'could not read Username|Authentication failed|permission denied|invalid username or password|terminal prompts disabled|not logged in') {
                Write-Output 'GitHub login nodig voordat we kunnen pushen.'
                Write-Output 'Open login via: https://github.com/login'
                Write-Output 'Run daarna in terminal: gh auth login --web'
                Write-Output "Open aanmaakpagina na login: $createUrl"
                try {
                    Start-Process pwsh -ArgumentList @(
                        '-NoExit',
                        '-Command',
                        'gh auth login --web; gh auth status'
                    ) | Out-Null
                    Write-Output 'gh login-terminal geopend.'
                } catch {
                    Write-Output 'Kon gh login-terminal niet openen.'
                }
                return $true
            }

            if ($probeText -match 'Repository not found|repository .* not found|HTTP 404|not found') {
                Write-Output 'GitHub repository bestaat nog niet.'
                Write-Output "Open aanmaakpagina: $createUrl"
                Write-Output 'Open login via: https://github.com/login'

                $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
                if (-not $ghCmd) {
                    Write-Output 'GitHub CLI (gh) niet gevonden. Installeer gh of maak de repo handmatig aan via de URL hierboven.'
                    return $true
                }

                $authResult = & gh auth status 2>&1
                foreach ($line in $authResult) {
                    $workflowOutput += [string]$line
                    Write-Output $line
                }

                if ($LASTEXITCODE -ne 0) {
                    Write-Output 'gh is nog niet ingelogd. Login-flow openen...'
                    try {
                        Start-Process pwsh -ArgumentList @(
                            '-NoExit',
                            '-Command',
                            'gh auth login --web; gh auth status'
                        ) | Out-Null
                        Write-Output 'gh login-terminal geopend. Klik daarna opnieuw op Commit && Push.'
                    } catch {
                        Write-Output 'Kon gh login-terminal niet openen. Run handmatig: gh auth login --web'
                    }
                    return $true
                }

                $targetRepo = "$ownerName/$repoName"
                Write-Output "Probeer repository automatisch aan te maken via gh: $targetRepo"
                $createResult = & gh repo create $targetRepo --public --confirm 2>&1
                foreach ($line in $createResult) {
                    $workflowOutput += [string]$line
                    Write-Output $line
                }

                if ($LASTEXITCODE -eq 0) {
                    Write-Output 'Repository automatisch aangemaakt via gh. Controle van remote bereikbaar...'
                    $verifyResult = & git ls-remote --heads origin 2>&1
                    foreach ($line in $verifyResult) {
                        $workflowOutput += [string]$line
                        Write-Output $line
                    }

                    if ($LASTEXITCODE -eq 0) {
                        Write-Output 'Remote check OK: nieuwe GitHub repository is bereikbaar.'
                    } else {
                        Write-Output 'Remote check faalde direct na aanmaak. Controleer rechten/login en probeer opnieuw.'
                        return $true
                    }

                    Write-Output 'We gaan door met pushen.'
                    return $false
                }

                Write-Output 'Automatische repo-aanmaak via gh is mislukt. Maak de repo handmatig aan en probeer opnieuw.'
                return $true
            }

            Write-Output 'Preflight: remote check faalde met onbekende fout. Veiligheidshalve geen push uitgevoerd.'
            Write-Output 'Open login via: https://github.com/login'
            Write-Output "Open aanmaakpagina: $createUrl"
            return $true
        }

        function Invoke-PreflightAndLog {
            param([string]$RemoteUrl)

            $result = @(Open-GitHubRepoCreateFlow -RemoteUrl $RemoteUrl)
            $handled = $false
            $messages = @()

            foreach ($entry in $result) {
                if ($entry -is [string]) {
                    $messages += [string]$entry
                } elseif ($entry -is [bool]) {
                    $handled = [bool]$entry
                }
            }

            return [pscustomobject]@{
                Handled  = $handled
                Messages = $messages
            }
        }

        function Get-GitOriginUrl {
            param([string]$RepoPath)
            $result = & git -C $RepoPath remote get-url origin 2>$null
            if ($LASTEXITCODE -eq 0 -and $result) {
                return ($result | Select-Object -First 1).Trim()
            }
            return $null
        }

        function Normalize-RemoteUrl {
            param([string]$Url)

            if ([string]::IsNullOrWhiteSpace($Url)) {
                return $null
            }

            $normalized = $Url.Trim().TrimEnd('/')
            if ($normalized.EndsWith('.git')) {
                $normalized = $normalized.Substring(0, $normalized.Length - 4)
            }

            return $normalized.ToLowerInvariant()
        }

        function Get-CurrentBranchName {
            param([string]$RepoPath)
            $result = & git -C $RepoPath branch --show-current 2>$null
            if ($LASTEXITCODE -eq 0 -and $result) {
                $branchName = ($result | Select-Object -First 1).Trim()
                if (-not [string]::IsNullOrWhiteSpace($branchName)) { return $branchName }
            }
            return $null
        }

        function Get-RemoteDefaultBranch {
            param([string]$RepoPath)
            $result = & git -C $RepoPath ls-remote --symref origin HEAD 2>$null
            if ($LASTEXITCODE -ne 0 -or -not $result) { return $null }
            foreach ($line in $result) {
                if ($line -match '^ref:\s+refs/heads/(?<branch>[^\s]+)\s+HEAD$') { return $Matches.branch.Trim() }
            }
            return $null
        }

        function Resolve-PushBranch {
            param([string]$RepoPath)
            $currentBranch = Get-CurrentBranchName -RepoPath $RepoPath
            if ([string]::IsNullOrWhiteSpace($currentBranch)) { $currentBranch = 'master' }
            $remoteDefaultBranch = Get-RemoteDefaultBranch -RepoPath $RepoPath
            $pushBranch = $currentBranch
            if (-not [string]::IsNullOrWhiteSpace($remoteDefaultBranch)) { $pushBranch = $remoteDefaultBranch }
            return @{ CurrentBranch = $currentBranch; PushBranch = $pushBranch }
        }

        function Ensure-DefaultGitIgnore {
            param([string]$RepoPath)
            $gitIgnorePath = Join-Path $RepoPath '.gitignore'
            $requiredRules = @('__pycache__/','*.py[cod]','*.pyo','*.pyd','.venv/','venv/','env/','build/','dist/','*.spec','.pytest_cache/','.mypy_cache/','.ruff_cache/','.DS_Store','Thumbs.db')
            if (-not (Test-Path $gitIgnorePath)) {
                $defaultGitIgnore = @('# Python','__pycache__/','*.py[cod]','*.pyo','*.pyd','','# Virtual environments','.venv/','venv/','env/','','# Build artifacts','build/','dist/','*.spec','','# Tool caches','.pytest_cache/','.mypy_cache/','.ruff_cache/','','# OS','.DS_Store','Thumbs.db')
                Set-Content -Path $gitIgnorePath -Value $defaultGitIgnore -Encoding UTF8
                Write-Output '`.gitignore aangemaakt met standaard Python-regels.'
                return
            }
            $existingLines = Get-Content -Path $gitIgnorePath -ErrorAction SilentlyContinue
            $existingRules = @{}
            foreach ($line in $existingLines) {
                $normalized = $line.Trim()
                if (-not [string]::IsNullOrWhiteSpace($normalized) -and -not $normalized.StartsWith('#')) { $existingRules[$normalized] = $true }
            }
            $missingRules = @()
            foreach ($rule in $requiredRules) { if (-not $existingRules.ContainsKey($rule)) { $missingRules += $rule } }
            if ($missingRules.Count -gt 0) {
                Add-Content -Path $gitIgnorePath -Value ''
                Add-Content -Path $gitIgnorePath -Value '# Added by Git Quick Push'
                Add-Content -Path $gitIgnorePath -Value $missingRules
                Write-Output '`.gitignore aangevuld met ontbrekende standaardregels.'
            }
        }

        function Test-FetchFirstFailureText {
            param([string[]]$Lines)
            $outputText = ($Lines | ForEach-Object { [string]$_ }) -join "`n"
            return ($outputText -match 'fetch first|remote contains work that you do not|non-fast-forward|Updates were rejected|failed to push some refs|\[rejected\]')
        }

        function Test-RefspecFailureText {
            param([string[]]$Lines)
            $outputText = ($Lines | ForEach-Object { [string]$_ }) -join "`n"
            return ($outputText -match 'src refspec .* does not match any')
        }

        function Retry-PushWithHeadRef {
            param([string]$PushBranch, [bool]$ForcePush)

            Write-Output "Branch-ref mismatch gedetecteerd. Opnieuw pushen met HEAD:$PushBranch ..."
            if ($ForcePush) {
                $retryExit = Run-Git -GitArgs @('push','--force','-u','origin',"HEAD:$PushBranch")
            } else {
                $retryExit = Run-Git -GitArgs @('push','-u','origin',"HEAD:$PushBranch")
            }

            return ($retryExit -eq 0)
        }

        function Handle-RepositoryNotFoundText {
            param([string[]]$Lines, [string]$RemoteUrl)

            $outputText = ($Lines | ForEach-Object { [string]$_ }) -join "`n"
            if ($outputText -notmatch 'Repository not found|repository .* not found') {
                return 'none'
            }

            if (-not [string]::IsNullOrWhiteSpace($RemoteUrl)) {
                $confirmResult = & git ls-remote --heads origin 2>&1
                foreach ($line in $confirmResult) {
                    $workflowOutput += [string]$line
                    Write-Output $line
                }

                if ($LASTEXITCODE -eq 0) {
                    Write-Output 'Remote repository is nu bereikbaar; repo-aanmaak overslaan.'
                    return 'none'
                }
            }

                    Write-Output 'GitHub-repository niet gevonden; login/create-flow openen.'
            $repoName = $null
            $ownerName = $null
            $newRepoUrl = 'https://github.com/new'
            if (-not [string]::IsNullOrWhiteSpace($RemoteUrl)) {
                Write-Output "Repo URL: $RemoteUrl"

                if ($RemoteUrl -match 'https://github\.com/(?<owner>[^/]+)/(?<repo>[^/]+?)(?:\.git)?/?$') {
                    $repoName = $Matches['repo']
                    $ownerName = $Matches['owner']
                }

                if (-not [string]::IsNullOrWhiteSpace($repoName)) {
                    $encodedRepoName = [System.Uri]::EscapeDataString($repoName)
                    $newRepoUrl = "https://github.com/new?name=$encodedRepoName"
                    Write-Output "Maak direct aan via: $newRepoUrl"
                } else {
                    Write-Output 'Maak direct aan via: https://github.com/new'
                }
            }

            try {
                Start-Process $newRepoUrl | Out-Null
                Write-Output "GitHub aanmaakpagina geopend: $newRepoUrl"
            } catch {
                Write-Output "Kon GitHub aanmaakpagina niet openen. Open handmatig: $newRepoUrl"
            }

            # Probeer automatische aanmaak via GitHub CLI als die beschikbaar is.
            $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
            if ($ghCmd -and -not [string]::IsNullOrWhiteSpace($ownerName) -and -not [string]::IsNullOrWhiteSpace($repoName)) {
                Write-Output 'Probeer repository automatisch aan te maken via GitHub CLI...'

                $authResult = & gh auth status 2>&1
                foreach ($line in $authResult) {
                    $workflowOutput += [string]$line
                    Write-Output $line
                }

                if ($LASTEXITCODE -eq 0) {
                    $createTarget = "$ownerName/$repoName"
                    $createResult = & gh repo create $createTarget --public --confirm 2>&1
                    foreach ($line in $createResult) {
                        $workflowOutput += [string]$line
                        Write-Output $line
                    }

                    if ($LASTEXITCODE -eq 0) {
                        Write-Output 'Repository automatisch aangemaakt via GitHub CLI.'
                        return 'created'
                    }

                    Write-Output 'Automatische aanmaak via GitHub CLI is mislukt.'
                } else {
                    Write-Output 'GitHub CLI is niet ingelogd; login/create-flow openen.'
                    try {
                        Start-Process pwsh -ArgumentList @(
                            '-NoExit',
                            '-Command',
                            'gh auth login; if ($LASTEXITCODE -eq 0) { gh auth status }'
                        ) | Out-Null
                        Write-Output 'gh login/create-terminal geopend. Rond login af en klik daarna opnieuw op Commit && Push.'
                    } catch {
                        Write-Output 'Kon gh login-terminal niet openen. Run handmatig: gh auth login'
                    }
                }
            } elseif (-not $ghCmd) {
                Write-Output 'GitHub CLI (gh) niet gevonden. Installeer gh of maak repo handmatig aan via de link hierboven.'
            }

            Write-Output 'Druk daarna opnieuw op Commit && Push naar GitHub.'
            return 'manual'
        }

        function Pull-And-RetryPush {
            param([string]$RepoPath, [string]$OriginUrl, [string]$PushBranch, [bool]$ForcePush)
            Write-Output 'Remote heeft al commits. We halen die eerst binnen en proberen daarna opnieuw te pushen...'
            Write-Output 'Dit kan README/LICENSE of andere startbestanden van GitHub samengevoegd laten worden.'
            $pullResult = & git -C $RepoPath pull --no-rebase --allow-unrelated-histories origin $PushBranch 2>&1
            foreach ($line in $pullResult) {
                $workflowOutput += [string]$line
                Write-Output $line
            }
            if ($LASTEXITCODE -ne 0) {
                if (Handle-AuthFailureText -Lines $pullResult) { return $false }
                Write-Output 'Git pull is mislukt. Je moet de remote inhoud mogelijk handmatig samenvoegen.'
                return $false
            }
            Write-Output 'Opnieuw pushen...'
            if ($ForcePush) { $retryExit = Run-Git -GitArgs @('push','--force','-u','origin',$PushBranch) } else { $retryExit = Run-Git -GitArgs @('push','-u','origin',$PushBranch) }
            if ($retryExit -ne 0) { Write-Output 'Push mislukt! Controleer remote URL, branch en rechten.'; return $false }
            Write-Output 'Klaar! Je wijzigingen staan nu op GitHub.'
            return $true
        }

        function Handle-AuthFailureText {
            param([string[]]$Lines)

            $outputText = ($Lines | ForEach-Object { [string]$_ }) -join "`n"
            if ($outputText -notmatch 'could not read Username|Authentication failed|permission denied|support for password authentication|terminal prompts disabled|invalid username or password') {
                return $false
            }

            Write-Output 'GitHub-authenticatie lijkt te ontbreken of te zijn verlopen.'
            $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
            if ($ghCmd) {
                try {
                    Start-Process pwsh -ArgumentList @(
                        '-NoExit',
                        '-Command',
                        'gh auth login; if ($LASTEXITCODE -eq 0) { gh auth status }'
                    ) | Out-Null
                    Write-Output 'gh login/create-terminal geopend. Rond login af en klik daarna opnieuw op Commit && Push.'
                } catch {
                    Write-Output 'Kon gh login-terminal niet openen. Run handmatig: gh auth login'
                }
            } else {
                Write-Output 'GitHub CLI (gh) is niet gevonden. Installeer gh of log in via Git Credential Manager.'
            }

            return $true
        }

        function Emit-GitHubCreateHint {
            param(
                [string]$RemoteUrl,
                [string[]]$FailureLines
            )

            if ([string]::IsNullOrWhiteSpace($RemoteUrl)) {
                return
            }

            $failureText = ($FailureLines | ForEach-Object { [string]$_ }) -join "`n"

            $confirmResult = & git ls-remote --heads origin 2>&1
            foreach ($line in $confirmResult) {
                $workflowOutput += [string]$line
                Write-Output $line
            }

            if ($LASTEXITCODE -eq 0) {
                Write-Output 'GitHub-repository is bereikbaar; repo-aanmaakpagina wordt niet opnieuw geopend.'
                return
            }

            $confirmText = ($confirmResult | ForEach-Object { [string]$_ }) -join "`n"
            $isRepoMissing = ($failureText -match 'Repository not found|repository .* not found') -or ($confirmText -match 'Repository not found|repository .* not found')
            if (-not $isRepoMissing) {
                return
            }

            if ($RemoteUrl -match 'https://github\.com/(?<owner>[^/]+)/(?<repo>[^/]+?)(?:\.git)?/?$') {
                $repoName = $Matches['repo']
                $encodedRepoName = [System.Uri]::EscapeDataString($repoName)
                $createUrl = "https://github.com/new?name=$encodedRepoName"
                Write-Output 'Controleer of de GitHub-repository bestaat en toegankelijk is.'
                Write-Output "Maak/of open via: $createUrl"
                try {
                    Start-Process $createUrl | Out-Null
                    Write-Output "GitHub aanmaakpagina geopend: $createUrl"
                } catch {
                    Write-Output "Kon GitHub aanmaakpagina niet openen. Open handmatig: $createUrl"
                }
                Write-Output 'Druk daarna opnieuw op Commit && Push naar GitHub.'
            }
        }

        function Probe-RemoteRepositoryMissing {
            param([string]$RemoteUrl)

            if ([string]::IsNullOrWhiteSpace($RemoteUrl)) {
                return $false
            }

            $probeResult = & git ls-remote --heads origin 2>&1
            foreach ($line in $probeResult) {
                $workflowOutput += [string]$line
                Write-Output $line
            }

            if ($LASTEXITCODE -eq 0) {
                return $false
            }

            $probeText = ($probeResult | ForEach-Object { [string]$_ }) -join "`n"
            return ($probeText -match 'Repository not found|repository .* not found|could not read Username|Authentication failed')
        }

        function Test-LocalAndRemoteHeadEqual {
            param(
                [string]$RepoPath,
                [string]$PushBranch
            )

            $localHead = & git -C $RepoPath rev-parse HEAD 2>$null
            if ($LASTEXITCODE -ne 0 -or -not $localHead) {
                return $false
            }
            $localHead = ($localHead | Select-Object -First 1).Trim()

            $remoteHeadRaw = & git -C $RepoPath ls-remote --heads origin $PushBranch 2>&1
            foreach ($line in $remoteHeadRaw) {
                $workflowOutput += [string]$line
                Write-Output $line
            }
            if ($LASTEXITCODE -ne 0 -or -not $remoteHeadRaw) {
                return $false
            }

            $remoteHeadLine = ($remoteHeadRaw | Select-Object -First 1)
            if ($remoteHeadLine -match '^(?<hash>[0-9a-f]{40})\s+refs/heads/') {
                $remoteHead = $Matches.hash.Trim()
                return ($localHead -eq $remoteHead)
            }

            return $false
        }

        if (-not (Test-Path (Join-Path $RepoPath '.git'))) {
            Write-Output 'Nieuwe git-repository initialiseren in:'
            Write-Output "  $RepoPath"
            $initResult = & git -C $RepoPath init 2>&1
            foreach ($line in $initResult) {
                $workflowOutput += [string]$line
                Write-Output $line
            }
            if ($LASTEXITCODE -ne 0) { Write-Output 'Git init mislukt.'; return }
        }

        Set-Location $RepoPath

        $remoteUrl = $RemoteUrlInput
        $autoRemoteConstructed = $false
        if ([string]::IsNullOrWhiteSpace($remoteUrl) -and -not [string]::IsNullOrWhiteSpace($GitHubUsername)) {
            $repoName = Split-Path -Path $RepoPath -Leaf
            if (-not [string]::IsNullOrWhiteSpace($repoName)) {
                $remoteUrl = "https://github.com/$GitHubUsername/$repoName.git"
                $autoRemoteConstructed = $true
                Write-Output 'GitHub URL automatisch opgebouwd:'
                Write-Output "  $remoteUrl"
            }
        }
        if ($remoteUrl -eq 'https://github.com/') { $remoteUrl = '' }

        Ensure-DefaultGitIgnore -RepoPath $RepoPath

        Write-Output 'VS Code Save All triggeren...'
        Write-Output 'Huidige git status:'
        $statusResult = Run-Git -GitArgs @('status','--short')

        Write-Output 'Bestanden toevoegen...'
        $addResult = Run-Git -GitArgs @('add','--verbose','-A')
        if ($addResult -ne 0) {
            Write-Output 'Git add met --verbose mislukt; herprobeer zonder --verbose...'
            $addRetryResult = Run-Git -GitArgs @('add','-A')
            if ($addRetryResult -ne 0) {
                if (Test-Path (Join-Path $RepoPath '.git\index.lock')) {
                    Write-Output 'Git add mislukt: index.lock gevonden. Sluit andere git-processen en probeer opnieuw.'
                } else {
                    Write-Output 'Git add mislukt.'
                }
                return
            }
            Write-Output 'Git add retry zonder --verbose gelukt.'
        }
        Write-Output 'Toegevoegde bestanden:'
        Write-StagedFiles

        $originUrl = Get-GitOriginUrl -RepoPath $RepoPath
        if ([string]::IsNullOrWhiteSpace($originUrl) -and -not [string]::IsNullOrWhiteSpace($remoteUrl)) {
            Write-Output 'Origin remote instellen...'
            $remoteAdd = Run-Git -GitArgs @('remote','add','origin',$remoteUrl)
            if ($remoteAdd -ne 0) { Write-Output 'Origin remote kon niet ingesteld worden.'; return }
            $originUrl = Get-GitOriginUrl -RepoPath $RepoPath
        } elseif ($autoRemoteConstructed -and -not [string]::IsNullOrWhiteSpace($originUrl)) {
            $currentNormalized = Normalize-RemoteUrl -Url $originUrl
            $desiredNormalized = Normalize-RemoteUrl -Url $remoteUrl
            if (-not [string]::IsNullOrWhiteSpace($currentNormalized) -and -not [string]::IsNullOrWhiteSpace($desiredNormalized) -and $currentNormalized -ne $desiredNormalized) {
                Write-Output 'Origin remote wijkt af van de automatisch opgebouwde GitHub URL.'
                Write-Output "  Huidig: $originUrl"
                Write-Output "  Nieuw:  $remoteUrl"
                Write-Output 'Origin remote wordt aangepast...'
                $remoteSet = Run-Git -GitArgs @('remote','set-url','origin',$remoteUrl)
                if ($remoteSet -ne 0) { Write-Output 'Origin remote kon niet worden aangepast.'; return }
                $originUrl = Get-GitOriginUrl -RepoPath $RepoPath
            }
        }

        if ($autoRemoteConstructed -and -not [string]::IsNullOrWhiteSpace($originUrl) -and -not [string]::IsNullOrWhiteSpace($remoteUrl)) {
            $currentNormalized = Normalize-RemoteUrl -Url $originUrl
            $desiredNormalized = Normalize-RemoteUrl -Url $remoteUrl
            if (-not [string]::IsNullOrWhiteSpace($currentNormalized) -and -not [string]::IsNullOrWhiteSpace($desiredNormalized) -and $currentNormalized -ne $desiredNormalized) {
                Write-Output 'Veiligheidsblok: origin wijst nog steeds naar een andere repository.'
                Write-Output "  Origin:  $originUrl"
                Write-Output "  Verwacht: $remoteUrl"
                Write-Output 'Push is geblokkeerd om fout pushen te voorkomen. Sluit de app, open opnieuw en probeer nogmaals.'
                return
            }
        }

        $pushBranchInfo = Resolve-PushBranch -RepoPath $RepoPath
        $pushBranch = $pushBranchInfo.PushBranch
        $currentBranch = $pushBranchInfo.CurrentBranch
        if ($currentBranch -ne $pushBranch) {
            Write-Output "Lokale branch wordt aangepast naar: $pushBranch"
            $branchMove = Run-Git -GitArgs @('branch','-M',$pushBranch)
            if ($branchMove -ne 0) { Write-Output "Branch kon niet worden aangepast naar $pushBranch."; return }
        }

        $staged = & git diff --cached --name-only 2>&1
        if (-not $staged) {
            if ($CommitOnly) {
                Write-Output 'Geen staged bestanden gevonden na git add; niets te committen.'
                Write-Output 'Alleen commit-modus actief: push wordt overgeslagen.'
                return
            }

            Write-Output 'Geen staged bestanden gevonden na git add; ga door met bestaande commits pushen.'
            $hasHead = & git rev-parse --verify HEAD 2>$null
            if ($LASTEXITCODE -ne 0) { Write-Output 'Geen commit gevonden om te pushen. Maak eerst een eerste commit.'; return }
            if ([string]::IsNullOrWhiteSpace($originUrl)) { Write-Output 'Geen origin remote gevonden. Commit is lokaal aangemaakt, maar nog niet gepusht.'; return }

            $syncLine = (& git -C $RepoPath status -sb 2>$null | Select-Object -First 1)
            if ($syncLine -and $syncLine -match '\.\.\.origin/' -and $syncLine -notmatch '\[ahead|\[behind') {
                Write-Output 'Repo is schoon en al gesynchroniseerd met origin; niets te committen of pushen.'
                return
            }

            Write-Output 'GitHub-repo preflight starten...'
            Write-Output "Preflight remote: $originUrl"
            $preflight = Invoke-PreflightAndLog -RemoteUrl $originUrl
            foreach ($message in $preflight.Messages) { Write-Output $message }
            if ($preflight.Handled) { return }

            Write-Output 'Geen nieuwe wijzigingen, maar bestaande commits worden gepusht...'
            if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
            if ($pushExit -ne 0) {
                if (Probe-RemoteRepositoryMissing -RemoteUrl $originUrl) {
                    $repoMissingAction = Handle-RepositoryNotFoundText -Lines $workflowOutput -RemoteUrl $originUrl
                    if ($repoMissingAction -eq 'created') {
                        Write-Output 'Repository is aangemaakt. Opnieuw pushen...'
                        if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
                        if ($pushExit -eq 0) {
                            Write-Output 'Klaar! Bestaande commit(s) staan nu op GitHub.'
                            return
                        }
                    } elseif ($repoMissingAction -eq 'manual') {
                        return
                    }
                }

                if (Test-RefspecFailureText -Lines $workflowOutput) {
                    if (Retry-PushWithHeadRef -PushBranch $pushBranch -ForcePush:$ForcePush) {
                        Write-Output 'Klaar! Bestaande commit(s) staan nu op GitHub.'
                        return
                    }
                }
                $repoMissingAction = Handle-RepositoryNotFoundText -Lines $workflowOutput -RemoteUrl $originUrl
                if ($repoMissingAction -eq 'created') {
                    Write-Output 'Repository is aangemaakt. Opnieuw pushen...'
                    if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
                    if ($pushExit -eq 0) {
                        Write-Output 'Klaar! Bestaande commit(s) staan nu op GitHub.'
                        return
                    }
                } elseif ($repoMissingAction -eq 'manual') {
                    return
                }
                if (Test-FetchFirstFailureText -Lines $workflowOutput) {
                    if (-not (Pull-And-RetryPush -RepoPath $RepoPath -OriginUrl $originUrl -PushBranch $pushBranch -ForcePush:$ForcePush)) { return }
                    return
                }

                if (Handle-AuthFailureText -Lines $workflowOutput) {
                    return
                }

                $preflight = Invoke-PreflightAndLog -RemoteUrl $originUrl
                foreach ($message in $preflight.Messages) { Write-Output $message }
                if ($preflight.Handled) {
                    return
                }

                if (Test-LocalAndRemoteHeadEqual -RepoPath $RepoPath -PushBranch $pushBranch) {
                    Write-Output 'Push gaf een foutmelding, maar de remote is al synchroon met de lokale HEAD. Geen actie nodig.'
                    return
                }

                Write-Output 'Push mislukt! Controleer remote URL, branch en rechten.'
                Emit-GitHubCreateHint -RemoteUrl $originUrl -FailureLines $workflowOutput
                return
            }
            Write-Output 'Klaar! Bestaande commit(s) staan nu op GitHub.'
            return
        }

        Write-Output 'Te committen bestanden:'
        $diffResult = Run-Git -GitArgs @('diff','--cached','--name-status')

        if ([string]::IsNullOrWhiteSpace($CommitMsg)) {
            Write-Output 'Commit message ontbreekt. Vul een commit message in.'
            return
        }

        Write-Output 'Committen...'
        $commitResult = & git commit -m $CommitMsg 2>&1
        foreach ($line in $commitResult) {
            $workflowOutput += [string]$line
            Write-Output $line
        }
        $commitExit = $LASTEXITCODE
        if ($commitExit -ne 0) {
            $commitText = ($commitResult | ForEach-Object { [string]$_ }) -join "`n"
            if ($commitText -match 'nothing to commit|working tree clean') {
                if ($CommitOnly) {
                    Write-Output 'Geen nieuwe commit nodig; alleen commit-modus actief, push wordt overgeslagen.'
                    return
                }
                Write-Output 'Geen nieuwe commit nodig; we proberen bestaande commits te pushen.'
            } elseif ($commitText -match 'empty commit message|Aborting commit due to empty commit message') {
                Write-Output 'Commit message ontbreekt. Vul een commit message in.'
                return
            } else {
                Write-Output 'Commit mislukt.'
                return
            }
        }

        if ($CommitOnly) {
            Write-Output 'Commit afgerond. Alleen commit-modus actief: push wordt overgeslagen.'
            return
        }

        if ([string]::IsNullOrWhiteSpace($originUrl)) { Write-Output 'Geen origin remote gevonden. Commit is lokaal aangemaakt, maar nog niet gepusht.'; return }

        $preflight = Invoke-PreflightAndLog -RemoteUrl $originUrl
        foreach ($message in $preflight.Messages) { Write-Output $message }
        if ($preflight.Handled) { return }

        Write-Output 'Pushen naar GitHub...'
        if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
        if ($pushExit -ne 0) {
            if (Probe-RemoteRepositoryMissing -RemoteUrl $originUrl) {
                $repoMissingAction = Handle-RepositoryNotFoundText -Lines $workflowOutput -RemoteUrl $originUrl
                if ($repoMissingAction -eq 'created') {
                    Write-Output 'Repository is aangemaakt. Opnieuw pushen...'
                    if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
                    if ($pushExit -eq 0) {
                        Write-Output 'Klaar! Je wijzigingen staan nu op GitHub.'
                        return
                    }
                } elseif ($repoMissingAction -eq 'manual') {
                    return
                }
            }

            if (Test-RefspecFailureText -Lines $workflowOutput) {
                if (Retry-PushWithHeadRef -PushBranch $pushBranch -ForcePush:$ForcePush) {
                    Write-Output 'Klaar! Je wijzigingen staan nu op GitHub.'
                    return
                }
            }
            $repoMissingAction = Handle-RepositoryNotFoundText -Lines $workflowOutput -RemoteUrl $originUrl
            if ($repoMissingAction -eq 'created') {
                Write-Output 'Repository is aangemaakt. Opnieuw pushen...'
                if ($ForcePush) { $pushExit = Run-Git -GitArgs @('push','--force','-u','origin',$pushBranch) } else { $pushExit = Run-Git -GitArgs @('push','-u','origin',$pushBranch) }
                if ($pushExit -eq 0) {
                    Write-Output 'Klaar! Je wijzigingen staan nu op GitHub.'
                    return
                }
            } elseif ($repoMissingAction -eq 'manual') {
                return
            }
            if (Test-FetchFirstFailureText -Lines $workflowOutput) {
                if (-not (Pull-And-RetryPush -RepoPath $RepoPath -OriginUrl $originUrl -PushBranch $pushBranch -ForcePush:$ForcePush)) { return }
            } else {
                if (Handle-AuthFailureText -Lines $workflowOutput) {
                    return
                }

                $preflight = Invoke-PreflightAndLog -RemoteUrl $originUrl
                foreach ($message in $preflight.Messages) { Write-Output $message }
                if ($preflight.Handled) {
                    return
                }

                if (Test-LocalAndRemoteHeadEqual -RepoPath $RepoPath -PushBranch $pushBranch) {
                    Write-Output 'Push gaf een foutmelding, maar de remote is al synchroon met de lokale HEAD. Geen actie nodig.'
                    return
                }

                Write-Output 'Push mislukt! Controleer remote URL, branch en rechten.'
                Emit-GitHubCreateHint -RemoteUrl $originUrl -FailureLines $workflowOutput
            }
            return
        }

        Write-Output 'Klaar! Je wijzigingen staan nu op GitHub.'
    }

    if ($script:GitJob -and $script:GitJob.State -eq 'Running') {
        return
    }

    $script:jobOutputCache = @()
    $script:GitJobRepoPath = $RepoPath
    $script:RepoCreatePageOpened = $false
    $script:GitJob = Start-Job -ScriptBlock $jobScript -ArgumentList $RepoPath, $ProjectPath, $CommitMsg, $GitHubUsername, $RemoteUrlInput, $ForcePush, $CommitOnly
    $script:GitJobOutputIndex = 0

    if (-not $script:GitJobTimer) {
        $script:GitJobTimer = New-Object System.Windows.Forms.Timer
        $script:GitJobTimer.Interval = 250
        $script:GitJobTimer.Add_Tick({
            if (-not $script:GitJob) { return }
            $newOutput = Receive-Job -Job $script:GitJob -Keep -ErrorAction SilentlyContinue
            if ($newOutput) {
                foreach ($line in $newOutput) {
                    if ($script:jobOutputCache -notcontains $line) {
                        $script:jobOutputCache += $line

                        $lineText = [string]$line
                        if (-not $script:RepoCreatePageOpened -and $lineText -match 'https://github\.com/new\?name=[^\s]+|https://github\.com/new|https://github\.com/login') {
                            $openUrl = $Matches[0]
                            try {
                                Start-Process $openUrl | Out-Null
                                Write-Log "  Browser geopend: $openUrl" ([System.Drawing.Color]::Khaki)
                                $script:RepoCreatePageOpened = $true
                            } catch {
                                Write-Log "  Kon browser niet openen. Open handmatig: $openUrl" ([System.Drawing.Color]::Khaki)
                            }
                        }

                        $color = if ([string]$line -match '^error:|^fatal:') { [System.Drawing.Color]::Salmon }
                                 elseif ([string]$line -match '^hint:') { [System.Drawing.Color]::SkyBlue }
                                 elseif ([string]$line -match 'Klaar!') { [System.Drawing.Color]::LightGreen }
                                 else { [System.Drawing.Color]::LightGray }
                        Write-Log "  $line" $color
                    }
                }
            }

            if ($script:GitJob.State -in @('Completed','Failed','Stopped')) {
                $script:GitJobTimer.Stop()
                if ($script:GitJob.State -eq 'Completed') {
                    $result = Receive-Job -Job $script:GitJob -ErrorAction SilentlyContinue | Out-String
                    if ($result -match 'GitHub URL automatisch opgebouwd') { }

                    if ($script:GitJobRepoPath) {
                        $pushReportedSuccess = $false
                        $workflowReportedFailure = $false
                        foreach ($line in $script:jobOutputCache) {
                            if ([string]$line -match '^Klaar!|^Commit afgerond\. Alleen commit-modus actief|^Push gaf een foutmelding, maar remote staat al gelijk aan lokaal\. Geen actie nodig\.$') {
                                $pushReportedSuccess = $true
                                break
                            }
                            if ([string]$line -match 'mislukt|Fout:') {
                                $workflowReportedFailure = $true
                            }
                        }

                        if (-not $pushReportedSuccess -and $workflowReportedFailure) {
                            Write-Log "  Workflow eindigde met fout; remote-statuscontrole overgeslagen." ([System.Drawing.Color]::Khaki)
                            $savedLogPath = Save-WorkflowLogToRepo -RepoPath $script:GitJobRepoPath
                            if ($savedLogPath) {
                                Write-Log "  Log opgeslagen in: $savedLogPath" ([System.Drawing.Color]::LightGreen)
                            } else {
                                Write-Log "  Kon log niet opslaan in de projectmap." ([System.Drawing.Color]::Salmon)
                            }

                            Remove-Job -Job $script:GitJob -Force -ErrorAction SilentlyContinue
                            $script:GitJob = $null
                            $script:GitJobRepoPath = $null
                            $script:RepoCreatePageOpened = $false
                            $btnPush.Enabled = $true
                            $btnBrowse.Enabled = $true
                            $btnClear.Enabled = $true
                            $btnGhLogin.Enabled = $true
                            $btnClose.Enabled = $true
                            return
                        }

                        & git -C $script:GitJobRepoPath fetch origin --prune 2>$null | Out-Null
                        $fetchOk = ($LASTEXITCODE -eq 0)
                        if (-not $fetchOk) {
                            Write-Log "  Kon origin niet verversen; status kan verouderd zijn (tijdelijk netwerk/auth/proxy?)." ([System.Drawing.Color]::Khaki)
                        }

                        $syncLine = (& git -C $script:GitJobRepoPath status -sb 2>$null | Select-Object -First 1)
                        if ($syncLine) {
                            Write-Log "`nEindstatus:" ([System.Drawing.Color]::Cyan)
                            Write-Log "  $syncLine" ([System.Drawing.Color]::Khaki)
                            if ($syncLine -match '\[ahead|\[behind') {
                                Write-Log "  Let op: lokale en remote branch lopen nog niet volledig gelijk." ([System.Drawing.Color]::Khaki)
                            } elseif ($syncLine -match '\.\.\.origin/') {
                                if ($fetchOk) {
                                    & git -C $script:GitJobRepoPath ls-remote --heads origin 2>$null | Out-Null
                                    if ($LASTEXITCODE -eq 0) {
                                        Write-Log "  OK: lokale branch is gesynchroniseerd met origin." ([System.Drawing.Color]::LightGreen)
                                    } elseif ($pushReportedSuccess) {
                                        Write-Log "  Live remote-check faalde, maar push gaf eerder succes. Controleer later opnieuw met git fetch." ([System.Drawing.Color]::Khaki)
                                    } else {
                                        Write-Log "  Remote niet bereikbaar; tracking-status kan verouderd zijn. Controleer repo/rechten op GitHub." ([System.Drawing.Color]::Salmon)
                                    }
                                } elseif ($pushReportedSuccess) {
                                    Write-Log "  Push lijkt gelukt; live remote-check overgeslagen door fetch-fout. Probeer later nog eens." ([System.Drawing.Color]::Khaki)
                                } else {
                                    Write-Log "  Remote niet bereikbaar; tracking-status kan verouderd zijn. Controleer repo/rechten op GitHub." ([System.Drawing.Color]::Salmon)
                                }
                            }
                        }
                    }

                    $savedLogPath = Save-WorkflowLogToRepo -RepoPath $script:GitJobRepoPath
                    if ($savedLogPath) {
                        Write-Log "  Log opgeslagen in: $savedLogPath" ([System.Drawing.Color]::LightGreen)
                    } else {
                        Write-Log "  Kon log niet opslaan in de projectmap." ([System.Drawing.Color]::Salmon)
                    }
                }
                Remove-Job -Job $script:GitJob -Force -ErrorAction SilentlyContinue
                $script:GitJob = $null
                $script:GitJobRepoPath = $null
                $script:RepoCreatePageOpened = $false
                $btnPush.Enabled = $true
                $btnBrowse.Enabled = $true
                $btnClear.Enabled = $true
                $btnGhLogin.Enabled = $true
                $btnClose.Enabled = $true
            }
        })
    }

    $btnPush.Enabled = $false
    $btnBrowse.Enabled = $false
    $btnClear.Enabled = $false
    $btnGhLogin.Enabled = $false
    $btnClose.Enabled = $false
    $script:GitJobTimer.Start()

}


function Get-GitRepoRoot {
    param([string]$StartPath)

    if ([string]::IsNullOrWhiteSpace($StartPath) -or -not (Test-Path $StartPath)) {
        return $null
    }

    $resolvedPath = (Resolve-Path $StartPath).Path
    $result = & git -C $resolvedPath rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -eq 0 -and $result) {
        return ($result | Select-Object -First 1).Trim()
    }

    return $null
}

function Get-GitOriginUrl {
    param([string]$RepoPath)

    $result = & git -C $RepoPath remote get-url origin 2>$null
    if ($LASTEXITCODE -eq 0 -and $result) {
        return ($result | Select-Object -First 1).Trim()
    }

    return $null
}

function Get-CurrentBranchName {
    param([string]$RepoPath)

    $result = & git -C $RepoPath branch --show-current 2>$null
    if ($LASTEXITCODE -eq 0 -and $result) {
        $branchName = ($result | Select-Object -First 1).Trim()
        if (-not [string]::IsNullOrWhiteSpace($branchName)) {
            return $branchName
        }
    }

    return $null
}

function Get-RemoteDefaultBranch {
    param([string]$RepoPath)

    $result = & git -C $RepoPath ls-remote --symref origin HEAD 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $result) {
        return $null
    }

    foreach ($line in $result) {
        if ($line -match '^ref:\s+refs/heads/(?<branch>[^\s]+)\s+HEAD$') {
            return $Matches.branch.Trim()
        }
    }

    return $null
}

function Resolve-PushBranch {
    param([string]$RepoPath)

    $currentBranch = Get-CurrentBranchName -RepoPath $RepoPath
    if ([string]::IsNullOrWhiteSpace($currentBranch)) {
        $currentBranch = "master"
    }

    $remoteDefaultBranch = Get-RemoteDefaultBranch -RepoPath $RepoPath
    $pushBranch = $currentBranch
    if (-not [string]::IsNullOrWhiteSpace($remoteDefaultBranch)) {
        $pushBranch = $remoteDefaultBranch
    }

    return @{
        CurrentBranch = $currentBranch
        PushBranch = $pushBranch
    }
}

function Initialize-GitRepository {
    param([string]$RepoPath)

    Write-Log "`nNieuwe git-repository initialiseren in:" ([System.Drawing.Color]::Cyan)
    Write-Log "  $RepoPath" ([System.Drawing.Color]::Cyan)

    $exitCode = Invoke-Git -GitArgs @("init")
    if ($exitCode -ne 0) {
        Write-Log "`nGit init mislukt." ([System.Drawing.Color]::Salmon)
        return $false
    }

    return $true
}

function Ensure-DefaultGitIgnore {
    param([string]$RepoPath)

    $gitIgnorePath = Join-Path $RepoPath ".gitignore"

    $requiredRules = @(
        "__pycache__/"
        "*.py[cod]"
        "*.pyo"
        "*.pyd"
        ".venv/"
        "venv/"
        "env/"
        "build/"
        "dist/"
        "*.spec"
        ".pytest_cache/"
        ".mypy_cache/"
        ".ruff_cache/"
        ".DS_Store"
        "Thumbs.db"
    )

    if (-not (Test-Path $gitIgnorePath)) {
        $defaultGitIgnore = @(
            "# Python"
            "__pycache__/"
            "*.py[cod]"
            "*.pyo"
            "*.pyd"
            ""
            "# Virtual environments"
            ".venv/"
            "venv/"
            "env/"
            ""
            "# Build artifacts"
            "build/"
            "dist/"
            "*.spec"
            ""
            "# Tool caches"
            ".pytest_cache/"
            ".mypy_cache/"
            ".ruff_cache/"
            ""
            "# OS"
            ".DS_Store"
            "Thumbs.db"
        )

        Set-Content -Path $gitIgnorePath -Value $defaultGitIgnore -Encoding UTF8
        Write-Log "`.gitignore aangemaakt met standaard Python-regels." ([System.Drawing.Color]::Khaki)
        return
    }

    $existingLines = Get-Content -Path $gitIgnorePath -ErrorAction SilentlyContinue
    $existingRules = @{}
    foreach ($line in $existingLines) {
        $normalized = $line.Trim()
        if (-not [string]::IsNullOrWhiteSpace($normalized) -and -not $normalized.StartsWith("#")) {
            $existingRules[$normalized] = $true
        }
    }

    $missingRules = @()
    foreach ($rule in $requiredRules) {
        if (-not $existingRules.ContainsKey($rule)) {
            $missingRules += $rule
        }
    }

    if ($missingRules.Count -gt 0) {
        Add-Content -Path $gitIgnorePath -Value ""
        Add-Content -Path $gitIgnorePath -Value "# Added by Git Quick Push"
        Add-Content -Path $gitIgnorePath -Value $missingRules
        Write-Log "`.gitignore aangevuld met ontbrekende standaardregels." ([System.Drawing.Color]::Khaki)
    }
}

# ─── Formulier bouwen ──────────────────────────────────────────────────────
$form = New-Object System.Windows.Forms.Form
$form.Text = "Git Quick Push"
$form.Size = New-Object System.Drawing.Size(660, 560)
$form.StartPosition = "CenterScreen"
$form.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$form.ForeColor = [System.Drawing.Color]::White
$form.Font = New-Object System.Drawing.Font("Segoe UI", 10)
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false

# Label: Projectmap
$lblFolder = New-Object System.Windows.Forms.Label
$lblFolder.Text = "Git-projectmap:"
$lblFolder.Location = New-Object System.Drawing.Point(15, 15)
$lblFolder.Size = New-Object System.Drawing.Size(120, 22)
$form.Controls.Add($lblFolder)

# Tekstveld: pad naar map
$txtFolder = New-Object System.Windows.Forms.TextBox
$txtFolder.Location = New-Object System.Drawing.Point(140, 13)
$txtFolder.Size = New-Object System.Drawing.Size(390, 24)
$txtFolder.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
$txtFolder.ForeColor = [System.Drawing.Color]::White
$txtFolder.BorderStyle = "FixedSingle"
$form.Controls.Add($txtFolder)

# Knop: map kiezen
$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = "Bladeren..."
$btnBrowse.Location = New-Object System.Drawing.Point(545, 11)
$btnBrowse.Size = New-Object System.Drawing.Size(90, 28)
$btnBrowse.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnBrowse.FlatStyle = "Flat"
$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Kies de hoofdmap van je git-project"
    $dlg.RootFolder = [System.Environment+SpecialFolder]::MyComputer
    $dlg.SelectedPath = "C:\"
    if ($dlg.ShowDialog() -eq "OK") {
        $txtFolder.Text = $dlg.SelectedPath
    }
})
$form.Controls.Add($btnBrowse)

# Label: Commit message
$lblMsg = New-Object System.Windows.Forms.Label
$lblMsg.Text = "Commit message:"
$lblMsg.Location = New-Object System.Drawing.Point(15, 55)
$lblMsg.Size = New-Object System.Drawing.Size(120, 22)
$form.Controls.Add($lblMsg)

# Tekstveld: commit message
$txtMsg = New-Object System.Windows.Forms.TextBox
$txtMsg.Location = New-Object System.Drawing.Point(140, 53)
$txtMsg.Size = New-Object System.Drawing.Size(495, 24)
$txtMsg.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
$txtMsg.ForeColor = [System.Drawing.Color]::White
$txtMsg.BorderStyle = "FixedSingle"
$form.Controls.Add($txtMsg)

# Label: GitHub gebruikersnaam
$lblUser = New-Object System.Windows.Forms.Label
$lblUser.Text = "GitHub gebruiker:"
$lblUser.Location = New-Object System.Drawing.Point(15, 95)
$lblUser.Size = New-Object System.Drawing.Size(120, 22)
$form.Controls.Add($lblUser)

# Tekstveld: GitHub gebruikersnaam (persistent)
$txtUser = New-Object System.Windows.Forms.TextBox
$txtUser.Location = New-Object System.Drawing.Point(140, 93)
$txtUser.Size = New-Object System.Drawing.Size(495, 24)
$txtUser.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
$txtUser.ForeColor = [System.Drawing.Color]::White
$txtUser.BorderStyle = "FixedSingle"
$form.Controls.Add($txtUser)

# Label: GitHub remote URL
$lblRemote = New-Object System.Windows.Forms.Label
$lblRemote.Text = "GitHub URL (optioneel):"
$lblRemote.Location = New-Object System.Drawing.Point(15, 135)
$lblRemote.Size = New-Object System.Drawing.Size(120, 22)
$form.Controls.Add($lblRemote)

# Tekstveld: GitHub remote URL
$txtRemote = New-Object System.Windows.Forms.TextBox
$txtRemote.Location = New-Object System.Drawing.Point(140, 133)
$txtRemote.Size = New-Object System.Drawing.Size(495, 24)
$txtRemote.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
$txtRemote.ForeColor = [System.Drawing.Color]::White
$txtRemote.BorderStyle = "FixedSingle"
$txtRemote.Text = "https://github.com/"
$form.Controls.Add($txtRemote)

# Checkbox: force push
$chkForce = New-Object System.Windows.Forms.CheckBox
$chkForce.Text = "Force push (--force) — gebruik alleen als jij de enige ontwikkelaar bent"
$chkForce.Location = New-Object System.Drawing.Point(15, 170)
$chkForce.Size = New-Object System.Drawing.Size(620, 22)
$chkForce.ForeColor = [System.Drawing.Color]::Orange
$form.Controls.Add($chkForce)

# Checkbox: alleen commit (geen push)
$chkCommitOnly = New-Object System.Windows.Forms.CheckBox
$chkCommitOnly.Text = "Alleen commit lokaal (niet pushen naar GitHub)"
$chkCommitOnly.Location = New-Object System.Drawing.Point(15, 194)
$chkCommitOnly.Size = New-Object System.Drawing.Size(620, 22)
$chkCommitOnly.ForeColor = [System.Drawing.Color]::Khaki
$chkCommitOnly.Add_CheckedChanged({
    if ($chkCommitOnly.Checked) {
        $chkForce.Checked = $false
        $chkForce.Enabled = $false
        if ($btnPush) {
            $btnPush.Text = "Commit naar Git"
            $btnPush.BackColor = [System.Drawing.Color]::FromArgb(0, 153, 102)
        }
    } else {
        $chkForce.Enabled = $true
        if ($btnPush) {
            $btnPush.Text = "Commit naar Git / Push naar GitHub"
            $btnPush.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
        }
    }
})
$form.Controls.Add($chkCommitOnly)

# Knop: Push uitvoeren
$btnPush = New-Object System.Windows.Forms.Button
$btnPush.Text = "Commit naar Git / Push naar GitHub"
$btnPush.Location = New-Object System.Drawing.Point(15, 226)
$btnPush.Size = New-Object System.Drawing.Size(620, 34)
$btnPush.BackColor = [System.Drawing.Color]::FromArgb(0, 122, 204)
$btnPush.ForeColor = [System.Drawing.Color]::White
$btnPush.FlatStyle = "Flat"
$btnPush.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($btnPush)

# Logvenster
$txtLog = New-Object System.Windows.Forms.RichTextBox
$txtLog.Location = New-Object System.Drawing.Point(15, 272)
$txtLog.Size = New-Object System.Drawing.Size(620, 216)
$txtLog.BackColor = [System.Drawing.Color]::FromArgb(20, 20, 20)
$txtLog.ForeColor = [System.Drawing.Color]::LightGray
$txtLog.ReadOnly = $true
$txtLog.BorderStyle = "FixedSingle"
$txtLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$txtLog.ScrollBars = "Vertical"
$form.Controls.Add($txtLog)

# Knop: log wissen
$btnClear = New-Object System.Windows.Forms.Button
$btnClear.Text = "Log wissen"
$btnClear.Location = New-Object System.Drawing.Point(15, 498)
$btnClear.Size = New-Object System.Drawing.Size(100, 26)
$btnClear.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnClear.FlatStyle = "Flat"
$btnClear.Add_Click({ $txtLog.Clear() })
$form.Controls.Add($btnClear)

# Knop: GitHub login via gh
$btnGhLogin = New-Object System.Windows.Forms.Button
$btnGhLogin.Text = "GitHub login (gh)"
$btnGhLogin.Location = New-Object System.Drawing.Point(125, 498)
$btnGhLogin.Size = New-Object System.Drawing.Size(140, 26)
$btnGhLogin.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnGhLogin.FlatStyle = "Flat"
$btnGhLogin.Add_Click({
    $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
    if (-not $ghCmd) {
        [System.Windows.Forms.MessageBox]::Show(
            "GitHub CLI (gh) is niet gevonden. Installeer eerst GitHub CLI.",
            "gh niet gevonden",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return
    }

    try {
        Start-Process pwsh -ArgumentList @(
            '-NoExit',
            '-Command',
            'gh auth login; if ($LASTEXITCODE -eq 0) { gh auth status }'
        ) | Out-Null
        Write-Log "GitHub login-terminal geopend. Rond de gh login daar af." ([System.Drawing.Color]::Khaki)
    } catch {
        Write-Log "Kon gh login-terminal niet openen. Run handmatig: gh auth login" ([System.Drawing.Color]::Khaki)
    }
})
$form.Controls.Add($btnGhLogin)

# Knop: sluiten
$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = "Sluiten"
$btnClose.Location = New-Object System.Drawing.Point(535, 498)
$btnClose.Size = New-Object System.Drawing.Size(100, 26)
$btnClose.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
$btnClose.FlatStyle = "Flat"
$btnClose.Add_Click({ $form.Close() })
$form.Controls.Add($btnClose)

# Vul automatisch de huidige map in als die een git-repo is
$currentDir = Get-Location
if (Test-Path (Join-Path $currentDir ".git")) {
    $txtFolder.Text = $currentDir.Path
}

# Laad persistente GUI-instellingen
$guiSettings = Load-GuiSettings
if ($guiSettings.ContainsKey("GitHubUsername")) {
    $txtUser.Text = $guiSettings.GitHubUsername
}

# ─── Push-logica ───────────────────────────────────────────────────────────
$btnPush.Add_Click({
    $txtLog.Clear()
    Write-Log "Git Quick Push build: 2026-06-07.3" ([System.Drawing.Color]::SkyBlue)
    Write-Log "Script: $PSScriptRoot\git_quickpush_gui.ps1" ([System.Drawing.Color]::SkyBlue)
    $projectPath = $txtFolder.Text.Trim()
    $commitMsg   = $txtMsg.Text.Trim()
    $githubUserInput = $txtUser.Text.Trim()
    $remoteUrlInput = $txtRemote.Text.Trim()
    $forcePush   = $chkForce.Checked
    $commitOnly  = $chkCommitOnly.Checked
    $repoRoot    = $null
    $isNewRepo   = $false
    $originUrl   = $null

    # Validaties
    if ([string]::IsNullOrWhiteSpace($projectPath)) {
        Write-Log "Fout: kies eerst een projectmap." ([System.Drawing.Color]::Salmon)
        return
    }
    $repoRoot = Get-GitRepoRoot -StartPath $projectPath
    if (-not $repoRoot) {
        if (-not (Test-Path $projectPath)) {
            Write-Log "Fout: '$projectPath' bestaat niet." ([System.Drawing.Color]::Salmon)
            return
        }

        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Deze map is nog geen git-repository.`n`nWil je hier automatisch een nieuwe git-repository aanmaken?",
            "Nieuwe Git-repository",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
            Write-Log "Actie geannuleerd: geen bestaande git-repository gevonden." ([System.Drawing.Color]::Yellow)
            return
        }

        $repoRoot = $projectPath
        $isNewRepo = $true
    }
    if ($remoteUrlInput -eq "https://github.com/") {
        $remoteUrlInput = ""
    }

    # Gebruikersnaam persistent opslaan
    try {
        Save-GuiSettings -GitHubUsername $githubUserInput
    } catch {
        Write-Log "Kon gebruikersnaam niet opslaan in instellingen." ([System.Drawing.Color]::Khaki)
    }

    if ($repoRoot -ne $projectPath) {
        Write-Log "Gekozen map ligt binnen git-repository:" ([System.Drawing.Color]::Khaki)
        Write-Log "  $repoRoot" ([System.Drawing.Color]::Khaki)
        $txtFolder.Text = $repoRoot
    }

    # Veiligheidscheck: voorkom onbedoeld pushen van de map waar deze tool zelf staat.
    try {
        $toolRoot = ((Resolve-Path $PSScriptRoot).Path.TrimEnd('\\','/')) -replace '/', '\\'
        $resolvedRepoRoot = ((Resolve-Path $repoRoot).Path.TrimEnd('\\','/')) -replace '/', '\\'

        $isToolRoot = $resolvedRepoRoot -ieq $toolRoot
        $isSubFolderOfToolRoot = $resolvedRepoRoot.StartsWith("$toolRoot\\", [System.StringComparison]::OrdinalIgnoreCase)
        $repoLeafName = Split-Path -Path $resolvedRepoRoot -Leaf
        $hasQuickPushScript = Test-Path (Join-Path $resolvedRepoRoot 'git_quickpush_gui.ps1')
        $hasQuickPushStarter = Test-Path (Join-Path $resolvedRepoRoot 'Start_GitQuickPush.bat')
        $isQuickPushByFiles = $hasQuickPushScript -and $hasQuickPushStarter
        $isQuickPushByName = $repoLeafName -ieq 'GitQuickPush'

        $originUrlForSafety = $null
        try {
            $originUrlForSafety = Get-GitOriginUrl -RepoPath $resolvedRepoRoot
        } catch {
            $originUrlForSafety = $null
        }
        $isQuickPushByRemote = -not [string]::IsNullOrWhiteSpace($originUrlForSafety) -and ($originUrlForSafety -match 'github\.com[:/][^/]+/GitQuickPush(?:\.git)?/?$')

        if ($isToolRoot -or $isSubFolderOfToolRoot -or $isQuickPushByFiles -or $isQuickPushByName -or $isQuickPushByRemote) {
            Write-Log "Fout: de gekozen map lijkt de GitQuickPush-repository (of een submap). Kies een andere projectmap." ([System.Drawing.Color]::Salmon)
            Write-Log "De app blijft open, zodat je direct een andere map kunt kiezen." ([System.Drawing.Color]::Khaki)
            [System.Windows.Forms.MessageBox]::Show(
                "De gekozen map lijkt de GitQuickPush-repository of een submap daarvan.`n`nPushen hiervan is geblokkeerd.`n`nDe app blijft open; kies een andere projectmap.",
                "Push Geblokkeerd",
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Stop
            ) | Out-Null
            return
        }
    } catch {
        # Als padresolutie faalt, ga gewoon verder met normale workflow.
    }

    Start-GitWorkflowJob -RepoPath $repoRoot -ProjectPath $projectPath -CommitMsg $commitMsg -GitHubUsername $githubUserInput -RemoteUrlInput $remoteUrlInput -ForcePush $forcePush -CommitOnly $commitOnly
    return

    # Navigeer naar projectmap
    Push-Location $repoRoot
    try {
        if ([string]::IsNullOrWhiteSpace($remoteUrlInput) -and -not [string]::IsNullOrWhiteSpace($githubUserInput)) {
            $repoName = Split-Path -Path $repoRoot -Leaf
            if (-not [string]::IsNullOrWhiteSpace($repoName)) {
                $remoteUrlInput = "https://github.com/$githubUserInput/$repoName.git"
                Write-Log "GitHub URL automatisch opgebouwd:" ([System.Drawing.Color]::Khaki)
                Write-Log "  $remoteUrlInput" ([System.Drawing.Color]::Khaki)
                $txtRemote.Text = $remoteUrlInput
            }
        }

        if ($isNewRepo) {
            if (-not (Initialize-GitRepository -RepoPath $repoRoot)) {
                return
            }

            if (-not [string]::IsNullOrWhiteSpace($remoteUrlInput)) {
                Write-Log "`nOrigin remote instellen..." ([System.Drawing.Color]::Cyan)
                $exitCode = Invoke-Git -GitArgs @("remote", "add", "origin", $remoteUrlInput)
                if ($exitCode -ne 0) {
                    Write-Log "`nOrigin remote kon niet ingesteld worden." ([System.Drawing.Color]::Salmon)
                    return
                }
                $originUrl = $remoteUrlInput
            }
        }

        Ensure-DefaultGitIgnore -RepoPath $repoRoot

        # VS Code Save All
        $codeCmd = Get-Command code -ErrorAction SilentlyContinue
        if ($codeCmd) {
            Write-Log "VS Code Save All triggeren..." ([System.Drawing.Color]::Cyan)
            & $codeCmd.Source --reuse-window --command workbench.action.files.saveAll 2>$null
            Start-Sleep -Milliseconds 800
        }

        # Git status
        Write-Log "`nHuidige git status:" ([System.Drawing.Color]::Cyan)
        Invoke-Git -GitArgs @("status", "--short") | Out-Null

        # Alles toevoegen
        Write-Log "`nBestanden toevoegen..." ([System.Drawing.Color]::Cyan)
        Invoke-Git -GitArgs @("add", "--verbose", "-A") | Out-Null
        Write-Log "Toegevoegde bestanden:" ([System.Drawing.Color]::Cyan)
        Write-StagedFiles -UseLog

        # Controleer of er iets te committen is
        $staged = & git diff --cached --name-only 2>&1
        if (-not $staged) {
            Write-Log "Geen staged bestanden gevonden na git add; ga door met bestaande commits pushen." ([System.Drawing.Color]::Khaki)
            # Geen nieuwe commit nodig; probeer wel eerste push te doen indien mogelijk.
            $originUrl = Get-GitOriginUrl -RepoPath $repoRoot
            if ([string]::IsNullOrWhiteSpace($originUrl) -and -not [string]::IsNullOrWhiteSpace($remoteUrlInput)) {
                Write-Log "`nOrigin remote instellen..." ([System.Drawing.Color]::Cyan)
                $exitCode = Invoke-Git -GitArgs @("remote", "add", "origin", $remoteUrlInput)
                if ($exitCode -ne 0) {
                    Write-Log "`nOrigin remote kon niet ingesteld worden." ([System.Drawing.Color]::Salmon)
                    return
                }
                $originUrl = Get-GitOriginUrl -RepoPath $repoRoot
            }

            if (-not [string]::IsNullOrWhiteSpace($originUrl)) {
                $hasHead = & git rev-parse --verify HEAD 2>$null
                if ($LASTEXITCODE -ne 0) {
                    Write-Log "`nGeen commit gevonden om te pushen. Maak eerst een eerste commit." ([System.Drawing.Color]::Khaki)
                    return
                }

                $syncLine = (& git -C $repoRoot status -sb 2>$null | Select-Object -First 1)
                if ($syncLine -and $syncLine -match '\.\.\.origin/' -and $syncLine -notmatch '\[ahead|\[behind') {
                    Write-Log "Repo is schoon en al gesynchroniseerd met origin; niets te committen of pushen." ([System.Drawing.Color]::LightGreen)
                    return
                }

                Write-Log "GitHub-repo preflight starten..." ([System.Drawing.Color]::Khaki)
                $pushBranchInfo = Resolve-PushBranch -RepoPath $repoRoot
                $currentBranch = $pushBranchInfo.CurrentBranch
                $pushBranch = $pushBranchInfo.PushBranch

                if ($currentBranch -ne $pushBranch) {
                    Write-Log "`nLokale branch wordt aangepast naar: $pushBranch" ([System.Drawing.Color]::Khaki)
                    $exitCode = Invoke-Git -GitArgs @("branch", "-M", $pushBranch)
                    if ($exitCode -ne 0) {
                        Write-Log "`nBranch kon niet worden aangepast naar $pushBranch." ([System.Drawing.Color]::Salmon)
                        return
                    }
                }

                Write-Log "`nGeen nieuwe wijzigingen, maar bestaande commits worden gepusht..." ([System.Drawing.Color]::Cyan)
                if ($forcePush) {
                    $exitCode = Invoke-Git -GitArgs @("push", "--force", "-u", "origin", $pushBranch)
                } else {
                    $exitCode = Invoke-Git -GitArgs @("push", "-u", "origin", $pushBranch)
                }

                if ($exitCode -ne 0) {
                    if (Test-FetchFirstFailure) {
                        if (-not (Sync-WithRemoteAndRetryPush -RepoPath $repoRoot -OriginUrl $originUrl -PushBranch $pushBranch -ForcePush:$forcePush)) {
                            return
                        }
                    } else {
                        Handle-PushFailure -OriginUrl $originUrl
                    }
                } else {
                    Write-Log "`nKlaar! Bestaande commit(s) staan nu op GitHub." ([System.Drawing.Color]::LightGreen)
                    $txtMsg.Clear()
                }
                return
            }

            Write-Log "`nGeen wijzigingen om te committen. Vul een GitHub URL in om een eerste push te doen." ([System.Drawing.Color]::Yellow)
            return
        }

        if ([string]::IsNullOrWhiteSpace($commitMsg)) {
            Write-Log "Fout: vul een commit message in." ([System.Drawing.Color]::Salmon)
            return
        }

        Write-Log "`nTe committen bestanden:" ([System.Drawing.Color]::Cyan)
        Invoke-Git -GitArgs @("diff", "--cached", "--name-status") | Out-Null

        # Commit
        Write-Log "`nCommitten..." ([System.Drawing.Color]::Cyan)
        $exitCode = Invoke-Git -GitArgs @("commit", "-m", $commitMsg)
        if ($exitCode -ne 0) {
            Write-Log "`nCommit mislukt." ([System.Drawing.Color]::Salmon)
            return
        }

        # Push
        $originUrl = Get-GitOriginUrl -RepoPath $repoRoot
        if ([string]::IsNullOrWhiteSpace($originUrl) -and -not [string]::IsNullOrWhiteSpace($remoteUrlInput) -and -not $isNewRepo) {
            Write-Log "`nOrigin remote instellen..." ([System.Drawing.Color]::Cyan)
            $exitCode = Invoke-Git -GitArgs @("remote", "add", "origin", $remoteUrlInput)
            if ($exitCode -ne 0) {
                Write-Log "`nOrigin remote kon niet ingesteld worden." ([System.Drawing.Color]::Salmon)
                return
            }
            $originUrl = Get-GitOriginUrl -RepoPath $repoRoot
        }

        if (-not [string]::IsNullOrWhiteSpace($originUrl)) {
            $pushBranchInfo = Resolve-PushBranch -RepoPath $repoRoot
            $currentBranch = $pushBranchInfo.CurrentBranch
            $pushBranch = $pushBranchInfo.PushBranch

            Write-Log "`nPushen naar GitHub..." ([System.Drawing.Color]::Cyan)
            if ($currentBranch -ne $pushBranch) {
                Write-Log "Lokale branch wordt aangepast naar: $pushBranch" ([System.Drawing.Color]::Khaki)
                $exitCode = Invoke-Git -GitArgs @("branch", "-M", $pushBranch)
                if ($exitCode -ne 0) {
                    Write-Log "`nBranch kon niet worden aangepast naar $pushBranch." ([System.Drawing.Color]::Salmon)
                    return
                }
            }

            if ($forcePush) {
                $exitCode = Invoke-Git -GitArgs @("push", "--force", "-u", "origin", $pushBranch)
            } else {
                $exitCode = Invoke-Git -GitArgs @("push", "-u", "origin", $pushBranch)
            }

            if ($exitCode -ne 0) {
                if (Test-FetchFirstFailure) {
                    if (-not (Sync-WithRemoteAndRetryPush -RepoPath $repoRoot -OriginUrl $originUrl -PushBranch $pushBranch -ForcePush:$forcePush)) {
                        return
                    }
                } else {
                    Handle-PushFailure -OriginUrl $originUrl
                }
            } else {
                Write-Log "`nKlaar! Je wijzigingen staan nu op GitHub." ([System.Drawing.Color]::LightGreen)
                $txtMsg.Clear()
            }
        } else {
            Write-Log "`nGeen origin remote gevonden. Commit is lokaal aangemaakt, maar nog niet gepusht." ([System.Drawing.Color]::Khaki)
            $txtMsg.Clear()
        }
    } finally {
        Pop-Location
    }
})

# ─── Formulier tonen ───────────────────────────────────────────────────────
[void]$form.ShowDialog()
