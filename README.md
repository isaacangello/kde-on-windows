# KDE no lugar do Explorer (Cygwin/XWin)

Ferramenta GUI em PowerShell (WinForms, sem compilar nada) que troca o shell
do Windows (`explorer.exe`) pelo **KDE Plasma do Cygwin** no logon, e migra os
itens das chaves `Run` do Windows para o autostart do KDE.

## Uso

1. Execute `KdeShellSetup.bat` (ou o `.ps1` com `-Action Gui`).
2. Clique em **Verificar sistema** e confira os itens.
3. Escolha o modo e marque os itens de inicialização desejados.
4. Clique em **Aplicar modo selecionado** (eleva via UAC) e faça logoff/logon.

## Modos

| Modo | Efeito |
|---|---|
| `rooted` | XWin fullscreen rooted (`-fullscreen`): KDE cobre a tela como DE completo |
| `multiwindow` | XWin multiwindow: janelas KDE convivem com janelas Windows |
| `disabled` | Reverte: `Winlogon\Shell = explorer.exe`, restaura backups, remove autostarts gerados |

## Segurança / rollback

- Antes de aplicar, a ferramenta exporta backups `.reg` de `Winlogon` e das
  chaves `Run` (HKCU/HKLM) para `backups\`, e de `.xinitrc` quando existir.
- Em emergência (KDE não subir): `Ctrl+Shift+Esc` → Arquivo → Executar nova
  tarefa → `explorer.exe`. Depois, modo `disabled` na ferramenta desfaz tudo.
- A chave `Winlogon\Shell` (HKLM) vale para **todos os usuários** e exige admin.
- Plano completo de instalação: `docs/plano-kde-on-windows.md`.

## Ações de console (teste sem tocar no registro)

```powershell
powershell -ExecutionPolicy Bypass -File .\KdeShellSetup.ps1 -Action Check   # verifica o sistema
powershell -ExecutionPolicy Bypass -File .\KdeShellSetup.ps1 -Action DryRun  # simula: gera aqui em dryrun\
```

## O que é gerado ao aplicar

- `C:\cygwin\kde-shell.bat` — wrapper que sobe o `xinit` com as flags do modo (lê `~/.xinitrc` → `startkde`) e captura tudo em `~/.kde-shell.log`
- `C:\cygwin\home\<usuario>\.xinitrc` — `exec startkde`
- `~/.config/autostart\win-<nome>.desktop` — um por item marcado (`Exec=cygstart "<exe>" <args>`)
- `backups\*.reg`, `kde-shell-manifest.json`, `logs\kde-shell.log`

## Limitações conhecidas

- KDE no Cygwin é Plasma 5 sobre X11 (não Wayland); tray/som de notificação limitados.
- Apps Windows abertos pelo KDE (`cygstart`) não entram no gerenciador de janelas do KDE;
  no modo rooted podem ficar atrás da janela X (Alt+Tab do Windows continua funcionando).
- Windows Update pode reverter a chave `Shell`.
