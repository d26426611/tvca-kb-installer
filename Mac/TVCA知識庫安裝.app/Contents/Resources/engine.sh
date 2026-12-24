#!/bin/bash
# ============================================================
#  TVCA 知識庫工作環境：安裝引擎（Mac）
#  由「TVCA知識庫安裝.app」呼叫，同事不會直接碰到這支。
#
#    engine.sh scan                          檢查這台電腦現況（不改任何東西）
#    engine.sh run base,connect,skills,whisper   照勾選的項目安裝
#    engine.sh update                        不開視窗、不問問題的更新（同事跟 Claude 說「更新 TVCA 工具」時，
#                                            由 tvca-update skill 呼叫；先 git pull 再跑這個）
#
#  base    Homebrew、Google 雲端硬碟、Obsidian、VS Code、node、uv、Claude Code、
#          VS Code 的 Claude 外掛、知識庫連接器（mcpvault）
#  connect 找知識庫「TVCA知識庫」（舊名 tvca公關組），把 Claude（MCP）和 Obsidian 連過去（一定會做）
#  skills  從知識庫隱藏資料夾 .團隊skills/ 複製最新版到 ~/.claude/skills/
#  whisper whisper-cpp、ffmpeg、語音模型（會議記錄機器用）
#
#  跟 App 溝通：以 @@ 開頭的行走 fd 3（不會被 $(...) 吃掉），其他行是給人看的紀錄。
#    @@ITEM 項目 running|done|skip|fail 說明   @@MSG 目前在做什麼
#    @@WATCH 檔案 總位元組（下載進度）／@@WATCH off
#    @@ASK buttons|folder|list|quit …（參數 base64），App 從 stdin 回一行答案
#    @@SCAN 項目 ok|todo 說明   @@DONE 知識庫路徑   @@FAIL 訊息
#
#  不寫死 Google 帳號：知識庫位置每次重新偵測。不動知識庫裡的 .obsidian 設定。
#  維護用：TVCA_TEST=1 不裝軟體、不跳視窗（問題自動選第一個按鈕）、不開 App。
# ============================================================
set -u
cd "${HOME}" || exit 1
export LANG="en_US.UTF-8" LC_ALL="en_US.UTF-8"
exec 3>&1

TEST="${TVCA_TEST:-0}"
AUTO=0   # 1＝update 模式：沒有視窗可以問，需要選擇時一律用最保守的答案，不能決定就停下來說明
APPS_DIR="${TVCA_APPS_DIR:-/Applications}"
VAULT_NAME="TVCA知識庫"
VAULT_OLD_NAME="tvca公關組"   # 2026-12 改名前的舊名：還沒改名、或同事雲端硬碟裡的捷徑仍是舊名時找得到
SKILLS_DIR_NAME=".團隊skills"
WORKSPACE="${HOME}/Desktop/TVCA工作區"
MCP_NAME="obsidian"   # 公會知識庫的連接器名稱；原本有別的 obsidian 連接器且使用者選保留時是 tvca-kb
MCPVAULT_PKG="@bitbonsai/mcpvault@^0.12.1"
VSCODE_APP="/Applications/Visual Studio Code.app"
CODE_CLI="${VSCODE_APP}/Contents/Resources/app/bin/code"
HF="https://huggingface.co"
MODEL_DIR="${HOME}/.models/whisper"
if [ "$(uname -m)" = arm64 ]; then
  MODEL_NAME="ggml-large-v3.bin";       MODEL_SIZE=3095033483
else  # Intel Mac 跑 large-v3 太慢，改用 turbo
  MODEL_NAME="ggml-large-v3-turbo.bin"; MODEL_SIZE=1624555275
fi
MODEL_URL="${HF}/ggerganov/whisper.cpp/resolve/main/${MODEL_NAME}"
VAD_NAME="ggml-silero-v5.1.2.bin"; VAD_SIZE=885098
VAD_URL="${HF}/ggml-org/whisper-vad/resolve/main/${VAD_NAME}"
# 測試時可以換成小檔
MODEL_NAME="${TVCA_MODEL_NAME:-${MODEL_NAME}}"
MODEL_URL="${TVCA_MODEL_URL:-${MODEL_URL}}"
MODEL_SIZE="${TVCA_MODEL_SIZE:-${MODEL_SIZE}}"

BREW="" PREFIX="" NODE="" NPM="" UV="" SERVER="" CLAUDE="" VAULT=""

# 中止時連帶停掉正在跑的子程式（brew、curl…）
trap 'pkill -TERM -P $$ 2>/dev/null; exit 143' TERM INT

# ---------- 小工具 ----------
ui()   { [ "${AUTO}" = 1 ] || printf '@@%s\n' "$*" >&3; }
item() { ui "ITEM $*"; }
step() { printf '\n==> %s\n' "$1"; }
info() { printf '    %s\n' "$1"; }
msg()  { ui "MSG $1"; info "$1"; }
b64()  { printf '%s' "$1" | /usr/bin/base64 | tr -d '\n'; }

fail() {
  printf '\n[卡住了] %s\n' "$1"
  ui "FAIL $1"
  exit 1
}

# 跳出視窗，印出按下的按鈕。dialog "訊息" "按鈕1" ["按鈕2" …]；最後一個是預設。
dialog() {
  [ "${AUTO}" = 1 ] && return 0
  if [ "${TEST}" = 1 ]; then printf '%s' "$2"; return 0; fi
  ask_kind buttons "$@"
}
ask_kind() {  # ask_kind 種類 參數…（種類本身不編碼）
  [ "${AUTO}" = 1 ] && return 0
  local kind="$1" line a ans=""; shift
  line="ASK ${kind}"
  for a in "$@"; do line="${line} $(b64 "${a}")"; done
  ui "${line}"
  IFS= read -r ans || ans=""
  printf '%s' "${ans}"
}

pick_from_list() {  # 每行一個選項
  if [ "${TEST}" = 1 ]; then printf '%s\n' "$1" | head -1; return 0; fi
  local IFS=$'\n' opts
  # shellcheck disable=SC2206
  opts=($1)
  ask_kind list "找到不只一個知識庫資料夾（路徑裡有登入的 Google 帳號）。請選這次要用的：" "${opts[@]}"
}

choose_folder() {
  [ "${TEST}" = 1 ] && return 0
  ask_kind folder "請選 Google 雲端硬碟裡的「${VAULT_NAME}」資料夾（舊名「${VAULT_OLD_NAME}」）" | sed 's:/$::'
}

append_once() {  # append_once 檔案 要找的字 要加的那一行
  touch "$1"
  grep -qsF "$2" "$1" || printf '\n%s\n' "$3" >> "$1"
}

find_brew() {
  local b
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "${b}" ]; then printf '%s' "${b}"; return 0; fi
  done
  return 1
}

# App 從 Finder 打開時 PATH 只有 /usr/bin:/bin…，command -v 找不到 npm／Homebrew 裝的 claude，
# 所以常見位置逐一檢查（官方安裝、舊版 local 安裝、npm 自訂 prefix、Homebrew）
find_claude() {
  local c b
  for c in "${HOME}/.local/bin/claude" "${HOME}/.claude/local/claude" "${HOME}/.npm-global/bin/claude" \
           /opt/homebrew/bin/claude /usr/local/bin/claude; do
    if [ -x "${c}" ]; then printf '%s' "${c}"; return 0; fi
  done
  if b="$(find_brew)" && [ -x "$(dirname "${b}")/npm" ]; then   # ~/.npmrc 改過 prefix 的
    c="$("$(dirname "${b}")/npm" prefix -g 2>/dev/null)/bin/claude"
    if [ -x "${c}" ]; then printf '%s' "${c}"; return 0; fi
  fi
  command -v claude 2>/dev/null
}

has_clt() { /usr/bin/xcode-select -p >/dev/null 2>&1; }   # 沒有時 /usr/bin/python3 會跳安裝視窗，不能碰
is_vault() { [ -f "$1/CLAUDE.md" ] && [ -d "$1/知識庫" ]; }
fsize() { /usr/bin/stat -f %z "$1" 2>/dev/null || echo 0; }

# ---------- 現況檢查（App 打開時跑，不改任何東西）----------
find_vaults() {  # 每行印一個候選；只認裡面有 CLAUDE.md 和 知識庫/ 的。先找新名，一個都沒有才找舊名
  local d name hit=""
  for name in "${VAULT_NAME}" "${VAULT_OLD_NAME}"; do
    for d in "${HOME}/Library/CloudStorage"/GoogleDrive-*/*/"${name}" \
             "${HOME}/Library/CloudStorage"/GoogleDrive-*/*/*/"${name}"; do
      if is_vault "${d}"; then printf '%s\n' "${d}"; hit=1; fi
    done
    [ -n "${hit}" ] && break
  done
  return 0
}

connected_vault() {  # connected_vault 候選清單：印出 Claude 連接器現在指的那一個；沒有就印空的
  # 只看連接器那一段：整份設定檔還有「開過的資料夾」紀錄，直接打開過知識庫資料夾的會被誤認成已連接
  local v servers
  [ -f "${HOME}/.claude.json" ] || return 0
  servers="$(/usr/bin/plutil -extract mcpServers xml1 -o - "${HOME}/.claude.json" 2>/dev/null)" || servers=""
  while IFS= read -r v; do
    if [ -n "${v}" ] && printf '%s' "${servers}" | grep -qF -- "<string>${v}</string>"; then printf '%s' "${v}"; return 0; fi
  done <<< "$1"
}

missing_base() {  # 印出還沒裝的東西（用頓號隔開）；全裝好印空字串
  local miss="" b prefix
  [ -d "/Applications/Google Drive.app" ] || miss="${miss}、Google 雲端硬碟"
  [ -d "/Applications/Obsidian.app" ]     || miss="${miss}、Obsidian"
  [ -d "${VSCODE_APP}" ]                  || miss="${miss}、VS Code"
  [ -n "$(find_claude)" ]                 || miss="${miss}、Claude Code"
  if b="$(find_brew)"; then
    prefix="$("${b}" --prefix)"
    [ -x "${prefix}/bin/node" ] || miss="${miss}、node"
    [ -x "${prefix}/bin/uv" ]   || miss="${miss}、uv"
    if [ -x "${prefix}/bin/npm" ] && [ -f "$("${prefix}/bin/npm" root -g 2>/dev/null)/@bitbonsai/mcpvault/dist/server.js" ]; then :; else
      miss="${miss}、知識庫連接器"
    fi
  else
    miss="${miss}、Homebrew"
  fi
  if [ -x "${CODE_CLI}" ] && ! "${CODE_CLI}" --list-extensions 2>/dev/null | grep -qi '^anthropic\.claude-code$'; then
    miss="${miss}、VS Code 的 Claude 外掛"
  fi
  printf '%s' "${miss#、}"
}

whisper_ready() {
  local b
  b="$(find_brew)" || return 1
  [ -x "$("${b}" --prefix)/bin/whisper-cli" ] || return 1
  [ -x "$("${b}" --prefix)/bin/ffmpeg" ] || return 1
  [ "$(fsize "${MODEL_DIR}/${MODEL_NAME}")" = "${MODEL_SIZE}" ]
}

scan() {
  local miss found n v cloud="" local_ver="" connected=""
  miss="$(missing_base)"
  if [ -z "${miss}" ]; then ui "SCAN base ok 都裝好了"; else ui "SCAN base todo 還沒裝：${miss}"; fi

  found="$(find_vaults)"
  n="$(printf '%s\n' "${found}" | grep -c .)"
  connected="$(connected_vault "${found}")"   # 連接器指的是這次找到的位置（根資料夾改名後還指著舊位置的，算還沒連接）
  if [ "${n}" -eq 0 ]; then
    ui "SCAN connect todo 還沒找到知識庫資料夾（安裝時會一步步帶你）"
  elif [ -n "${connected}" ]; then
    ui "SCAN connect ok 已連接；重跑會重新檢查位置"
  else
    ui "SCAN connect todo 找到知識庫，還沒連接"
  fi

  [ -f "${HOME}/.claude/skills/.tvca-skills-version" ] && local_ver="$(head -1 "${HOME}/.claude/skills/.tvca-skills-version")"
  v="$(printf '%s\n' "${found}" | head -1)"
  [ -n "${v}" ] && [ -f "${v}/${SKILLS_DIR_NAME}/版本.txt" ] && cloud="$(head -1 "${v}/${SKILLS_DIR_NAME}/版本.txt")"
  if [ -L "${HOME}/.claude/skills/tvca-lookup" ]; then
    ui "SCAN skills ok 用連結指到原始檔（維護者電腦）"
  elif [ -z "${local_ver}" ]; then
    ui "SCAN skills todo 還沒裝"
  elif [ -n "${cloud}" ] && [ "${cloud}" != "${local_ver}" ]; then
    ui "SCAN skills todo 有新版（${cloud}）"
  else
    ui "SCAN skills ok 已是最新版（${local_ver}）"
  fi

  if whisper_ready; then ui "SCAN whisper ok 已安裝"; else ui "SCAN whisper todo 沒裝"; fi
}

# ---------- 1. 基本軟體 ----------
install_software() {
  step "基本軟體（已經裝過的會略過）"
  if [ "${TEST}" = 1 ]; then info "（測試模式：不裝軟體）"; return 0; fi

  if ! /usr/sbin/dseditgroup -o checkmember -m "$(id -un)" admin >/dev/null 2>&1; then
    fail "這個 Mac 帳號不是「管理者」，沒辦法安裝軟體。請先在「系統設定 → 使用者與群組」把帳號改成管理者，或請 IT 幫忙。"
  fi

  # 要密碼時跳出 Mac 的密碼框（Homebrew 與部分軟體安裝需要）
  local askpass="${TMPDIR:-/tmp}/tvca-askpass.sh"
  cat > "${askpass}" <<'ASKPASS'
#!/bin/bash
/usr/bin/osascript <<'OSA'
activate
set r to display dialog "安裝軟體需要這台 Mac 的開機密碼（登入 Mac 用的那組）。" & return & return & "密碼只交給 macOS 驗證，不會被記下來。" default answer "" with hidden answer with title "TVCA 知識庫安裝" with icon caution buttons {"取消", "好"} default button "好" cancel button "取消"
return text returned of r
OSA
ASKPASS
  chmod 700 "${askpass}"
  export SUDO_ASKPASS="${askpass}"

  BREW="$(find_brew)" || {
    msg "安裝 Homebrew（Mac 的軟體安裝工具）…第一次會順便裝開發者工具，約 5–15 分鐘"
    NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/null
    BREW="$(find_brew)" || fail "Homebrew 沒有裝成功。常見原因：密碼按了取消、網路中斷。可以再按一次「開始」重試。"
  }
  eval "$("${BREW}" shellenv)"
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1
  # 寫進 ~/.zprofile，之後開新視窗、VS Code 裡的 Claude 才找得到 Homebrew 裝的東西
  append_once "${HOME}/.zprofile" "${BREW} shellenv" "eval \"\$(${BREW} shellenv)\""

  local pair cask app f
  for pair in "google-drive|Google Drive|Google 雲端硬碟" "obsidian|Obsidian|Obsidian" "visual-studio-code|Visual Studio Code|VS Code"; do
    cask="${pair%%|*}"; app="${pair#*|}"; app="${app%%|*}"
    if [ -d "/Applications/${app}.app" ]; then
      info "${pair##*|}：已安裝"
    else
      msg "安裝 ${pair##*|}…"
      brew install --cask "${cask}" </dev/null || fail "${pair##*|} 安裝失敗"
    fi
  done

  for f in node uv; do
    if brew list --formula "${f}" >/dev/null 2>&1; then
      info "${f}：已安裝"
    else
      msg "安裝 ${f}…"
      brew install "${f}" </dev/null || fail "${f} 安裝失敗"
    fi
  done

  if [ -n "$(find_claude)" ]; then
    info "Claude Code：已安裝"
  else
    msg "安裝 Claude Code…"
    # 不能寫成 curl … | bash </dev/null：</dev/null 會蓋掉管線，bash 讀到空的，什麼都沒裝就結束
    local inst
    inst="$(mktemp -t tvca-claude-install)" || fail "Claude Code 安裝失敗（建不了暫存檔）"
    curl -fsSL https://claude.ai/install.sh -o "${inst}" || { rm -f "${inst}"; fail "Claude Code 安裝失敗（下載不到安裝程式，請確認網路）"; }
    bash "${inst}" </dev/null || { rm -f "${inst}"; fail "Claude Code 安裝失敗"; }
    rm -f "${inst}"
    [ -n "$(find_claude)" ] || fail "Claude Code 裝完還是找不到：請截圖這個視窗給維護者。"
  fi
  if [ -x "${HOME}/.local/bin/claude" ]; then
    append_once "${HOME}/.zprofile" '.local/bin' 'export PATH="$HOME/.local/bin:$PATH"'
  fi

  if "${CODE_CLI}" --list-extensions 2>/dev/null | grep -qi '^anthropic\.claude-code$'; then
    info "VS Code 的 Claude 外掛：已安裝"
  else
    msg "安裝 VS Code 的 Claude 外掛…"
    "${CODE_CLI}" --install-extension anthropic.claude-code </dev/null || fail "VS Code 的 Claude 外掛安裝失敗"
  fi

  local prefix
  prefix="$("${BREW}" --prefix)"
  if [ -f "$("${prefix}/bin/npm" root -g)/@bitbonsai/mcpvault/dist/server.js" ]; then
    info "知識庫連接器：已安裝"
  else
    msg "安裝知識庫連接器（讓 Claude 讀寫 Obsidian 筆記）…"
    "${prefix}/bin/npm" install -g "${MCPVAULT_PKG}" </dev/null || fail "知識庫連接器安裝失敗"
  fi
}

# 找出各工具的實際位置（一律用完整路徑，不靠 PATH）
locate_tools() {
  BREW="$(find_brew)" || fail "找不到 Homebrew：請勾「基本軟體」再按開始。"
  PREFIX="$("${BREW}" --prefix)"
  NODE="${PREFIX}/bin/node"
  NPM="${PREFIX}/bin/npm"
  UV="${PREFIX}/bin/uv"
  [ -x "${NODE}" ] || fail "找不到 node：請勾「基本軟體」再按開始。"
  SERVER="$("${NPM}" root -g)/@bitbonsai/mcpvault/dist/server.js"
  [ -f "${SERVER}" ] || fail "找不到知識庫連接器：請勾「基本軟體」再按開始。"
  CLAUDE="$(find_claude)"
  [ -n "${CLAUDE}" ] || fail "找不到 Claude Code：請勾「基本軟體」再按開始。"
  has_clt || fail "這台 Mac 還沒有開發者工具：請勾「基本軟體」再按開始。"
}

# ---------- 2. 找知識庫、連接 Claude 與 Obsidian ----------
locate_vault() {
  step "尋找知識庫資料夾「${VAULT_NAME}」"
  msg "尋找知識庫資料夾…"
  if [ "${TEST}" != 1 ]; then
    open -a "Google Drive" 2>/dev/null
    info "如果跳出「…想要取用 Google 雲端硬碟中的檔案」，請按「允許」。"
  fi

  local attempt found n choice m
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    found="$(find_vaults)"
    n="$(printf '%s\n' "${found}" | grep -c .)"
    if [ "${n}" -eq 1 ]; then VAULT="${found}"; return 0; fi
    if [ "${n}" -gt 1 ]; then
      VAULT="$(pick_from_list "${found}")"
      [ -n "${VAULT}" ] && return 0
      return 1   # 使用者按了取消
    fi

    if [ "${attempt}" -eq 1 ]; then
      m="還沒找到知識庫資料夾。

1. 在剛打開的 Google 雲端硬碟登入要用的 Google 帳號
2. 等 Finder 左側出現「Google Drive」
3. 回來按「好了，再找一次」"
    else
      m="還是找不到「${VAULT_NAME}」資料夾（舊名「${VAULT_OLD_NAME}」）。可能的原因：

• 雲端硬碟還在同步：等一兩分鐘再找
• 知識庫是別人「共用」給這個帳號的：到 drive.google.com →「與我共用」→ 在 ${VAULT_NAME} 按右鍵 →「整理」→「新增捷徑」→ 放到「我的雲端硬碟」，再回來找
• 剛才按了「不允許」：系統設定 → 隱私權與安全性 → 檔案與資料夾 → TVCA知識庫安裝，打開 Google 雲端硬碟

也可以按「我自己選資料夾」直接指給我。"
    fi

    choice="$(dialog "${m}" "先結束" "我自己選資料夾" "好了，再找一次")"
    case "${choice}" in
      "好了，再找一次") continue ;;
      "我自己選資料夾")
        VAULT="$(choose_folder)"
        if [ -n "${VAULT}" ] && is_vault "${VAULT}"; then return 0; fi
        [ -n "${VAULT}" ] && dialog "這個資料夾不是知識庫（裡面沒有 CLAUDE.md 和「知識庫」資料夾），請再選一次。" "好" >/dev/null
        VAULT="" ;;
      *) return 1 ;;
    esac
  done
  return 1
}

# 使用者層的 MCP 連接器現況：none 沒有、ours 安裝包裝的（mcpvault）、其他＝別的連接器（給人看的簡短說明）
mcp_state() {  # mcp_state 名稱
  /usr/bin/python3 - "${HOME}/.claude.json" "$1" <<'PY'
import json, os, sys
p, name = sys.argv[1:3]
try:
    c = json.load(open(p, encoding="utf-8")).get("mcpServers", {}).get(name) if os.path.exists(p) else None
except ValueError:
    c = {"command": "（讀不到設定內容）"}
if not c:
    print("none")
else:
    allv = [str(c.get("command", ""))] + [str(a) for a in c.get("args", [])]
    if any("mcpvault" in a for a in allv):
        print("ours")
    else:  # 只秀程式名和第一個參數：環境變數、後面的參數可能有 API Key
        txt = " ".join([os.path.basename(allv[0])] + allv[1:2]).strip() or "（看不到內容）"
        print(txt[:100] + ("…" if len(txt) > 100 else ""))
PY
}

# 決定公會知識庫的連接器名稱：原本沒有或是安裝包裝的 → obsidian；原本是別的 → 先問（2026-12 同事回報被直接換掉）
choose_mcp_name() {
  local cur ans
  cur="$(mcp_state obsidian)"
  if [ "${cur}" = none ] || [ "${cur}" = ours ]; then MCP_NAME="obsidian"; return 0; fi
  if [ "$(mcp_state tvca-kb)" = ours ]; then
    MCP_NAME="tvca-kb"; info "保留原本的 obsidian 連接器（之前選過）：${cur}"; return 0
  fi
  ans="$(dialog "這台電腦的 Claude 已經有一個叫「obsidian」的連接器：
${cur}

• 它是舊版 TVCA 安裝包裝的，或已經不用了 → 選「換成公會知識庫」
• 它連的是你自己另一個 Obsidian 筆記庫（或 Local REST API 版）→ 選「保留」：另外加一個「tvca-kb」連到公會知識庫，兩個都能用" "換成公會知識庫" "保留，另外加一個")"
  if [ "${ans}" = "換成公會知識庫" ]; then MCP_NAME="obsidian"; return 0; fi
  MCP_NAME="tvca-kb"; info "保留原本的 obsidian 連接器：${cur}"
}

# 桌面工作區的說明檔（2026-12 同事回報看不出這個資料夾的用途）
write_workspace_readme() {
  cat > "${WORKSPACE}/先看我.txt" <<'TXT'
這是「TVCA 知識庫安裝」建立的 Claude 工作資料夾。

怎麼用：在 VS Code 選「檔案 → 開啟資料夾」打開這裡，再點右上角的 Claude 圖示開始對話。
裡面的設定（.claude/settings.json）讓 Claude 可以直接讀寫公會知識庫（TVCA知識庫），不用一直問權限。
要交給 Claude 處理的檔案（會議逐字稿、錄音、要整理的資料）也可以先放在這裡。

可以刪嗎：可以，刪了不會壞任何東西；只是在別的資料夾用 Claude 時，讀寫知識庫會多問幾次權限。
再按一次安裝程式的「開始」會重新建立。
TXT
}

connect_everything() {
  step "把 Claude 和 Obsidian 連到知識庫"
  msg "把 Claude 和 Obsidian 連到知識庫…"
  info "知識庫位置：${VAULT}"

  # Claude 的知識庫連接器（全域，任何資料夾開 Claude 都能用）。原本有別的 obsidian 連接器時先問要不要換掉
  choose_mcp_name
  "${CLAUDE}" mcp remove tvca-kb -s user >/dev/null 2>&1 || true
  if [ "${MCP_NAME}" = obsidian ]; then "${CLAUDE}" mcp remove obsidian -s user >/dev/null 2>&1 || true; fi
  "${CLAUDE}" mcp add -s user "${MCP_NAME}" -- "${NODE}" "${SERVER}" "${VAULT}" >/dev/null \
    || fail "Claude 連接知識庫失敗"
  info "Claude 的知識庫連接器：${MCP_NAME}"

  # 舊版安裝包的 obsidian-vault skill 是別人 vault 的範例，跟公會知識庫規則衝突，移除
  local old="${HOME}/.claude/skills/obsidian-vault"
  if [ -f "${old}/SKILL.md" ] && grep -q "/mnt/d/Obsidian Vault" "${old}/SKILL.md"; then
    rm -rf "${old}"
    info "已移除舊安裝包的 obsidian-vault skill（內容不適用公會知識庫）"
  fi

  # Obsidian 開著的話先關掉，才能把知識庫登記進去
  local reg_obs=1
  if [ "${TEST}" != 1 ] && pgrep -x Obsidian >/dev/null; then
    dialog "要把知識庫登記到 Obsidian，需要先關掉 Obsidian（筆記會自動存好，不會遺失）。" "好" >/dev/null
    [ "$(ask_kind quit md.obsidian)" = ok ] || reg_obs=0
  fi

  mkdir -p "${WORKSPACE}" || fail "沒辦法在桌面建立「TVCA工作區」資料夾（如果剛才跳出要取用「桌面」的視窗，請按允許，再按一次開始）"
  write_workspace_readme
  /usr/bin/python3 - "${VAULT}" "${WORKSPACE}" "${HOME}" "${reg_obs}" <<'PY' || fail "寫入設定失敗"
import json, os, sys, time, secrets

vault, workspace, home, reg_obs = sys.argv[1:5]
NAMES = ("/TVCA知識庫", "/tvca公關組")   # 新名、2026-12 改名前的舊名

# (1) 工作資料夾：允許 Claude 讀寫知識庫資料夾
s = os.path.join(workspace, ".claude", "settings.json")
os.makedirs(os.path.dirname(s), exist_ok=True)
data = {}
if os.path.exists(s):
    try:
        data = json.load(open(s, encoding="utf-8"))
    except ValueError:
        data = {}
perm = data.setdefault("permissions", {})
dirs = [d for d in perm.get("additionalDirectories", []) if not d.rstrip("/").endswith(NAMES)]
perm["additionalDirectories"] = dirs + [vault]
json.dump(data, open(s, "w", encoding="utf-8"), ensure_ascii=False, indent=2)

# (2) Obsidian 的 vault 清單：登記這個知識庫，拿掉已經不存在的舊位置（換帳號後）
if reg_obs == "1":
    o = os.path.join(home, "Library", "Application Support", "obsidian", "obsidian.json")
    try:
        d = json.load(open(o, encoding="utf-8")) if os.path.exists(o) else {}
    except ValueError:
        d = None
        print("    （Obsidian 設定檔讀不懂，略過登記；請在 Obsidian 手動 Open folder as vault）")
    if d is not None:
        vaults = d.setdefault("vaults", {})
        for k in list(vaults):
            pth = vaults[k].get("path", "")
            if pth.rstrip("/").endswith(NAMES) and pth != vault and not os.path.isdir(pth):
                del vaults[k]
        same = [k for k, v in vaults.items() if v.get("path") == vault]
        k = same[0] if same else secrets.token_hex(8)
        vaults.setdefault(k, {}).update(path=vault, ts=int(time.time() * 1000), open=True)
        os.makedirs(os.path.dirname(o), exist_ok=True)
        json.dump(d, open(o, "w", encoding="utf-8"), ensure_ascii=False)
PY
  [ "${reg_obs}" = 1 ] || info "Obsidian 沒關掉，略過登記：等一下請在 Obsidian 選「Open folder as vault」，指向上面的知識庫位置"

  # 驗證連接器真的能用（第一次可能還沒授權，不算失敗）
  local status
  status="$("${CLAUDE}" mcp list 2>&1 | grep -E "^${MCP_NAME}:" || true)"
  if printf '%s' "${status}" | grep -q "Connected"; then
    info "Claude 連接知識庫：成功"
  else
    info "Claude 連接知識庫：還沒確認成功（${status:-沒有回應}）"
    info "通常是還沒登入 Claude，登入後問它一次知識庫的問題就知道；不行再截圖回報。"
  fi
}

# ~/.claude/CLAUDE.md：只換掉安裝包管的那一段，其他內容不動
write_claude_md() {
  local lookup=0
  [ -f "${HOME}/.claude/skills/tvca-lookup/SKILL.md" ] && lookup=1
  /usr/bin/python3 - "${VAULT}" "${HOME}" "${lookup}" "${MCP_NAME}" <<'PY' || fail "寫入 CLAUDE.md 失敗"
import os, sys

vault, home, lookup, mcp = sys.argv[1:5]
START = "<!-- TVCA知識庫 開始"
END = "<!-- TVCA知識庫 結束 -->"
lines = [
    START + "：安裝包自動寫入，重跑安裝包會更新這一段，請勿手動修改 -->",
    "## TVCA 知識庫",
    "",
    "- 回覆用繁體中文",
    "- 使用者說「資料庫」「知識庫」「vault」時，指這個 Obsidian vault：",
    "  `" + vault + "`",
    "- 動手前先讀該資料夾裡的 `CLAUDE.md`（工作規則、標記格式），照它做。",
    "  可以用 " + mcp + " 連接器" + ("（這台的 obsidian 連接器連的是別的筆記庫，查公會資料不要用它）" if mcp != "obsidian" else "")
    + "，也可以直接讀寫這個路徑；不要重新搜尋硬碟",
    "- 這個 vault 多人共用（Google 雲端硬碟同步）：不要改 `.obsidian/` 設定資料夾，也不要改 `.團隊skills/`（安裝 App 用的副本）",
    "- vault 的 `CLAUDE.md` 裡指向其他電腦的路徑（例如社群資料同步腳本）",
    "  在這台電腦上不存在；遇到需要它們的步驟就跳過，並告訴使用者",
]
if lookup == "1":
    lines += [
        "",
        "### 查資料順序",
        "",
        "- 回答創投公會、私募公會、公關組相關的問題，先查資料：**知識庫 → 雲端硬碟 → 網路**，前一層夠用就停，每個事實附出處；查不到就說查不到，不要猜",
        "- 細節照 `tvca-lookup` skill；找雲端檔案用 `tvca-drive-search`，整理會議錄音用 `tvca-meeting-notes`",
    ]
lines.append(END)
block = "\n".join(lines)
p = os.path.join(home, ".claude", "CLAUDE.md")
os.makedirs(os.path.dirname(p), exist_ok=True)
old = open(p, encoding="utf-8").read() if os.path.exists(p) else ""
i, j = old.find(START), old.find(END)
if i != -1 and j > i:
    new = old[:i] + block + old[j + len(END):]
else:
    new = (old.rstrip("\n") + "\n\n" if old.strip() else "") + block + "\n"
open(p, "w", encoding="utf-8").write(new)
PY
}

# ---------- 3. 團隊 skills ----------
install_skills() {
  step "團隊 skills"
  msg "從知識庫複製團隊 skills…"
  local src="${VAULT}/${SKILLS_DIR_NAME}" dst="${HOME}/.claude/skills"
  local ver d name list="" n=0 kept=0 removed=0 old_list

  [ -f "${src}/版本.txt" ] || fail "知識庫裡還沒有團隊 skills（找不到 ${SKILLS_DIR_NAME}/版本.txt）。請跟公關組說一聲。"
  ver="$(head -1 "${src}/版本.txt")"
  mkdir -p "${dst}"

  for d in "${src}"/*/; do
    d="${d%/}"; name="${d##*/}"
    [ -f "${d}/SKILL.md" ] || continue
    list="${list}${name}"$'\n'
    if [ -L "${dst}/${name}" ]; then
      info "${name}：這台是用連結指到原始檔（維護者電腦），不覆蓋"
      kept=$((kept + 1)); continue
    fi
    rm -rf "${dst}/.tmp-${name}"
    /usr/bin/ditto --norsrc --noextattr "${d}" "${dst}/.tmp-${name}" || fail "複製 ${name} 失敗（雲端硬碟可能還在同步，等一下再按一次開始）"
    find "${dst}/.tmp-${name}" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} + 2>/dev/null
    rm -rf "${dst:?}/${name}"
    mv "${dst}/.tmp-${name}" "${dst}/${name}"
    info "${name}：已更新"
    n=$((n + 1))
  done
  [ -n "${list}" ] || fail "知識庫的 ${SKILLS_DIR_NAME} 裡沒有任何 skill。請跟公關組說一聲。"

  # 雲端已經拿掉的 skill：只移除之前由安裝包裝的
  if [ -f "${dst}/.tvca-skills-list" ]; then
    old_list="$(cat "${dst}/.tvca-skills-list")"
    local IFS=$'\n'
    for name in ${old_list}; do
      [ -n "${name}" ] || continue
      if ! printf '%s' "${list}" | grep -qxF "${name}" && [ -d "${dst}/${name}" ] && [ ! -L "${dst}/${name}" ]; then
        rm -rf "${dst:?}/${name}"; info "${name}：雲端已移除，這台也移除"; removed=$((removed + 1))
      fi
    done
    unset IFS
  fi
  printf '%s' "${list}" > "${dst}/.tvca-skills-list"
  printf '%s\n' "${ver}" > "${dst}/.tvca-skills-version"

  # 先把 skills 要用的 Python 和套件下載好，第一次用才不會等很久
  if [ "${TEST}" != 1 ]; then
    msg "準備 skills 要用的 Python…"
    "${UV}" python install 3.11 </dev/null >/dev/null 2>&1 || info "（Python 3.11 先沒裝成，第一次用 skill 時會自動裝）"
    "${UV}" run -q --python 3.11 --with opencc-python-reimplemented --with pyyaml python -c "import opencc, yaml" </dev/null >/dev/null 2>&1 \
      || info "（套件先沒裝成，第一次用會議記錄機器時會自動裝）"
  fi
  info "團隊 skills 版本：${ver}"
  SKILLS_RESULT="已更新 ${n} 個"
  [ "${kept}" -gt 0 ] && SKILLS_RESULT="${SKILLS_RESULT}，${kept} 個連結沒動"
  [ "${removed}" -gt 0 ] && SKILLS_RESULT="${SKILLS_RESULT}，移除 ${removed} 個"
  return 0
}

# ---------- 4. 會議錄音轉文字 ----------
download() {  # download 網址 存檔 位元組數 名稱
  local url="$1" dest="$2" size="$3" label="$4" rc
  if [ "$(fsize "${dest}")" = "${size}" ]; then info "${label}：已下載"; return 0; fi
  msg "下載${label}（$((size / 1000000)) MB）…"
  if [ "$(fsize "${dest}.part")" != "${size}" ]; then
    ui "WATCH ${dest}.part ${size}"
    curl -L --fail --retry 3 --retry-delay 3 -sS -C - -o "${dest}.part" "${url}" </dev/null
    rc=$?
    ui "WATCH off"
    [ "${rc}" = 0 ] || fail "${label}下載中斷（curl 代碼 ${rc}）。再按一次「開始」會從斷掉的地方接著下載。"
  fi
  [ "$(fsize "${dest}.part")" = "${size}" ] || { rm -f "${dest}.part"; fail "${label}下載的檔案大小不對，已刪掉，請再按一次「開始」重新下載。"; }
  mv -f "${dest}.part" "${dest}"
}

install_whisper() {
  step "會議錄音轉文字（whisper）"
  local f need free
  if [ "${TEST}" != 1 ]; then
    for f in whisper-cpp ffmpeg; do
      if "${BREW}" list --formula "${f}" >/dev/null 2>&1; then
        info "${f}：已安裝"
      else
        msg "安裝 ${f}…（ffmpeg 比較大，要幾分鐘）"
        HOMEBREW_NO_AUTO_UPDATE=1 "${BREW}" install "${f}" </dev/null || fail "${f} 安裝失敗"
      fi
    done
  fi
  mkdir -p "${MODEL_DIR}"
  need=$(( (MODEL_SIZE - $(fsize "${MODEL_DIR}/${MODEL_NAME}.part")) / 1024 + 500000 ))
  free="$(df -k "${MODEL_DIR}" | awk 'NR==2 {print $4}')"
  if [ "$(fsize "${MODEL_DIR}/${MODEL_NAME}")" != "${MODEL_SIZE}" ] && [ "${free:-0}" -lt "${need}" ]; then
    fail "硬碟空間不夠：語音模型要 $((need / 1000000 + 1)) GB，現在只剩 $((free / 1000000)) GB。清出空間後再按一次開始。"
  fi
  download "${MODEL_URL}" "${MODEL_DIR}/${MODEL_NAME}" "${MODEL_SIZE}" "語音模型"
  download "${VAD_URL}" "${MODEL_DIR}/${VAD_NAME}" "${VAD_SIZE}" "靜音偵測模型"
}

# ---------- 主流程 ----------
run_steps() {
  local steps=",$1,"
  want() { case "${steps}" in *",$1,"*) return 0 ;; esac; return 1; }

  if want base; then
    item base running
    install_software
    item base done 都裝好了
  else
    item base skip
  fi

  item connect running
  locate_tools
  locate_vault || fail "沒有找到知識庫資料夾，先結束。準備好之後再按一次「開始」就好。"
  connect_everything
  item connect done 已連接

  if want skills; then
    item skills running
    install_skills
    item skills done "${SKILLS_RESULT}"
  else
    item skills skip
  fi

  if want whisper; then
    item whisper running
    install_whisper
    item whisper done 已安裝
  else
    item whisper skip
  fi

  write_claude_md
  step "完成"
  info "知識庫位置：${VAULT}"
  info "Claude 工作資料夾：${WORKSPACE}"
  ui "DONE ${VAULT}"
}

# ---------- 更新（不開視窗）：連接位置沒變就不重連，只更新 skills、CLAUDE.md 那一段和說明檔 ----------
update_all() {
  AUTO=1
  local found n old_ver="" new_ver app here
  step "更新 TVCA 工具"
  locate_tools
  found="$(find_vaults)"
  n="$(printf '%s\n' "${found}" | grep -c .)"
  [ "${n}" -gt 0 ] || fail "找不到知識庫資料夾「${VAULT_NAME}」。請確認 Google 雲端硬碟有打開、已登入；還是不行就打開安裝程式按「開始」，會一步步帶你。"
  VAULT="$(connected_vault "${found}")"
  if [ -n "${VAULT}" ]; then
    info "知識庫連接：沒有變動（${VAULT}）"
    choose_mcp_name
    if [ -d "${WORKSPACE}" ]; then write_workspace_readme; fi
  else
    [ "${n}" -eq 1 ] || fail "找到不只一個知識庫資料夾，沒辦法自己決定要用哪一個。請打開安裝程式按「開始」選一次。"
    VAULT="${found}"
    connect_everything
  fi

  [ -f "${HOME}/.claude/skills/.tvca-skills-version" ] && old_ver="$(head -1 "${HOME}/.claude/skills/.tvca-skills-version")"
  install_skills
  new_ver="$(head -1 "${HOME}/.claude/skills/.tvca-skills-version")"
  write_claude_md

  # 之前把 App 拖到「應用程式」的，換成這次的新版（這支引擎就在新版 App 裡面）
  here="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"
  app="${APPS_DIR}/TVCA知識庫安裝.app"
  if [ -d "${app}" ] && [ "${here##*/}" = "TVCA知識庫安裝.app" ] && [ "${here}" != "${app}" ] && ! diff -rq "${here}" "${app}" >/dev/null 2>&1; then
    rm -rf "${APPS_DIR}/.tmp-tvca.app"
    if /usr/bin/ditto "${here}" "${APPS_DIR}/.tmp-tvca.app" && rm -rf "${app}" && mv "${APPS_DIR}/.tmp-tvca.app" "${app}"; then
      info "「應用程式」裡的安裝程式：已換成新版"
    else
      rm -rf "${APPS_DIR}/.tmp-tvca.app"; info "「應用程式」裡的安裝程式換不掉，請把 TVCA-Setup/Mac 裡的 App 拖過去取代"
    fi
  fi

  step "更新完成"
  if [ "${old_ver}" = "${new_ver}" ]; then info "團隊 skills：本來就是最新版（${new_ver}）"
  else info "團隊 skills：${old_ver:-還沒裝過} → ${new_ver}"; fi
  info "開一個新對話就會用到新版。"
}

case "${1:-}" in
  scan) scan ;;
  update) update_all </dev/null ;;
  run)  run_steps "${2:-base,connect,skills}" ;;
  *)    echo "用法：engine.sh scan | engine.sh run base,connect,skills,whisper | engine.sh update" >&2; exit 2 ;;
esac
