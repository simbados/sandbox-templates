# Installed by scripts/install-host.py as ~/.config/fish/functions/rr.fish.
# The projects come from ~/.config/rex/init.lua; nothing to maintain here.
#   rr        rebuild every sandbox, then open every project in its layout
#   rr open   only open them, for example after a restart of the Mac
# Run it in a Rex tab that is not in a project session: it closes those first.
function rr --description 'rebuild all sandboxes and open all projects (rr open: only open)'
    if test (count $argv) -gt 1; or not contains -- "$argv[1]" '' open
        echo 'Usage: rr [open]' >&2
        return 2
    end
    set -l not_rebuilt
    set -l not_opened

    set -l file (mktemp); or return 1
    rex do export_projects file=$file
    set -l projects (cat $file)
    rm -f $file
    if not set -q projects[1]
        echo 'No projects from Rex: run rex config check' >&2
        return 1
    end

    # Also for `rr open`: after a restart Rex brings the sessions back as empty shells.
    rex do close_projects; or return 1

    if test "$argv[1]" != open
        for line in $projects
            set -l p (string split \t -- $line) # name, kit, path, mount
            set -l flags -b -y
            # A rebuild without -m would drop the mount.
            test -n "$p[4]"; and set -a flags -m $p[4]
            sbx-up $flags $p[2] $p[3]; or set -a not_rebuilt $p[1]
        end
    end

    for line in $projects
        set -l name (string split -f 1 \t -- $line)
        # A failed rebuild can leave a half-built sandbox: read its message before opening it.
        contains -- $name $not_rebuilt; and continue
        rex do open_named project=$name; or set -a not_opened $name
    end

    set -q not_rebuilt[1]; and echo "Not rebuilt or opened: $not_rebuilt (fix as described above, then: rex do open_named project=NAME)" >&2
    set -q not_opened[1]; and echo "Not opened: $not_opened (see the messages above)" >&2
    not set -q not_rebuilt[1]; and not set -q not_opened[1]
end
