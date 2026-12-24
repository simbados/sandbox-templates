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
    set -l exported $status
    set -l projects (cat $file)
    rm -f $file
    # Stop before anything is closed: a complete list ends with the line "end".
    if test $exported -ne 0; or test "$projects[-1]" != end
        echo 'Rex could not export the projects, nothing was closed: run rex config check, then rex config reload' >&2
        return 1
    end
    set -e projects[-1]
    if not set -q projects[1]
        echo 'No projects from Rex: run rex config check' >&2
        return 1
    end

    # Also for `rr open`: after a restart Rex brings the sessions back as empty shells.
    rex do close_projects; or return 1

    if test "$argv[1]" != open
        set -l state $XDG_STATE_HOME
        test -n "$state"; or set state $HOME/.local/state
        for line in $projects
            set -l p (string split \t -- $line) # name, kit, path, mount, sandbox
            set -l flags -b -y
            set -l addons
            set -l seen
            # A rebuild drops every mount and +addon it isn't given: pass on the one from init.lua
            # and those sbx-up recorded for this sandbox (as sr does).
            if test -n "$p[4]"
                set -a flags -m $p[4]
                set seen (string replace -r '/*(:r[ow])?$' '' -- $p[4])
            end
            if test -f $state/sbx-up/mounts/$p[5]
                for mount in (cat $state/sbx-up/mounts/$p[5]) # /p:ro, or /p for read-write
                    test -n "$mount"; or continue
                    contains -- (string replace -r ':ro$' '' -- $mount) $seen; and continue
                    string match -q '*:ro' -- $mount; or set mount $mount:rw
                    set -a flags -m $mount
                end
            end
            if test -f $state/sbx-up/addons/$p[5]
                # "brain" was asked for with +brain; "brain config" comes from the config again.
                set addons (string replace -rf '^(\S+)\s*$' '+$1' <$state/sbx-up/addons/$p[5])
            end
            sbx-up $flags $p[2] $addons $p[3]
            set -l code $status
            if test $code -eq 130
                echo 'Stopped. The project sessions are closed: rr open opens them again' >&2
                return 130
            end
            test $code -eq 0; or set -a not_rebuilt $p[1]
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
