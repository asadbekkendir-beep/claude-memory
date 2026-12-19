#!/usr/bin/env bash
# Ставит и удаляет плагины, навыки и программы для Claude Code по списку manifest.txt.
#
#   ./setup.sh install              – поставить всё из manifest.txt
#   ./setup.sh install NAME...      – поставить только эти пункты
#   ./setup.sh uninstall NAME...    – удалить эти пункты
#   ./setup.sh list                 – показать список и что уже стоит
#
# Работает на Linux и macOS (и в облачных сессиях Claude Code). Для Windows — setup.ps1.
# Ошибка в одном пункте не останавливает остальные; в конце печатается итог.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="${MANIFEST:-$REPO_DIR/manifest.txt}"
SKILLS_DIR="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
STATE_DIR="$HOME/.claude/claude-setup"     # какие папки навыков поставил каждый пункт
CACHE_DIR="${TMPDIR:-/tmp}/claude-setup-src"
OK=(); FAILED=(); SKIPPED=(); ELSEWHERE=()

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
have() { command -v "$1" >/dev/null 2>&1; }

# Читает manifest: печатает "TYPE<TAB>NAME<TAB>SOURCE<TAB>POST" для каждой строки.
entries() {
  sed -e 's/#.*//' "$MANIFEST" | while read -r type name source post; do
    [ -n "${type:-}" ] || continue
    printf '%s\t%s\t%s\t%s\n' "$type" "$name" "${source:--}" "${post:-}"
  done
}

# Скачивает (или обновляет) репозиторий GitHub в кэш, печатает путь.
fetch_repo() {
  local repo="$1" dir="$CACHE_DIR/${1//\//_}"
  mkdir -p "$CACHE_DIR"
  if [ -d "$dir/.git" ]; then
    git -C "$dir" pull -q --ff-only >/dev/null 2>&1 || true
  else
    git clone -q --depth 1 "https://github.com/$repo.git" "$dir" || return 1
  fi
  echo "$dir"
}

# Копирует папку навыка в SKILLS_DIR (заменяя старую версию) и записывает её в state.
put_skill() {
  local src="$1" owner="$2" n
  n="$(basename "$src")"
  [ -f "$src/SKILL.md" ] || return 0
  rm -rf "${SKILLS_DIR:?}/$n"
  cp -r "$src" "$SKILLS_DIR/$n"
  echo "$n" >> "$STATE_DIR/$owner.list"
}

ensure_uv() {
  have uv && return 0
  warn "uv не найден — ставлю через pip"
  python3 -m pip install --user -q uv && export PATH="$HOME/.local/bin:$PATH" && have uv
}

pip_user() {
  # --break-system-packages нужен на новых Debian/Ubuntu/macOS-Homebrew, где pip --user запрещён
  python3 -m pip install --user -q "$@" 2>/dev/null \
    || python3 -m pip install --user -q --break-system-packages "$@"
}

install_one() {
  local type="$1" name="$2" source="$3" post="$4"
  if [ "$type" = desktop ]; then   # программы с окном ставятся только на Windows (setup.ps1)
    warn "$name: программа для Windows. На Mac/Linux скачайте её: https://github.com/${source%%:*}/releases/latest"
    return 2
  fi
  mkdir -p "$SKILLS_DIR" "$STATE_DIR"
  case "$type" in
    marketplace) claude plugin marketplace add "$source" >/dev/null 2>&1 \
                   || claude plugin marketplace list 2>/dev/null | grep -q "> $name\$" ;;
    plugin)      local out; out="$(claude plugin install "$name" 2>&1)"
                 if echo "$out" | grep -qi 'already'; then
                   claude plugin update "$name" >/dev/null 2>&1 || true   # уже стоит — обновляем
                 else echo "$out" | grep -qi 'success'; fi ;;
    mcp)         claude mcp get "$name" >/dev/null 2>&1 \
                   || claude mcp add -s user --transport http "$name" "$source" >/dev/null ;;
    skills)      local dir; dir="$(fetch_repo "$source")" || return 1
                 : > "$STATE_DIR/$name.list"
                 for d in "$dir"/skills/*/; do put_skill "${d%/}" "$name"; done
                 [ -s "$STATE_DIR/$name.list" ] ;;
    skill)       local repo="${source%%:*}" path="${source#*:}" dir
                 dir="$CACHE_DIR/${repo//\//_}"
                 if [ ! -d "$dir/.git" ]; then
                   mkdir -p "$CACHE_DIR"
                   git clone -q --depth 1 --filter=blob:none --sparse "https://github.com/$repo.git" "$dir" || return 1
                 fi
                 git -C "$dir" sparse-checkout add "$path" >/dev/null 2>&1 || return 1
                 : > "$STATE_DIR/$name.list"
                 put_skill "$dir/$path" "$name"
                 [ -s "$STATE_DIR/$name.list" ] ;;
    local-skill) : > "$STATE_DIR/$name.list"
                 put_skill "$REPO_DIR/$source" "$name"
                 [ -s "$STATE_DIR/$name.list" ] ;;
    uvtool)      ensure_uv || return 1
                 if [ "$source" = "-" ]; then uv tool install -q "$name" >/dev/null 2>&1 || uv tool list | grep -q "^$name "
                 else uv tool install -q "$name" --from "$source" >/dev/null 2>&1 || uv tool list | grep -q "^$name "; fi ;;
    pip)         pip_user "$([ "$source" = "-" ] && echo "$name" || echo "$source")" ;;
    ffmpeg)      if have brew && [ "$(uname)" = Darwin ]; then brew install ffmpeg >/dev/null
                 else
                   pip_user "imageio-ffmpeg==0.8.2" || return 1
                   mkdir -p "$HOME/.local/bin"
                   ln -sf "$(python3 -c 'import imageio_ffmpeg;print(imageio_ffmpeg.get_ffmpeg_exe())')" "$HOME/.local/bin/ffmpeg"
                 fi ;;
    app)         if [ -d "$HOME/$name/.git" ]; then post=""   # уже стоит — не пересобираем
                 else git clone -q --depth 1 "https://github.com/$source.git" "$HOME/$name" || return 1; fi ;;
    *)           warn "неизвестный тип '$type' у '$name'"; return 1 ;;
  esac || return 1
  if [ -n "$post" ]; then
    if [ "$type" = app ]; then (cd "$HOME/$name" && bash -c "$post") >/dev/null 2>&1
    else bash -c "$post" >/dev/null 2>&1; fi
  fi
}

uninstall_one() {
  local type="$1" name="$2" source="$3"
  [ "$type" = desktop ] && return 2
  is_installed "$type" "$name" || return 0   # уже не стоит — удалять нечего
  case "$type" in
    marketplace) claude plugin marketplace remove "$name" >/dev/null 2>&1 ;;
    plugin)      claude plugin uninstall "$name" >/dev/null 2>&1 ;;
    mcp)         claude mcp remove -s user "$name" >/dev/null 2>&1 ;;
    skills|skill|local-skill)
                 local list="$STATE_DIR/$name.list"
                 if [ -f "$list" ]; then
                   while read -r d; do [ -n "$d" ] && rm -rf "${SKILLS_DIR:?}/$d"; done < "$list"
                   rm -f "$list"
                 else
                   rm -rf "${SKILLS_DIR:?}/$name"
                 fi ;;
    uvtool)      uv tool uninstall "$name" >/dev/null 2>&1 ;;
    pip)         python3 -m pip uninstall -y -q "$name" 2>/dev/null \
                   || python3 -m pip uninstall -y -q --break-system-packages "$name" ;;
    ffmpeg)      rm -f "$HOME/.local/bin/ffmpeg" ;;
    app)         rm -rf "${HOME:?}/$name" ;;
    *)           return 1 ;;
  esac
}

is_installed() {
  local type="$1" name="$2"
  case "$type" in
    marketplace) claude plugin marketplace list 2>/dev/null | grep -q "> $name\$" ;;
    plugin)      claude plugin list 2>/dev/null | grep -q "> $name\$" ;;
    mcp)         claude mcp get "$name" >/dev/null 2>&1 ;;
    skills|skill|local-skill) [ -s "$STATE_DIR/$name.list" ] || [ -d "$SKILLS_DIR/$name" ] ;;
    uvtool)      have uv && uv tool list 2>/dev/null | grep -q "^$name " ;;
    pip)         python3 -m pip show -q "$name" >/dev/null 2>&1 ;;
    ffmpeg)      have ffmpeg ;;
    app)         [ -d "$HOME/$name" ] ;;
    *)           return 1 ;;   # desktop и прочее здесь не ставится
  esac
}

# Находит строки manifest по имени: точное совпадение, плагин без @маркетплейса
# и плагины этого маркетплейса (composio → маркетплейс composio + плагин composio@composio).
find_entries() {
  entries | awk -F'\t' -v n="$1" '$2==n || index($2, n "@")==1 || ($1=="plugin" && substr($2, index($2,"@")+1)==n)'
}

summary() {
  echo
  [ ${#OK[@]} -gt 0 ]      && say "готово (${#OK[@]}): ${OK[*]}"
  [ ${#SKIPPED[@]} -gt 0 ] && warn "нет в manifest.txt: ${SKIPPED[*]}"
  [ ${#ELSEWHERE[@]} -gt 0 ] && warn "только для Windows, здесь пропущено: ${ELSEWHERE[*]}"
  [ ${#FAILED[@]} -gt 0 ]  && warn "не получилось (${#FAILED[@]}): ${FAILED[*]}"
  echo "Перезапустите Claude Code, чтобы новые плагины и навыки появились."
}

run_on() {   # run_on install|uninstall NAME...
  local action="$1"; shift
  local lines=()
  if [ $# -eq 0 ]; then
    while IFS= read -r l; do lines+=("$l"); done < <(entries)   # без mapfile: bash 3.2 на macOS
  else
    for n in "$@"; do
      local found=0
      while IFS= read -r e; do
        [ -n "$e" ] || continue
        case " ${lines[*]} " in *"$e"*) ;; *) lines+=("$e") ;; esac   # без повторов
        found=1
      done < <(find_entries "$n")
      [ $found -eq 1 ] || SKIPPED+=("$n")
    done
  fi
  # удаление — в обратном порядке (сначала плагины, потом их маркетплейсы)
  if [ "$action" = uninstall ]; then
    local rev=(); for ((i=${#lines[@]}-1; i>=0; i--)); do rev+=("${lines[i]}"); done; lines=("${rev[@]}")
  fi
  for line in "${lines[@]}"; do
    IFS=$'\t' read -r type name source post <<< "$line"
    say "$action: $name ($type)"
    "${action}_one" "$type" "$name" "$source" "$post"; local rc=$?
    if [ $rc -eq 0 ]; then OK+=("$name")
    elif [ $rc -eq 2 ]; then ELSEWHERE+=("$name")
    else FAILED+=("$name"); warn "$name: ошибка"; fi
  done
  summary
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  install)   run_on install "$@" ;;
  uninstall) if [ $# -eq 0 ]; then warn "укажите, что удалить: ./setup.sh uninstall ИМЯ"; exit 1; fi
             run_on uninstall "$@" ;;
  list)      entries | while IFS=$'\t' read -r type name source post; do
               if is_installed "$type" "$name"; then mark="✅"; else mark="  "; fi
               printf '%s %-12s %s\n' "$mark" "$type" "$name"
             done ;;
  *)         sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
exit 0
