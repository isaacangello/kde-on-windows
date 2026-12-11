# Plano: KDE Plasma como shell do Windows (Cygwin/XWin), substituindo o explorer.exe

Objetivo: no logon, subir o KDE (via Cygwin + XWin) no lugar do explorer.exe, mantendo o Windows por baixo. OpenCode deve continuar funcionando.

## Contexto levantado (2026-12-10)

- Cygwin em `C:\cygwin` (fora do PATH do Windows — confirmado em User e Machine PATH).
- Cygwin tem: `XWin.exe`, `startxwin`, `startkde`, `plasmashell.exe` (Plasma 5 / KF5), `kwin_x11.exe`, `cygstart.exe`, `cygpath.exe`.
- `explorer.exe` está em `C:\Windows\System32` (no Cygwin: `/cygdrive/c/Windows/System32/explorer.exe`).
- Chave `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\Shell` = `explorer.exe` (padrão).
- Shell (HKLM) vale para **todos os usuários** da máquina e exige admin. Windows Update pode reverter.
- OpenCode **não** é iniciado por Run keys nem agendador — o `serve --service` (pid 8000) é filho do app desktop. Trocar o shell não o quebra; ele sobe quando o app desktop for aberto. Ambiente novo no logon = variáveis NVIDIA_*/GOOGLE_API_KEY/GEMINI_API_KEY frescas (bom para o fix do 401).
- Apps do HKCU\Run hoje: OneDriveSetup, JetBrains Toolbox, Free Download Manager, AMD Noise Suppression, Steam, GoogleDriveFS. HKLM\Run: SecurityHealth (ícone de segurança do Windows). **O explorer processa essas chaves; sem ele, não sobem sozinhos** → migrar para o autostart do KDE.
- `Ctrl+Shift+Esc` continua abrindo o Gerenciador de Tarefas sem explorer → é a rota de recuperação (Arquivo → Executar nova tarefa → `explorer.exe`).

## Fase 0 — Verificações (read-only)

1. `winver` / versão do Windows; confirmar máquina de usuário único.
2. `cygcheck -s` e `plasmashell --version` (confirmar Plasma 5.x e XWin OK).
3. Backup ANTES de qualquer mudança:
   - `reg export "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" "C:\Users\isaac\Documents\kde_on_windows\winlogon-backup.reg"`
   - `reg export "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" ...run-hkcu-backup.reg`
   - `reg export "HKLM\Software\Microsoft\Windows\CurrentVersion\Run" ...run-hklm-backup.reg`
4. Copiar este plano para `C:\Users\isaac\Documents\kde_on_windows\`.

## Decisões (2026-12-10)

- **Formato da ferramenta:** GUI WinForms em PowerShell (sem compilador externo; .NET Framework já presente no Windows).
- **Autostart:** app lista todos os itens das Run keys com checkboxes — padrão marcado = apps de usuário (JetBrains Toolbox, FDM, Steam, Google Drive FS); sistema (AMD Noise Suppression, SecurityHealth, OneDriveSetup) desmarcado por padrão; usuário marca o que quiser (cobre "só usuário" e "item a item").
- **Modo XWin (decisão em 2026-12-10):** o app oferece **3 opções** de shell, selecionáveis na GUI e trocáveis a qualquer momento:
  1. `rooted` — XWin fullscreen rooted (`-fullscreen` / `-nodecoration`, flags exatas a confirmar na implementação), experiência "só KDE".
  2. `multiwindow` — XWin multiwindow: janelas KDE/X convivem com janelas Windows como top-levels nativas.
  3. `disabled` — não troca / reverte: `Shell=explorer.exe`, remove wrapper e autostarts criados (equivalente ao "Reverter").
  O usuário vai testar rooted vs multiwindow e ficar com o que preferir.
- **Local dos arquivos:** `C:\Users\isaac\Documents\kde_on_windows\`.

## Produto: `KdeShellSetup.ps1` + `KdeShellSetup.bat` (+ README)

**GUI WinForms (PowerShell, sem build):**
- Botão **Verificar sistema**: Win version, `C:\cygwin` existe, `XWin.exe`/`startkde`/`startxwin` presentes, `cygcheck` do XWin, status atual da chave Shell.
- Lista com checkboxes dos itens HKCU/HKLM Run (nome, comando, origem) + checkbox "modo avançado: desmarcar/marcar tudo".
- Seletor de **modo** no topo: `rooted` / `multiwindow` / `disabled` (radio buttons) + status atual (lê a chave `Winlogon\Shell` e o conteúdo do wrapper para mostrar qual modo está ativo).
- Botão **Aplicar** (auto-eleva via UAC): reg exports de backup → cria/atualiza `C:\cygwin\kde-shell.bat` conforme o modo escolhido → cria `C:\cygwin\home\isaac\.xinitrc` com `exec startkde` (backup do existente) → se modo ≠ disabled: troca `Winlogon\Shell`; se `disabled`: desfaz (restaura explorer) → gera `.desktop` em `~/.config/autostart/` só para os itens marcados (`Exec=cygstart "<exe>" <args>`, path convertido via `cygpath`) → grava `LEIAME-rollback.txt` + `aplicar.log`.
- Trocar só o modo (rooted ↔ multiwindow): regrava o wrapper e pede logoff — não cria backup de novo nem mexe nos autostarts.
- Botão **Reverter/Desativar** (= modo disabled): restaura `Shell=explorer.exe`, restaura backups `.reg`, remove só os `.desktop` criados por ela (manifesto), remove wrapper e `.xinitrc` criado → logoff sugerido.
- Avisos na interface: HKLM vale para todos os usuários; troca só vale no próximo logon; recuperação de emergência = Ctrl+Shift+Esc → Executar → `explorer.exe`.
- `KdeShellSetup.bat`: launcher `powershell -NoProfile -ExecutionPolicy Bypass -File KdeShellSetup.ps1`.
- README.md com o que foi feito e como reverter.

## Fase 1 — Teste controlado (sem mexer no registro)

1. Criar/apontar `~/.xinitrc` com `exec startkde`.
2. Testar os dois modos antes de aplicar: `startxwin -- -multiwindow` e `startxwin -- -fullscreen` (rooted) — confirmar painel KDE, Dolphin, Konsole, `cygstart explorer.exe` e estabilidade por alguns minutos em cada.
3. Confirmar flags exatas (`-fullscreen`, `-nodecoration`, `-multiwindow`) via `startxwin --help` / docs do XWin na implementação.

## Fase 2+3 — wrapper, troca do Shell e autostart: via GUI

- Wrapper `C:\cygwin\kde-shell.bat` (ASCII puro), gerado conforme o modo escolhido:
  - rooted: `C:\cygwin\bin\bash.exe --login -c "startxwin -- -fullscreen"`
  - multiwindow: `C:\cygwin\bin\bash.exe --login -c "startxwin -- -multiwindow"`
  - trocar de modo = regravar o wrapper (e manter `Shell` apontando para ele; não mexe no registro de novo).
- Modo `disabled`: desfaz tudo (ver seção Reverter).
- Trocar o `Winlogon\Shell` exige logoff/logon; a GUI avisa e oferece fazer logoff ou só informar.

Autostart: igual ao já descrito — itens marcados viram `~/.config/autostart/<slug>.desktop` com `Exec=cygstart "<exe>" <args>`; itens de sistema desmarcados por padrão.

## Fase 5 — Pós-logon

- Validar quais apps subiram; ajustar manualmente se algo faltou.
- KDE sem ícones de desktop: adicionar widget Folder View apontando para `Desktop` se desejar.
- Documentar limitações (Plasma 5/X11, som de notificação, tray).

## Fase 2 — Wrapper e troca do Shell

1. Decidir modo XWin:
   - **multiwindow** (recomendado): KDE e apps Windows convivem como janelas nativas; sem "área de trabalho X" separada.
   - **fullscreen/rooted**: experiência clássica "KDE fullscreen substitui a área de trabalho".
2. Criar wrapper `C:\cygwin\kde-shell.bat` (ASCII puro, sem parênteses em strings):
   - algo como `@echo off` + `C:\cygwin\bin\bash.exe --login -c "startxwin -- -multiwindow"` (flags exatas a confirmar contra `man startxwin`/`startxwin --help` na execução).
   - Alternativa sem wrapper: apontar Shell direto para o bash com `-c`.
3. Trocar a chave (admin):
   - `reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v Shell /t REG_SZ /d "C:\cygwin\kde-shell.bat" /f`
4. **Logoff/logon** para aplicar (não reinicia sozinho).
5. Rollback imediato se algo falhar: `Ctrl+Shift+Esc` → Arquivo → Executar nova tarefa → `explorer.exe` (temporário) → restaurar backup .reg ou `Shell=explorer.exe` → logoff.

## Fase 3 — Autostart dos apps Windows no KDE

Criar `~/.config/autostart/*.desktop` (i.e. `C:\cygwin\home\isaac\.config\autostart\`) com `Exec=/cygdrive/c/...` ou `cygstart <app>` para:

- [ ] JetBrains Toolbox (`...\jetbrains-toolbox.exe --minimize`)
- [ ] Free Download Manager (`...\fdm.exe --hidden`)
- [ ] Steam (`-silent`)
- [ ] Google Drive File Stream (`...\GoogleDriveFS.exe --startup_mode`)
- [ ] OpenCode desktop (path a localizar na execução; ou atalho manual no menu K)
- [ ] OneDriveSetup — verificar se ainda é necessário (é o setup, não o cliente; provavelmente descartável)
- [ ] AMDNoiseSuppression — NÃO migrar (componente de driver de áudio; deixar com o Windows/serviço)  
- [ ] SecurityHealth (HKLM) — deixar como está (ícone do Windows Security; opcional via cygstart)

Validar após 1º logon com KDE: o que subir sozinho, o que falta.

## Fase 4 — Ajustes finos e persistência

- Adicionar `C:\cygwin\bin` ao PATH do usuário (facilita `cygstart`, `cygpath` no Konsole/Windows): `[Environment]::SetEnvironmentVariable('Path', $atual + ';C:\cygwin\bin', 'User')` (opcional; o wrapper usa caminhos absolutos de qualquer forma).
- Área de trabalho sem ícones (explorer morto): adicionar widget "Pasta" (Folder View) no Plasma apontando para `Desktop` se quiser os ícones de volta.
- Clipboard X↔Windows: XWin tem `-clipboard` por padrão (confirmar).
- Atalhos de lançamento rápido no menu K: Explorer, Windows Terminal, etc. via `.desktop` com `Exec=cygstart ...`.
- Som de notificações X/KDE: pode não tocar (Cygwin não tem servidor de áudio por padrão) — registrar como limitação conhecida; apps Windows tocam normalmente.
- Documentar no `C:\Users\isaac\Documents\kde_on_windows\README.md`: o que foi mudado, como reverter, limitações.

## Rollback completo (qualquer momento)

1. `Ctrl+Shift+Esc` → Executar nova tarefa → `explorer.exe` (imediato).
2. `reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v Shell /t REG_SZ /d "explorer.exe" /f` (ou restaurar `winlogon-backup.reg`).
3. Logoff/logon.
4. Apagar autostarts em `~/.config/autostart/` se quiser limpar.

## Riscos conhecidos

- KDE no Cygwin = Plasma 5 sobre X11 (não Wayland); tray/notificações/som limitados.
- HKLM Shell afeta todos os usuários do PC.
- Windows Update pode sobrescrever a chave Shell.
- Se o XWin/kde falhar na inicialização, a sessão fica sem DE: recuperar via Ctrl+Shift+Esc (manter calma, não reiniciar às cegas).
- Recomendado aplicar com acesso físico à máquina (não remoto).
- KDE não herda o PATH do explorer; o Konsole herda o ambiente do Cygwin (que herda o do XWin/bash) — para apps Windows lançados do KDE, usar `cygstart` (faz a ponte correta e converte paths com `cygpath`).

## Respostas às dúvidas

- **OpenCode continua funcionando?** Sim: o CLI roda em qualquer terminal (Konsole incluso) e as variáveis de ambiente são herdadas pelo Cygwin; o app desktop sobe via `cygstart` e o serviço `serve --service` é filho dele, não do shell. Com a troca de shell, o 1º logon já nasce com as variáveis novas (fix do 401 continua valendo).
- **Trocar agora direto?** Seguro se seguir Fase 0→4 na ordem. O único ponto sem volta rápida é logoff/logon — ter o rollback na ponta da língua.
