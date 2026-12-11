#Requires -Version 5.1
<#
.SYNOPSIS
  KdeShellSetup - instala o KDE (Cygwin/XWin) como shell do Windows no lugar do explorer.exe,
  migrando itens das chaves Run para o autostart do KDE (.desktop).
.DESCRIPTION
  Modos de shell: rooted (fullscreen), multiwindow, disabled (reverte p/ explorer.exe).
  Acao padrao: Gui (WinForms). Outras acoes de console: Check (verificacao),
  DryRun (simula tudo sem tocar no registro).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\KdeShellSetup.ps1 -Action Check
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\KdeShellSetup.ps1 -Action DryRun
.NOTES
  Aplicar uma troca de shell exige administrador (eleva por UAC) e so vale no proximo logon.
  Recuperacao de emergencia: Ctrl+Shift+Esc -> Arquivo -> Executar nova tarefa -> explorer.exe
#>
[CmdletBinding()]
param(
    [ValidateSet('Gui','Check','DryRun','ApplyTest')][string]$Action = 'Gui',
    [ValidateSet('disabled','rooted','multiwindow')][string]$TestMode = 'disabled'
)

$ErrorActionPreference = 'Stop'
$AppDir   = $PSScriptRoot
if (-not $AppDir) { $AppDir = (Get-Location).Path }
$CygwinDir  = 'C:\cygwin'
$ShellKey   = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$WrapperBat = 'C:\cygwin\kde-shell.bat'
$ManifestFile = Join-Path $AppDir 'kde-shell-manifest.json'
$BackupDir  = Join-Path $AppDir 'backups'
$LogDir     = Join-Path $AppDir 'logs'
$LogFile    = Join-Path $LogDir 'kde-shell.log'
$SystemDeny = @('AMDNoiseSuppression','SecurityHealth','OneDriveSetup')

# ---------- logging (console; a GUI re-define esta funcao) ----------
function Write-Log([string]$Msg) { Write-Host $Msg }

function Ensure-Dirs {
    foreach ($d in @($BackupDir,$LogDir)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-CygwinHome {
    # home\<USERNAME> existente (caso normal)
    $u = Join-Path $CygwinDir ("home\" + $env:USERNAME)
    if (Test-Path $u) { return $u }
    # primeira pasta existente em home\ (ex.: elevou com outra conta admin)
    $cand = Get-ChildItem (Join-Path $CygwinDir 'home') -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cand) { return $cand.FullPath }
    # nao existe nada: devolve home\<USERNAME> (Apply-Mode cria o diretorio)
    return $u
}

function Ensure-ParentDir([string]$File) {
    $d = Split-Path -Parent $File
    if ($d -and -not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

function Get-SystemChecks {
    $checks = @()
    $checks += [pscustomobject]@{ Name='C:\cygwin existe'; Ok=(Test-Path $CygwinDir) }
    foreach ($f in @('bin\XWin.exe','bin\xinit.exe','bin\startxwin','bin\startkde','bin\kdeinit5.exe','bin\ksmserver.exe','bin\dbus-launch.exe','bin\cygstart.exe','bin\cygpath.exe','bin\plasmashell.exe','bin\bash.exe')) {
        $checks += [pscustomobject]@{ Name=("C:\cygwin\" + $f); Ok=(Test-Path (Join-Path $CygwinDir $f)) }
    }
    $shell = ''
    try { $shell = (Get-ItemProperty $ShellKey -ErrorAction Stop).Shell } catch { $shell = '<erro ao ler>' }
    $checks += [pscustomobject]@{ Name=("Winlogon\Shell atual = " + $shell); Ok=($shell -ne '') }
    $checks += [pscustomobject]@{ Name='Executando como administrador'; Ok=(Test-Admin) }
    $hdir = Get-CygwinHome
    $checks += [pscustomobject]@{ Name=("Home Cygwin (" + $hdir + ") existe"); Ok=(Test-Path $hdir) }
    $prof = Test-Path (Join-Path $CygwinDir 'etc\profile')
    $checks += [pscustomobject]@{ Name=('etc\profile presente (ausente = wrapper define PATH)'); Ok=$prof }
    return $checks
}

function Get-CurrentMode {
    $shell = ''
    try { $shell = (Get-ItemProperty $ShellKey -ErrorAction Stop).Shell } catch { return 'disabled' }
    if ($shell -match 'explorer') { return 'disabled' }
    if (Test-Path $WrapperBat) {
        $c = Get-Content -Raw -LiteralPath $WrapperBat
        if ($c -match '-multiwindow') { return 'multiwindow' }
        if ($c -match '-fullscreen')   { return 'rooted' }
    }
    return 'custom'
}

function Get-RunItems {
    $items = @()
    $hives = @(
        @{ Hive='HKCU'; Path='HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' },
        @{ Hive='HKLM'; Path='HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' }
    )
    foreach ($h in $hives) {
        if (-not (Test-Path $h.Path)) { continue }
        $props = Get-ItemProperty $h.Path
        foreach ($name in $props.PSObject.Properties.Name) {
            if ($name -like 'PS*') { continue }
            $cmd = [string]$props.$name
            $items += [pscustomobject]@{
                Hive = $h.Hive; Name = $name; Command = $cmd
                DefaultChecked = ($h.Hive -eq 'HKCU' -and $SystemDeny -notcontains $name)
            }
        }
    }
    return $items
}

function Split-CommandLine([string]$Cmd) {
    $exe = ''; $args = ''
    if ($Cmd -match '^\s*"([^"]+)"\s*(.*)$') { $exe = $Matches[1]; $args = $Matches[2].Trim() }
    elseif ($Cmd -match '^(.*\.exe)(\s+.*)?$') { $exe = $Matches[1].Trim(); if ($Matches[2]) { $args = $Matches[2].Trim() } }
    else { $parts = $Cmd.Trim() -split '\s+', 2; $exe = $parts[0]; if ($parts.Count -gt 1) { $args = $parts[1] } }
    return @{ Exe=$exe; Args=$args }
}

function Get-Slug([string]$Name) {
    $s = ($Name -replace '[^A-Za-z0-9]+','-').Trim('-').ToLower()
    if (-not $s) { $s = 'app' }
    return ('win-' + $s)
}

function New-AutostartContent($Item) {
    $sp = Split-CommandLine $Item.Command
    $exec = 'cygstart "' + $sp.Exe + '"'
    if ($sp.Args) { $exec += ' ' + $sp.Args }
    $lines = @(
        '[Desktop Entry]',
        'Type=Application',
        ('Name=' + $Item.Name),
        ('Exec=' + $exec),
        'Comment=Item migrado da chave Run (' + $Item.Hive + ') por KdeShellSetup',
        'Terminal=false',
        'X-KDE-autostart-phase=1'
    )
    return (($lines -join "`n") + "`n")
}

function Get-WrapperContent([string]$Mode) {
    $xargs = '-fullscreen'
    if ($Mode -eq 'multiwindow') { $xargs = '-multiwindow' }
    $cmd = "export PATH=/usr/local/bin:/usr/bin:/bin:/cygdrive/c/WINDOWS/system32; echo '=== kde-shell inicio ===' >> ~/.kde-shell.log; exec xinit -- " + $xargs + " >> ~/.kde-shell.log 2>&1"
    $lines = @(
        '@echo off',
        'rem kde-shell.bat - gerado por KdeShellSetup; nao editar a mao (xinit le ~/.xinitrc)',
        ('"' + $CygwinDir + '\bin\bash.exe" --login -c "' + $cmd + '"')
    )
    return (($lines -join "`r`n") + "`r`n")
}

function Get-XinitrcContent { return "#!/bin/sh`nexec startkde`n" }

function Backup-Registry {
    Ensure-Dirs
    if (-not (Test-Path $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $jobs = @(
        @{ Key='HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'; File=("winlogon-" + $ts + ".reg") },
        @{ Key='HKCU\Software\Microsoft\Windows\CurrentVersion\Run';        File=("run-hkcu-" + $ts + ".reg") },
        @{ Key='HKLM\Software\Microsoft\Windows\CurrentVersion\Run';        File=("run-hklm-" + $ts + ".reg") }
    )
    $made = @()
    foreach ($j in $jobs) {
        $path = Join-Path $BackupDir $j.File
        & reg.exe export $j.Key $path /y | Out-Null
        if (Test-Path $path) { $made += $path; Write-Log ("[backup] " + $path) }
        else { Write-Log ("[ERRO backup] " + $j.Key) }
    }
    return $made
}

function Write-AutostartFiles($SelectedItems, [string]$AutostartDir) {
    if (-not (Test-Path $AutostartDir)) { New-Item -ItemType Directory -Path $AutostartDir -Force | Out-Null }
    $written = @()
    foreach ($it in $SelectedItems) {
        $file = Join-Path $AutostartDir ((Get-Slug $it.Name) + '.desktop')
        [IO.File]::WriteAllText($file, (New-AutostartContent $it), [Text.Encoding]::UTF8)
        $written += $file
        Write-Log ("[autostart] " + $file)
    }
    return $written
}

function Apply-Mode([string]$Mode, $SelectedItems) {
    Ensure-Dirs
    if (-not (Test-Admin)) { throw 'Aplicar exige administrador.' }
    Write-Log ('[passo] Apply-Mode modo=' + $Mode + ' itens=' + @($SelectedItems).Count)
    $backups = Backup-Registry
    Write-Log '[passo] backups ok'
    $cygHome = Get-CygwinHome
    Write-Log ('[passo] home=' + $cygHome)
    $xinitrc = Join-Path $cygHome '.xinitrc'
    $xinitrcBak = $null
    $autostartDir = Join-Path (Join-Path $cygHome '.config') 'autostart'

    if ($Mode -eq 'disabled') {
        Write-Log '[passo] definindo Shell=explorer.exe'
        Set-ItemProperty -Path $ShellKey -Name 'Shell' -Value 'explorer.exe'
        Write-Log '[shell] Winlogon\Shell = explorer.exe (backups .reg ficam em backups\ p/ restauracao manual)'
        if (Test-Path $ManifestFile) {
            $man = Get-Content -Raw -LiteralPath $ManifestFile | ConvertFrom-Json
            foreach ($f in @($man.autostartFiles)) { if (Test-Path $f) { Remove-Item $f -Force; Write-Log ("[removido] " + $f) } }
            if ($man.xinitrcBackup -and (Test-Path $man.xinitrcBackup)) { Ensure-ParentDir $xinitrc; Copy-Item $man.xinitrcBackup $xinitrc -Force; Write-Log '[xinitrc] restaurado do backup' }
        }
        if (Test-Path $WrapperBat) { Remove-Item $WrapperBat -Force; Write-Log ("[removido] " + $WrapperBat) }
        if (Test-Path $ManifestFile) { Remove-Item $ManifestFile -Force }
        Write-Log '[ok] Modo desativado: explorer.exe restaurado. Faca logoff/logon.'
        return
    }

    Write-Log ('[passo] xinitrc existe em ' + $xinitrc + ': ' + (Test-Path $xinitrc))
    if (Test-Path $xinitrc) {
        $xinitrcBak = $xinitrc + '.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
        Copy-Item $xinitrc $xinitrcBak -Force
        Write-Log ("[xinitrc backup] " + $xinitrcBak)
    }
    Ensure-ParentDir $xinitrc
    [IO.File]::WriteAllText($xinitrc, (Get-XinitrcContent), (New-Object Text.ASCIIEncoding))
    Write-Log ("[xinitrc] " + $xinitrc)

    if (Test-Path $WrapperBat) { Copy-Item $WrapperBat ($WrapperBat + '.bak') -Force }
    Write-Log '[passo] escrevendo wrapper'
    [IO.File]::WriteAllText($WrapperBat, (Get-WrapperContent $Mode), (New-Object Text.ASCIIEncoding))
    Write-Log ("[wrapper] " + $WrapperBat + " (modo " + $Mode + ")")

    $written = Write-AutostartFiles $SelectedItems $autostartDir

    Write-Log '[passo] definindo Winlogon Shell'
    Set-ItemProperty -Path $ShellKey -Name 'Shell' -Value $WrapperBat
    Write-Log ("[shell] Winlogon\Shell = " + $WrapperBat)

    $man = [pscustomobject]@{
        mode = $Mode; appliedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        backups = $backups; autostartFiles = $written; xinitrcBackup = $xinitrcBak
        wrapper = $WrapperBat
    }
    $man | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ManifestFile -Encoding UTF8
    Write-Log ("[manifest] " + $ManifestFile)
    Write-Log '[ok] Aplicado. Faca logoff/logon para o KDE assumir.'
}

# ---------- Acoes de console ----------
if ($Action -eq 'Check') {
    Write-Log '== KdeShellSetup - verificacao =='
    foreach ($c in (Get-SystemChecks)) {
        $mark = if ($c.Ok) { 'OK  ' } else { 'FALHA' }
        Write-Log ("[{0}] {1}" -f $mark, $c.Name)
    }
    Write-Log ("Modo atual do shell: " + (Get-CurrentMode))
    Write-Log '== Itens Run encontrados =='
    foreach ($it in (Get-RunItems)) {
        $def = if ($it.DefaultChecked) { '[padrao: marcado]' } else { '[padrao: desmarcado]' }
        Write-Log ("{0} - {1} {2} :: {3}" -f $it.Hive, $it.Name, $def, $it.Command)
    }
    exit 0
}

if ($Action -eq 'DryRun') {
    Write-Log '== KdeShellSetup - DryRun (nada e alterado) =='
    $dry = Join-Path $AppDir 'dryrun'
    if (-not (Test-Path $dry)) { New-Item -ItemType Directory -Path $dry -Force | Out-Null }
    $autoDir = Join-Path $dry 'autostart'
    $selected = @((Get-RunItems) | Where-Object DefaultChecked)
    Write-Log ("Itens marcados por padrao: " + $selected.Count)
    $written = Write-AutostartFiles $selected $autoDir
    foreach ($m in @('rooted','multiwindow')) {
        $f = Join-Path $dry ("kde-shell-" + $m + ".bat")
        [IO.File]::WriteAllText($f, (Get-WrapperContent $m), (New-Object Text.ASCIIEncoding))
        Write-Log ("[wrapper exemplo] " + $f)
    }
    [IO.File]::WriteAllText((Join-Path $dry '.xinitrc'), (Get-XinitrcContent), (New-Object Text.ASCIIEncoding))
    Write-Log '[xinitrc exemplo] gravado em dryrun'
    Write-Log ("Shell atual (nao alterado): " + (Get-ItemProperty $ShellKey).Shell)
    Write-Log ("Arquivos de autostart gerados: " + $written.Count + " em " + $autoDir)
    exit 0
}

if ($Action -eq 'ApplyTest') {
    Write-Log ('== KdeShellSetup - ApplyTest modo=' + $TestMode + ' (console) ==')
    $sel = @((Get-RunItems) | Where-Object DefaultChecked)
    Apply-Mode $TestMode $sel
    Write-Log ("Shell final: " + (Get-ItemProperty $ShellKey).Shell)
    exit 0
}

# ---------- GUI (WinForms) ----------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'KDE no lugar do Explorer - Setup'
$form.Size = New-Object System.Drawing.Size(720, 680)
$form.StartPosition = 'CenterScreen'

function Add-LogLine([string]$Msg) {
    $ts = (Get-Date -Format 'HH:mm:ss')
    $line = ("[{0}] {1}" -f $ts, $Msg)
    $txtLog.AppendText($line + "`r`n")
    try { Ensure-Dirs; Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
}
# a GUI usa Add-LogLine como Write-Log
Set-Item function:Write-Log -Value ${function:Add-LogLine}

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Substituir o explorer.exe pelo KDE (Cygwin/XWin) como shell do Windows'
$lblTitle.Location = New-Object System.Drawing.Point(12, 10)
$lblTitle.Size = New-Object System.Drawing.Size(680, 20)
$form.Controls.Add($lblTitle)

$grpMode = New-Object System.Windows.Forms.GroupBox
$grpMode.Text = 'Modo do shell'
$grpMode.Location = New-Object System.Drawing.Point(12, 38)
$grpMode.Size = New-Object System.Drawing.Size(680, 84)
$form.Controls.Add($grpMode)

$rbRooted = New-Object System.Windows.Forms.RadioButton
$rbRooted.Text = 'Rooted (KDE fullscreen, substitui a area de trabalho)'
$rbRooted.Location = New-Object System.Drawing.Point(16, 22)
$rbRooted.Size = New-Object System.Drawing.Size(600, 20)
$grpMode.Controls.Add($rbRooted)

$rbMulti = New-Object System.Windows.Forms.RadioButton
$rbMulti.Text = 'Multiwindow (janelas KDE convivem com janelas Windows)'
$rbMulti.Location = New-Object System.Drawing.Point(16, 44)
$rbMulti.Size = New-Object System.Drawing.Size(600, 20)
$grpMode.Controls.Add($rbMulti)

$rbDisabled = New-Object System.Windows.Forms.RadioButton
$rbDisabled.Text = 'Desativado (volta para o explorer.exe padrao)'
$rbDisabled.Location = New-Object System.Drawing.Point(16, 66)
$rbDisabled.Size = New-Object System.Drawing.Size(600, 20)
$grpMode.Controls.Add($rbDisabled)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(12, 128)
$lblStatus.Size = New-Object System.Drawing.Size(680, 20)
$form.Controls.Add($lblStatus)

$btnCheck = New-Object System.Windows.Forms.Button
$btnCheck.Text = 'Verificar sistema'
$btnCheck.Location = New-Object System.Drawing.Point(12, 152)
$btnCheck.Size = New-Object System.Drawing.Size(160, 28)
$form.Controls.Add($btnCheck)

$grpRun = New-Object System.Windows.Forms.GroupBox
$grpRun.Text = 'Inicializacao: itens das chaves Run a migrar para o autostart do KDE'
$grpRun.Location = New-Object System.Drawing.Point(12, 190)
$grpRun.Size = New-Object System.Drawing.Size(680, 190)
$form.Controls.Add($grpRun)

$clbRun = New-Object System.Windows.Forms.CheckedListBox
$clbRun.Location = New-Object System.Drawing.Point(12, 22)
$clbRun.Size = New-Object System.Drawing.Size(656, 150)
$clbRun.CheckOnClick = $true
$grpRun.Controls.Add($clbRun)

$btnAll = New-Object System.Windows.Forms.Button
$btnAll.Text = 'Marcar todos'
$btnAll.Location = New-Object System.Drawing.Point(12, 384)
$btnAll.Size = New-Object System.Drawing.Size(130, 26)
$form.Controls.Add($btnAll)

$btnNone = New-Object System.Windows.Forms.Button
$btnNone.Text = 'Desmarcar todos'
$btnNone.Location = New-Object System.Drawing.Point(150, 384)
$btnNone.Size = New-Object System.Drawing.Size(150, 26)
$form.Controls.Add($btnNone)

$btnApply = New-Object System.Windows.Forms.Button
$btnApply.Text = 'Aplicar modo selecionado'
$btnApply.Location = New-Object System.Drawing.Point(312, 384)
$btnApply.Size = New-Object System.Drawing.Size(190, 26)
$form.Controls.Add($btnApply)

$btnExit = New-Object System.Windows.Forms.Button
$btnExit.Text = 'Sair'
$btnExit.Location = New-Object System.Drawing.Point(600, 384)
$btnExit.Size = New-Object System.Drawing.Size(92, 26)
$form.Controls.Add($btnExit)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Location = New-Object System.Drawing.Point(12, 420)
$txtLog.Size = New-Object System.Drawing.Size(680, 210)
$form.Controls.Add($txtLog)

$script:RunItems = @()
function Refresh-RunList {
    $script:RunItems = @((Get-RunItems))
    $clbRun.Items.Clear()
    for ($i = 0; $i -lt $script:RunItems.Count; $i++) {
        $it = $script:RunItems[$i]
        [void]$clbRun.Items.Add(("{0} - {1} :: {2}" -f $it.Hive, $it.Name, $it.Command))
        $clbRun.SetItemChecked($i, [bool]$it.DefaultChecked)
    }
}

function Refresh-Status {
    $m = Get-CurrentMode
    $rbRooted.Checked = ($m -eq 'rooted')
    $rbMulti.Checked = ($m -eq 'multiwindow')
    $rbDisabled.Checked = ($m -eq 'disabled')
    $lblStatus.Text = 'Modo atual: ' + $m + '   |   Shell: ' + (Get-ItemProperty $ShellKey -ErrorAction SilentlyContinue).Shell
}

$btnCheck.Add_Click({
    Add-LogLine '== verificacao =='
    foreach ($c in (Get-SystemChecks)) {
        $mark = if ($c.Ok) { 'OK  ' } else { 'FALHA' }
        Add-LogLine ("[{0}] {1}" -f $mark, $c.Name)
    }
})

$btnAll.Add_Click({ for ($i=0; $i -lt $clbRun.Items.Count; $i++) { $clbRun.SetItemChecked($i, $true) } })
$btnNone.Add_Click({ for ($i=0; $i -lt $clbRun.Items.Count; $i++) { $clbRun.SetItemChecked($i, $false) } })
$btnExit.Add_Click({ $form.Close() })

$btnApply.Add_Click({
    if (-not (Test-Admin)) {
        $r = [System.Windows.Forms.MessageBox]::Show($form, 'Aplicar exige administrador. Elevar agora (UAC)?', 'KDE Shell Setup', 'YesNo', 'Question')
        if ($r -eq 'Yes') {
            Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $PSCommandPath + '"'),'-Action','Gui')
        }
        return
    }
    $mode = 'disabled'
    if ($rbRooted.Checked) { $mode = 'rooted' } elseif ($rbMulti.Checked) { $mode = 'multiwindow' }
    $sel = @()
    for ($i = 0; $i -lt $clbRun.Items.Count; $i++) { if ($clbRun.GetItemChecked($i)) { $sel += $script:RunItems[$i] } }
    $msg = "Modo: " + $mode + "`r`nItens de autostart: " + $sel.Count + "`r`n`r`nA troca do Shell so vale no proximo logon.`r`nEmergencia: Ctrl+Shift+Esc -> Executar -> explorer.exe`r`n`r`nConfirmar aplicacao?"
    $r = [System.Windows.Forms.MessageBox]::Show($form, $msg, 'Confirmar', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    try {
        Apply-Mode $mode $sel
        Add-LogLine '[ok] concluido.'
        Refresh-Status
        $r2 = [System.Windows.Forms.MessageBox]::Show($form, 'Aplicado. Fazer logoff agora para o novo shell assumir?', 'KDE Shell Setup', 'YesNo', 'Question')
        if ($r2 -eq 'Yes') { shutdown.exe /l }
    } catch {
        Add-LogLine ('[ERRO] ' + $_.Exception.Message)
        $form.TopMost = $true
        [System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, 'Erro', 'OK', 'Error') | Out-Null
        $form.TopMost = $false
    }
})

Refresh-RunList
Refresh-Status
Add-LogLine 'Pronto. Use "Verificar sistema", escolha o modo e clique em Aplicar.'
[void]$form.ShowDialog()
