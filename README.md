# claude-memory

Мой набор для Claude Code: плагины, навыки (skills) и программы. Всё перечислено в одном
файле — [`manifest.txt`](manifest.txt) — и ставится или удаляется одной командой
в облачной сессии, на Linux, macOS и Windows.

## Что внутри

| Файл | Зачем |
|---|---|
| `manifest.txt` | Список всего, что нужно поставить. Одна строка = один пункт |
| `setup.sh` | Установка и удаление на Linux, macOS и в облаке Claude Code |
| `setup.ps1` | То же для Windows (PowerShell) |
| `skills/` | Мои собственные навыки (например, `audio-video-vision`) |

## Быстрый старт

### Облако (claude.ai/code)
Ничего делать не нужно: setup script окружения сам скачивает этот репозиторий
и запускает `setup.sh install` при старте каждой новой сессии.

### Linux / macOS
```bash
git clone https://github.com/asadbekkendir-beep/claude-memory.git ~/claude-memory
```
```bash
~/claude-memory/setup.sh install
```

### Windows (PowerShell)
```powershell
git clone https://github.com/asadbekkendir-beep/claude-memory.git $HOME\claude-memory
```
```powershell
powershell -ExecutionPolicy Bypass -File $HOME\claude-memory\setup.ps1 install
```
Нужны git, Claude Code и Python. ffmpeg и uv скрипт поставит сам через winget.

После установки перезапустите Claude Code.

## Команды

| Что сделать | Linux / macOS / облако | Windows |
|---|---|---|
| Поставить всё | `./setup.sh install` | `.\setup.ps1 install` |
| Поставить один пункт | `./setup.sh install graphifyy` | `.\setup.ps1 install graphifyy` |
| Удалить пункт | `./setup.sh uninstall graphifyy` | `.\setup.ps1 uninstall graphifyy` |
| Что стоит, а что нет | `./setup.sh list` | `.\setup.ps1 list` |

Имя — вторая колонка в `manifest.txt`. Можно писать коротко: `composio` затронет и
маркетплейс `composio`, и плагин `composio@composio`; `claude-mem` найдёт `claude-mem@thedotmack`.

Повторный `install` безопасен: уже установленное пропускается или обновляется.

## Как добавить или убрать что-то навсегда

1. Откройте `manifest.txt` и допишите строку (или удалите / закомментируйте `#`).
2. Запустите `install ИМЯ` (или `uninstall ИМЯ`) у себя.
3. Сохраните изменения в GitHub (`git commit` + `git push`) — или просто попросите
   Claude: «добавь в мой claude-memory такой-то плагин». Тогда в новых облачных
   сессиях и на других компьютерах будет то же самое.

Типы строк описаны в начале `manifest.txt`:
`marketplace`, `plugin`, `mcp`, `skills`, `skill`, `local-skill`, `uvtool`, `pip`, `ffmpeg`, `app`, `desktop` (программа с окном из релизов GitHub, ставится только на Windows).

## Свой навык

Положите папку с `SKILL.md` в `skills/` и добавьте строку:
```
local-skill  my-skill  skills/my-skill
```

## Что не хранится здесь

**Ключи, токены и пароли сюда не класть** — репозиторий публичный.
Ключи для Firecrawl, Perplexity, PostHog, Composio добавляются отдельно: в облаке —
через настройки окружения (Network secrets), на компьютере — входом в сервис.
