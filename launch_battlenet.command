#!/bin/bash
# launch_battlenet.command
# 版本: 2.0.2
# 变更:
#   - 主菜单增加“设置”，可修改外服/国服战网路径、外服/国服魔兽世界路径，支持恢复默认。
#   - 设置保存在 ~/Library/Application Support/BattleNetLauncher/settings.conf，
#     启动程序本身可放在任意路径运行。
#   - 启动时检测战网/魔兽世界所在的外接硬盘是否已挂载，未挂载则提示并可重试。
#   - 战网启动并注册路径成功后，提示按空格键关闭命令行窗口。
#   - 2.0.2: 注册后正常退出并重新打开战网界面，使界面读取已注册的路径（界面启动时读取早于注册）。
#   - 2.0.1: 注册时按 Agent 进程的 --session 匹配同会话 token（避免串用旧 token）；
#            失败会在 90 秒内反复重试（每次重新取端口/token）；注册后复核 3 次并自动修复漂移。
#
# 原因: 两个战网共用一个 Battle.net Agent，WoW 安装路径由 Agent 持有；
#       启动时需通过 Agent 接口注册所选区服的路径（配置文件只作辅助）。

# ---------- 默认值与设置文件 ----------
SETTINGS_DIR="$HOME/Library/Application Support/BattleNetLauncher"
CONF="$SETTINGS_DIR/settings.conf"
BACKUP_DIR="$HOME/Library/Application Support/Battle.net/config_backups"
BNET_CONFIG="$HOME/Library/Application Support/Battle.net/Battle.net.config"

DEF_GLOBAL_APP="/Volumes/macdata/Battle.net.app"
DEF_CN_APP="/Volumes/macdata/Battle.net_CN.app"
DEF_GLOBAL_WOW="/Volumes/macdata/World of Warcraft"
DEF_CN_WOW="/Volumes/macdata/World of Warcraft_CN"

GLOBAL_APP="$DEF_GLOBAL_APP"
CN_APP="$DEF_CN_APP"
GLOBAL_WOW="$DEF_GLOBAL_WOW"
CN_WOW="$DEF_CN_WOW"

load_settings() {
    [ -f "$CONF" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            GLOBAL_APP=*) GLOBAL_APP="${line#*=}" ;;
            CN_APP=*)     CN_APP="${line#*=}" ;;
            GLOBAL_WOW=*) GLOBAL_WOW="${line#*=}" ;;
            CN_WOW=*)     CN_WOW="${line#*=}" ;;
        esac
    done < "$CONF"
}

save_settings() {
    mkdir -p "$SETTINGS_DIR"
    {
        printf 'GLOBAL_APP=%s\n' "$GLOBAL_APP"
        printf 'CN_APP=%s\n' "$CN_APP"
        printf 'GLOBAL_WOW=%s\n' "$GLOBAL_WOW"
        printf 'CN_WOW=%s\n' "$CN_WOW"
    } > "$CONF"
}

# ---------- 通用工具 ----------
read_key() {
    # 输出: UP / DOWN / ENTER / SPACE / ESC / 其它字符
    local k rest
    IFS= read -rsn1 k || { echo q; return; }   # 输入流结束(EOF)时视为 q，避免死循环
    if [[ "$k" == $'\x1b' ]]; then
        IFS= read -rsn2 -t 1 rest   # macOS bash 3.2 只接受整数超时
        case "$k$rest" in
            $'\x1b[A') echo UP ;;
            $'\x1b[B') echo DOWN ;;
            *)         echo ESC ;;
        esac
        return
    fi
    case "$k" in
        "")  echo ENTER ;;
        " ") echo SPACE ;;
        *)   echo "$k" ;;
    esac
}

close_terminal_window() {
    # 脚本退出后，关闭本 Terminal 标签页所在窗口（按 tty 精确匹配，不影响其它窗口）
    local t
    t=$(tty 2>/dev/null) || return 0
    (
        trap '' HUP
        sleep 1
        osascript - "$t" <<'OSA' >/dev/null 2>&1
on run argv
    set myTty to item 1 of argv
    tell application "Terminal"
        repeat with w in windows
            try
                if tty of selected tab of w is myTty then
                    close w saving no
                    return
                end if
            end try
        end repeat
    end tell
end run
OSA
    ) &
}

wait_space() {
    echo ""
    echo "$1"
    echo "按空格键关闭此窗口..."
    while [ "$(read_key)" != "SPACE" ]; do :; done
    close_terminal_window
    exit "${2:-0}"
}

# 菜单：MENU_ITEMS 数组 + 标题；结果写入 MENU_SEL；返回 0=回车确认，1=q/Esc 取消
MENU_ITEMS=()
MENU_SEL=0
run_menu() {
    local title="$1" count=${#MENU_ITEMS[@]} key
    MENU_SEL=0
    menu_draw() {
        local i
        for i in "${!MENU_ITEMS[@]}"; do
            printf '\033[K'
            if [ "$i" -eq "$MENU_SEL" ]; then
                printf ' \033[7m > %s \033[0m\n' "${MENU_ITEMS[$i]}"
            else
                printf '    %s\n' "${MENU_ITEMS[$i]}"
            fi
        done
    }
    echo "=============================="
    echo " $title"
    echo " ↑↓ 移动，回车确认，q 返回/取消"
    echo "=============================="
    menu_draw
    while true; do
        key=$(read_key)
        case "$key" in
            UP)      MENU_SEL=$(( (MENU_SEL + count - 1) % count )) ;;
            DOWN)    MENU_SEL=$(( (MENU_SEL + 1) % count )) ;;
            ENTER)   return 0 ;;
            q|Q|ESC) MENU_SEL=-1; return 1 ;;
            *)       continue ;;
        esac
        printf '\033[%dA' "$count"
        menu_draw
    done
}

# 去掉拖拽/粘贴路径两端的空白、引号和反斜杠转义
clean_path() {
    local p="$1"
    p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
    p="${p#\'}"; p="${p%\'}"; p="${p#\"}"; p="${p%\"}"
    p="${p//\\/}"
    printf '%s' "$p"
}

# ---------- 挂载检测 ----------
volume_root() {
    case "$1" in
        /Volumes/*) local rest="${1#/Volumes/}"; echo "/Volumes/${rest%%/*}" ;;
        *)          echo "" ;;
    esac
}

check_mounts() {
    local p root missing
    while true; do
        missing=""
        for p in "$GLOBAL_APP" "$CN_APP" "$GLOBAL_WOW" "$CN_WOW"; do
            root=$(volume_root "$p")
            [ -z "$root" ] && continue
            if ! mount | grep -qF " on $root ("; then
                case " $missing " in *" $root "*) ;; *) missing="$missing $root" ;; esac
            fi
        done
        [ -z "$missing" ] && return 0
        echo ""
        echo "⚠ 外接硬盘未挂载：$missing"
        echo "  请挂载后按 r 重试，按 q 退出。"
        case "$(read_key)" in
            r|R) echo "重新检测..." ;;
            q|Q) exit 1 ;;
        esac
    done
}

# ---------- 设置菜单 ----------
settings_menu() {
    local labels=("外服战网" "国服战网" "外服魔兽世界" "国服魔兽世界") input
    while true; do
        MENU_ITEMS=(
            "外服战网路径：$GLOBAL_APP"
            "国服战网路径：$CN_APP"
            "外服魔兽世界路径：$GLOBAL_WOW"
            "国服魔兽世界路径：$CN_WOW"
            "恢复默认设置"
            "返回"
        )
        clear
        run_menu "设置" || return 0
        case "$MENU_SEL" in
            0|1|2|3)
                echo ""
                echo "请输入${labels[$MENU_SEL]}路径（可把文件夹或 .app 拖入此窗口），回车确认；直接回车保持不变："
                IFS= read -r input
                input=$(clean_path "$input")
                if [ -n "$input" ]; then
                    if [ ! -e "$input" ]; then
                        echo "路径不存在：$input"
                        echo "按任意键返回..."; read -rsn1
                    else
                        case "$MENU_SEL" in
                            0) GLOBAL_APP="$input" ;;
                            1) CN_APP="$input" ;;
                            2) GLOBAL_WOW="$input" ;;
                            3) CN_WOW="$input" ;;
                        esac
                        save_settings
                        echo "已保存。"; sleep 1
                    fi
                fi
                ;;
            4)
                GLOBAL_APP="$DEF_GLOBAL_APP"; CN_APP="$DEF_CN_APP"
                GLOBAL_WOW="$DEF_GLOBAL_WOW"; CN_WOW="$DEF_CN_WOW"
                save_settings
                echo "已恢复默认设置。"; sleep 1
                ;;
            5) return 0 ;;
        esac
    done
}

# ---------- 启动流程 ----------
register_wow() {
    REG_WOW="$WOW" /usr/bin/python3 - <<'PYEOF'
import glob, json, os, re, subprocess, sys, time, urllib.request, urllib.error

AGENT_ROOT = os.environ.get("AGENT_ROOT", "/Users/Shared/Battle.net/Agent")
AGENT_PAT = "Battle.net/Agent/.*Agent.app/Contents/MacOS/Agent"
DEADLINE = int(os.environ.get("AGENT_DEADLINE", "90"))


def agent_sessions():
    # 返回 [(pid, session)]，session 取自进程命令行 --session=N
    pids = subprocess.run(["pgrep", "-f", AGENT_PAT], capture_output=True, text=True).stdout.split()
    res = []
    for pid in pids:
        cmd = subprocess.run(["ps", "-o", "command=", "-p", pid], capture_output=True, text=True).stdout
        m = re.search(r"--session=(\d+)", cmd)
        if m:
            res.append((pid, m.group(1)))
    return res


def port_for(pid):
    out = subprocess.run(["lsof", "-nP", "-a", "-p", pid, "-iTCP", "-sTCP:LISTEN"],
                         capture_output=True, text=True).stdout
    m = re.search(r"127\.0\.0\.1:(\d+)", out)
    return m.group(1) if m else None


def token_for(session):
    # 只取与该会话 session 同一个 JSON 块中的 authorization，避免串到旧会话
    logs = sorted(glob.glob(os.path.join(AGENT_ROOT, "Agent.*", "Logs", "Agent-*.log")),
                  key=os.path.getmtime, reverse=True)
    pat = re.compile(r'"authorization": "(\d+)",[^{}]*?"session": "%s"' % re.escape(session))
    for f in logs:
        with open(f, encoding="utf-8", errors="replace") as fh:
            found = pat.findall(fh.read())
        if found:
            return found[-1]   # 同一会话的 token 可能轮换，取日志中最新的一个
    return None


def make_call(port, tok):
    base = f"http://127.0.0.1:{port}"

    def call(method, path, body=None):
        data = json.dumps(body).encode() if body is not None else None
        r = urllib.request.Request(base + path, data=data, method=method,
                                   headers={"Authorization": tok, "Content-Type": "application/json"})
        with urllib.request.urlopen(r, timeout=15) as resp:
            return json.loads(resp.read().decode())
    return call


def main():
    wow = os.environ["REG_WOW"]
    reg_body = {"install_dir": wow, "uid": "wowf", "product_code": "wowf"}
    deadline = time.time() + DEADLINE
    last = "Agent 未运行"
    call = None
    while time.time() < deadline:
        try:
            sess = agent_sessions()
            if sess:
                pid, session = sess[-1]
                port, tok = port_for(pid), token_for(session)
                if port and tok:
                    call = make_call(port, tok)
                    call("POST", "/register", reg_body)
                    got = call("GET", "/game/wowf").get("install_dir")
                    if got == wow:
                        break
                    last = f"注册后校验不一致: 期望 {wow}，实际 {got}"
                else:
                    last = "端口或 token 未就绪"
        except Exception as e:
            last = f"接口调用失败: {e}"
        time.sleep(1)
    else:
        print("FAIL: " + last)
        sys.exit(1)

    print("OK: 已注册 WoW 路径: " + wow)
    # 复核：Agent 可能用缓存值覆盖，连续检查 3 次，发现漂移则重新注册
    for _ in range(3):
        time.sleep(3)
        try:
            if call("GET", "/game/wowf").get("install_dir") != wow:
                call("POST", "/register", reg_body)
                print("WARN: 检测到路径被覆盖，已重新注册")
        except Exception as e:
            print(f"WARN: 复核失败: {e}")
    sys.exit(0)


if __name__ == "__main__":
    main()

PYEOF
}

launch_battlenet() {
    local REGION="$1" APP WOW p
    if [ "$REGION" = "global" ]; then APP="$GLOBAL_APP"; WOW="$GLOBAL_WOW"
    else APP="$CN_APP"; WOW="$CN_WOW"; fi

    for p in "$APP" "$WOW"; do
        [ -e "$p" ] || wait_space "错误：路径不存在：$p" 1
    done

    local GLOBAL_PAT="Battle.net.app/Contents/MacOS/Battle.net"
    local CN_PAT="Battle.net_CN.app/Contents/MacOS/Battle.net"
    # Agent 是两个战网共享的后台进程，会缓存 WoW 安装路径，必须一并退出
    local AGENT_PAT="Battle.net/Agent/.*Agent.app/Contents/MacOS/Agent"
    is_running() {
        pgrep -f "$GLOBAL_PAT" >/dev/null 2>&1 || pgrep -f "$CN_PAT" >/dev/null 2>&1 || pgrep -f "$AGENT_PAT" >/dev/null 2>&1
    }

    if is_running; then
        echo "正在退出已运行的战网..."
        osascript -e 'tell application "Battle.net" to quit' >/dev/null 2>&1
        osascript -e 'tell application "Battle.net_CN" to quit' >/dev/null 2>&1
        for _ in $(seq 1 60); do is_running || break; sleep 0.5; done
        if pgrep -f "$AGENT_PAT" >/dev/null 2>&1; then
            pkill -TERM -f "$AGENT_PAT" >/dev/null 2>&1
            for _ in $(seq 1 20); do pgrep -f "$AGENT_PAT" >/dev/null 2>&1 || break; sleep 0.5; done
        fi
        if is_running; then
            wait_space "战网或 Agent 未能退出，已中止，配置未修改。请手动退出战网后重试。" 1
        fi
        sleep 2
    fi

    # 修改共享配置中的 WoW 路径（保留其余字段，改前备份）
    if [ ! -f "$BNET_CONFIG" ]; then
        wait_space "未找到战网配置文件：$BNET_CONFIG（请先正常启动一次战网）" 1
    fi
    mkdir -p "$BACKUP_DIR"
    cp "$BNET_CONFIG" "$BACKUP_DIR/Battle.net.config.$(date +%Y%m%d_%H%M%S).bak"
    CFG_PATH="$BNET_CONFIG" CFG_WOW="$WOW" /usr/bin/python3 - <<'PYEOF'
import json, os
path, wow = os.environ["CFG_PATH"], os.environ["CFG_WOW"]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
games = data.setdefault("Games", {})
for key in ("wow", "wow_classic", "wow_classic_era", "wow_classic_titan"):
    games.setdefault(key, {})["InstallPath"] = wow
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=4, ensure_ascii=False)
PYEOF

    open -a "$APP"
    echo "已启动: $APP"
    echo "正在通过 Agent 注册 WoW 路径..."
    register_wow || wait_space "注册 WoW 路径失败，请在战网中手动确认路径。" 1

    # 界面启动时读取路径早于注册，需正常退出界面（保留 Agent）后重新打开，使其读取已注册的路径
    echo "重启战网界面以刷新路径显示..."
    APP_NAME=$(basename "$APP" .app)
    osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1
    for _ in $(seq 1 40); do
        pgrep -f "$APP/Contents/MacOS/Battle.net$" >/dev/null 2>&1 || break
        sleep 0.5
    done
    sleep 2
    open -a "$APP"
    echo "已重新打开: $APP"
    register_wow || wait_space "重新注册 WoW 路径失败，请在战网中手动确认路径。" 1
    wait_space "战网已启动，WoW 路径已注册。" 0
}

# ---------- 主流程 ----------
load_settings
check_mounts

while true; do
    clear
    MENU_ITEMS=("启动外服战网" "启动国服战网" "设置" "取消启动")
    run_menu "战网启动器 v2.0.2" || { echo "已取消。"; exit 0; }
    case "$MENU_SEL" in
        0) launch_battlenet global ;;
        1) launch_battlenet cn ;;
        2) settings_menu ;;
        3) echo "已取消。"; exit 0 ;;
    esac
done
