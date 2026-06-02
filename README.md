# Git Quick Push GUI

Losse PowerShell-tool om een bestaande of nieuwe git-repository via een eenvoudige GUI naar GitHub te committen en pushen.

## Inhoud
- `git_quickpush_gui.ps1`: de hoofdtool
- `Start_GitQuickPush.bat`: start de GUI met een dubbelklik
- `git_quickpush_gui.settings.json`: wordt automatisch aangemaakt na eerste gebruik

## Gebruik
1. Open `Start_GitQuickPush.bat` of run `git_quickpush_gui.ps1` in PowerShell.
2. Kies je projectmap.
3. Vul een commit message in.
4. Laat de GitHub URL leeg als je gebruikersnaam ingevuld is en de tool de URL automatisch mag opbouwen.
5. Klik op `Commit && Push naar GitHub`.

## Gedrag
- Werkt voor bestaande repositories en nieuwe projecten zonder `.git`.
- Maakt indien nodig een standaard `.gitignore` aan voor Python-projecten.
- Probeert branch-verschillen zoals `main` en `master` automatisch op te lossen.
- Vangt een ontbrekende GitHub-repository op en helpt met de aanmaakflow.
- Houdt de GUI responsief tijdens git-acties.

## Vereisten
- Git moet geïnstalleerd zijn en in `PATH` staan.
- Optioneel: GitHub CLI (`gh`) voor automatische repo-aanmaak/login.
- Windows PowerShell of PowerShell 7.
