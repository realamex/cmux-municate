#!/usr/bin/env bash
# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.
set -euo pipefail

skills=0 ui=0 hooks=0 grok_hooks=0 config=0 all=0 uninstall=0
for arg in "$@"; do
    case "$arg" in
        --install-skills) skills=1;;
        --install-opencode-ui) ui=1;;
        --install-agy-hooks) hooks=1;;
        --install-grok-hooks) grok_hooks=1;;
        --init-config) config=1;;
        --all) all=1;;
        --uninstall) uninstall=1;;
        -h|--help) echo 'Usage: ./install.sh [--install-skills] [--install-opencode-ui] [--install-agy-hooks] [--install-grok-hooks] [--init-config] [--all | --uninstall]'; exit 0;;
        *) echo "install.sh: unknown option '$arg'" >&2; exit 2;;
    esac
done
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
cli="$HOME/.local/bin/cmux-municate"
plugin="$config_home/opencode/tui-plugins/cmux-municate-ui"
hooks_file="$HOME/.gemini/config/hooks.json"
grok_hooks_file="$HOME/.grok/hooks/cmux-municate.json"
skill_homes=("$HOME/.claude" "$HOME/.gemini" "$config_home/opencode" "$HOME/.agents")

link_owned() {
    local target="$1" link="$2"
    if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
        if [ "$uninstall" -eq 1 ]; then rm "$link"; fi
        return
    fi
    [ "$uninstall" -eq 0 ] || return 0
    if [ -e "$link" ] || [ -L "$link" ]; then
        echo "install.sh: refusing to replace $link" >&2
        return 1
    fi
    mkdir -p "${link%/*}"
    ln -s "$target" "$link"
}

update_hooks() (
    local input=/dev/null tmp
    if [ -f "$hooks_file" ]; then input="$hooks_file"; elif [ "$uninstall" -eq 1 ]; then exit 0; fi
    mkdir -p "${hooks_file%/*}"
    tmp="$(mktemp "${hooks_file%/*}/.hooks.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT
    jq -es --argjson uninstall "$uninstall" '
        if length == 0 then {} elif length == 1 and (.[0] | type == "object") then .[0] else error("expected a hooks object") end |
        if $uninstall == 1 then del(."cmux-municate") else
            ."cmux-municate" = (["SessionStart","PreInvocation","Notification","Stop","turn-completion","SessionEnd"] |
                map({key:.,value:[{type:"command",timeout:3,command:("cmux-municate deliver --agy-hook " + .)}]}) | from_entries)
        end
    ' "$input" > "$tmp"
    if ! cmp -s "$tmp" "$hooks_file"; then mv "$tmp" "$hooks_file"; fi
)

update_grok_hooks() (
    if [ "$uninstall" -eq 1 ]; then rm -f "$grok_hooks_file"; exit; fi
    local tmp
    mkdir -p "${grok_hooks_file%/*}"
    tmp="$(mktemp "${grok_hooks_file%/*}/.cmux-municate.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT
    jq -n '{hooks: (["SessionStart","UserPromptSubmit","PreToolUse","Notification","Stop","StopCancelled","StopFailure","SessionEnd"] |
        map({key:.,value:[{hooks:[{type:"command",timeout:3,command:("cmux-municate deliver --grok-hook " + .)}]}]}) | from_entries)}' > "$tmp"
    if ! cmp -s "$tmp" "$grok_hooks_file"; then mv -f "$tmp" "$grok_hooks_file"; fi
)

command -v jq >/dev/null || { echo 'install.sh: missing jq' >&2; exit 1; }
if [ "$uninstall" -eq 1 ]; then
    [ "$((skills + ui + hooks + grok_hooks + config + all))" -eq 0 ] || exit 2
    skills=1 ui=1 hooks=1 grok_hooks=1
else
    command -v cmux >/dev/null || { echo 'install.sh: missing cmux' >&2; exit 1; }
    if [ "$all" -eq 1 ]; then
        skills=1 config=1
        if [ -d "$config_home/opencode" ]; then ui=1; fi
        if [ -d "$HOME/.gemini" ]; then hooks=1; fi
        if [ -d "$HOME/.grok" ]; then grok_hooks=1; fi
    fi
fi
link_owned "$repo/bin/cmux-municate" "$cli"
if [ "$skills" -eq 1 ]; then
    for dir in "${skill_homes[@]}"; do
        [ ! -d "$dir" ] || link_owned "$repo/skills/cmux-municate" "$dir/skills/cmux-municate"
    done
fi
if [ "$ui" -eq 1 ]; then
    link_owned "$repo/integrations/opencode-tui/cmux-municate-ui" "$plugin"
    if [ "$uninstall" -eq 0 ]; then
        echo 'OpenCode cli.json: set "tabs": { "mode": "on" } and append "./tui-plugins/cmux-municate-ui" to plugins.'
    fi
fi
if [ "$hooks" -eq 1 ]; then update_hooks; fi
if [ "$grok_hooks" -eq 1 ]; then update_grok_hooks; fi
if [ "$config" -eq 1 ]; then
    file="${CMUX_MUNICATE_CONFIG_FILE:-$config_home/cmux-municate/config.json}"
    mkdir -p "$(dirname -- "$file")"
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        (set -C; cat "$repo/examples/config.json" > "$file")
    fi
fi
