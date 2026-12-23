# sbx-up shortcuts for the host's fish shell. Copy the whole file into ~/.config/fish/config.fish
# (copy, don't source: this repo is mounted into sandboxes). Picking some: se, spp and snet need
# the helpers __sbx_project, __sbx_all and __sbx_pick too.
#   sa [-r] [AGENT]   sbx-up all for this project (sa -r rebuilds, sa claude starts claude)
#   sr [-n]           rebuild every open sandbox tab (sbx-up rebuild-open)
#   sup [-n]          brew upgrade sbx, then reattach every tab (sbx-up reopen)
#   se [CMD...]       shell (or a command) in this project's existing sandbox; prefers <project>-all
#   spp PORT...       publish ports of this project's sandbox (prefers <project>-all), e.g. spp 8080
#   snet HOST...      allow network hosts for this project's sandbox only, e.g. snet pypi.org
function sa  --description 'sbx-up all (sa -r rebuilds, sa claude starts claude in it)'
    set -l flags
    while set -q argv[1]; and string match -qr -- '^(-[a-z]|--help)$' $argv[1]
        set -a flags $argv[1]; set -e argv[1]
        # -m takes a path
        if test "$flags[-1]" = -m; and set -q argv[1]
            set -a flags $argv[1]; set -e argv[1]
        end
    end
    sbx-up $flags all $argv
end
function sr  --description 'sbx-up rebuild-open (sr -n dry-runs)'
    sbx-up $argv rebuild-open
end
function sup --description 'update sbx and reattach every open sandbox tab (sup -n dry-runs)'
    sbx-up $argv reopen -- brew upgrade sbx
end
function __sbx_project
    # The main checkout, also from a worktree in .worktrees/<name>; outside git, the current dir.
    set -l dir (git rev-parse --path-format=absolute --git-common-dir 2>/dev/null | string replace -rf '/\.git$' '')
    test -n "$dir"; and echo "$dir"; or pwd -P
end
function __sbx_all
    set -l dir (__sbx_project)
    # Same name as sbx-up's slug: lowercase, other characters to -, no leading/double/trailing -.
    set -l name (basename $dir | string lower | string replace -ra '[^a-z0-9.-]' - \
        | string replace -r '^[^a-z0-9]*' '' | string replace -ra -- '-{2,}' - | string replace -r -- '-$' '')
    test -n "$name"; or set name project
    if string match -qr '^sealed(-|$)' -- $name
        set name project-$name
    end
    echo $name-all
end
# This project's sandbox: <project>-all if it exists, else the only other one for this folder.
# Prints its name; with none or several, explains and fails. HINT is the command to run instead.
# Example: set -l name (__sbx_pick 'sbx exec -it NAME bash -l'); or return 1
function __sbx_pick
    set -l dir (__sbx_project)
    set -l preferred (__sbx_all)
    set -l listing (sbx ls --json | string collect)
    test $pipestatus[1] -eq 0; or return 1
    set -l names (echo "$listing" | jq -r --arg dir "$dir" '.[] | select(.workspaces[0] == $dir and (.name | startswith("work--") | not)) | .name')
    or return 1
    if contains -- "$preferred" $names
        echo $preferred
    else if test (count $names) -eq 1
        echo $names[1]
    else if test (count $names) -eq 0
        echo "No sandbox for $dir. Run sa to start one." >&2
        return 1
    else
        echo "Multiple sandboxes for $dir. Choose one with $argv[1]" >&2
        printf '  %s\n' $names >&2
        return 1
    end
end
# Example: se git status
function se --description 'open an existing sandbox for this project'
    set -l name (__sbx_pick 'sbx exec -it NAME bash -l'); or return 1
    test (count $argv) -gt 0; or set argv bash -l
    set -l flags -i
    isatty stdin; and isatty stdout; and set flags -it
    sbx exec $flags $name $argv
end
# Example: spp 8080 3000:3000
function spp --description "publish ports of this project's sandbox (prefers <project>-all), e.g. spp 8080"
    set -l name (__sbx_pick "sbx port publish NAME $argv"); or return 1
    sbx port publish $name $argv
end
# Example: snet pypi.org files.pythonhosted.org
function snet --description "allow network hosts for this project's sandbox only, e.g. snet pypi.org"
    if test (count $argv) -eq 0
        echo "Usage: snet HOST... (like pypi.org, *.example.com or example.com:443)" >&2
        return 1
    end
    set -l hosts (string join , $argv)
    set -l name (__sbx_pick "sbx policy allow network --sandbox NAME $hosts"); or return 1
    sbx policy allow network --sandbox $name $hosts
end
