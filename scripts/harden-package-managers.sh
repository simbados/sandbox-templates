#!/bin/sh
# harden-package-managers.sh - apply shell-base's package-manager supply-chain hardening to
# images or containers that are not built FROM shell-base.
#
# Mirrors the hardening presets in shell-base/shell-base.dockerfile and shell-base/mise.toml:
#   - npm / yarn env presets in /etc/profile.d/99-harden-package-managers.sh
#     (and /etc/fish/conf.d/99-harden-package-managers.fish when /etc/fish exists)
#   - user-level release-age and supply-chain configs for:
#       npm   (~/.npmrc)
#       pnpm  (~/.config/pnpm/config.yaml)
#       uv    (~/.config/uv/uv.toml)
#       pip   (~/.config/pip/pip.conf)
#       cargo (~/.cargo/config.toml)
#       yarn  (~/.yarnrc.yml)
#       bun   (~/.bunfig.toml)
#       mise  (~/.config/mise/config.toml)
#   - apt hardening (when /etc/apt and apt-config exist):
#       Acquire::Retries "0"; in /etc/apt/apt.conf.d/99-no-retries
#       require ca-certificates and switch apt sources from http:// to https:// (fail-closed)
#
# Note on Dockerfiles: a RUN step cannot set Docker image ENV metadata. This script writes
# /etc/profile.d/99-harden-package-managers.sh for login shells and ~/.npmrc for npm, but for
# non-login / non-interactive processes to also inherit NPM_CONFIG_* and YARN_ENABLE_SCRIPTS
# (so a project's .npmrc or .yarnrc.yml cannot loosen them), copy the ENV block printed by
# `--print-env` into your Dockerfile.
#
# Usage:
#   # Inside a Dockerfile (running as root, hardening a non-root user):
#   COPY scripts/harden-package-managers.sh /tmp/harden-package-managers.sh
#   RUN /tmp/harden-package-managers.sh --user node && rm /tmp/harden-package-managers.sh
#
#   # Inside a Dockerfile or container as the target user (with passwordless sudo):
#   ./scripts/harden-package-managers.sh
#
#   # Without root/sudo (user-level configs only):
#   ./scripts/harden-package-managers.sh --user-only
#
#   # Print the Dockerfile ENV snippet:
#   ./scripts/harden-package-managers.sh --print-env
set -eu

MIN_AGE_DAYS=7
TARGET_USER=""
TARGET_HOME=""
SKIP_APT=0
SKIP_APT_HTTPS=0
SKIP_PROFILE=0
PRINT_ENV=0

usage() {
  cat <<'EOF'
Usage: harden-package-managers.sh [OPTIONS]

Apply the package-manager hardening steps from shell-base/shell-base.dockerfile
(and shell-base/mise.toml) to an image or container.

Options:
  --user USER          Write user-level configs to USER's home as USER
  --home DIR           Write user-level configs to DIR instead of $HOME
  --min-age-days N     Minimum release age in days (positive integer, default: 7)
  --user-only          Only write user-level configs (skip /etc/profile.d and apt)
  --skip-apt           Skip all apt hardening
  --skip-apt-https     Disable apt retries, but do not rewrite apt sources to https://
  --skip-profile       Skip writing /etc/profile.d (and /etc/fish/conf.d) env files
  --print-env          Print the Dockerfile ENV block for npm/yarn and exit
  -h, --help           Show this help
EOF
}

log() {
  printf '[harden-package-managers] %s\n' "$*"
}

die() {
  printf '[harden-package-managers] error: %s\n' "$*" >&2
  exit 1
}

# Print the Dockerfile ENV instruction matching shell-base/shell-base.dockerfile.
print_dockerfile_env() {
  cat <<EOF
ENV NPM_CONFIG_MIN_RELEASE_AGE=${MIN_AGE_DAYS} \\
    NPM_CONFIG_IGNORE_SCRIPTS=true \\
    NPM_CONFIG_UPDATE_NOTIFIER=false \\
    NPM_CONFIG_ALLOW_GIT=root \\
    NPM_CONFIG_ALLOW_DIRECTORY=root \\
    NPM_CONFIG_ALLOW_FILE=root \\
    NPM_CONFIG_ALLOW_REMOTE=root \\
    YARN_ENABLE_SCRIPTS=false
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --user)
      [ "$#" -ge 2 ] || die "--user requires an argument"
      TARGET_USER="$2"
      shift 2
      ;;
    --home)
      [ "$#" -ge 2 ] || die "--home requires an argument"
      TARGET_HOME="$2"
      shift 2
      ;;
    --min-age-days)
      [ "$#" -ge 2 ] || die "--min-age-days requires an argument"
      MIN_AGE_DAYS="$2"
      shift 2
      ;;
    --user-only)
      SKIP_APT=1
      SKIP_PROFILE=1
      shift
      ;;
    --skip-apt)
      SKIP_APT=1
      shift
      ;;
    --skip-apt-https)
      SKIP_APT_HTTPS=1
      shift
      ;;
    --skip-profile)
      SKIP_PROFILE=1
      shift
      ;;
    --print-env)
      PRINT_ENV=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (use --help for usage)"
      ;;
  esac
done

case "$MIN_AGE_DAYS" in
  ''|*[!0-9]*|0*)
    die "--min-age-days must be a positive integer (got: $MIN_AGE_DAYS)"
    ;;
esac

if [ "$PRINT_ENV" -eq 1 ]; then
  print_dockerfile_env
  exit 0
fi

PNPM_MIN_AGE_MINUTES=$((MIN_AGE_DAYS * 1440))
BUN_MIN_AGE_SECONDS=$((MIN_AGE_DAYS * 86400))
if [ "$MIN_AGE_DAYS" -lt 3 ]; then
  MISE_SELF_UPDATE_DAYS="$MIN_AGE_DAYS"
else
  MISE_SELF_UPDATE_DAYS=3
fi

WORK_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT INT TERM

# Execute a command as root (directly if already root, otherwise via sudo).
run_as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "root or sudo is required for system-level changes (or pass --user-only)"
  fi
}

# Look up a user's passwd entry as "uid:gid:home".
#   lookup_user agent  =>  1000:1000:/home/agent
lookup_user() {
  _u="$1"
  if command -v getent >/dev/null 2>&1; then
    _entry="$(getent passwd "$_u" || true)"
  else
    _entry="$(awk -F: -v u="$_u" '$1 == u { print; exit }' /etc/passwd 2>/dev/null || true)"
  fi
  [ -n "$_entry" ] || die "user not found: $_u"
  printf '%s\n' "$_entry" | awk -F: '{ printf "%s:%s:%s\n", $3, $4, $6 }'
}

TARGET_UID=""
TARGET_GID=""
TARGET_SWITCH_USER=0
USE_CURRENT_ENV_PATHS=1

if [ -n "$TARGET_USER" ]; then
  USE_CURRENT_ENV_PATHS=0
  _user_info="$(lookup_user "$TARGET_USER")"
  TARGET_UID="${_user_info%%:*}"
  _rest="${_user_info#*:}"
  TARGET_GID="${_rest%%:*}"
  _passwd_home="${_rest#*:}"
  if [ -z "$TARGET_HOME" ]; then
    TARGET_HOME="$_passwd_home"
  fi
  if [ "$TARGET_UID" != "$(id -u)" ]; then
    TARGET_SWITCH_USER=1
  fi
elif [ -n "$TARGET_HOME" ]; then
  USE_CURRENT_ENV_PATHS=0
  if [ "$(id -u)" -eq 0 ] && [ -d "$TARGET_HOME" ] && command -v stat >/dev/null 2>&1; then
    _home_uid="$(stat -c %u "$TARGET_HOME" 2>/dev/null || true)"
    if [ -n "$_home_uid" ] && [ "$_home_uid" != "0" ]; then
      die "$TARGET_HOME is owned by non-root uid $_home_uid; pass --user USER so configs are written with that user's privileges"
    fi
  fi
else
  [ -n "${HOME:-}" ] || die "HOME is not set; pass --home DIR or --user USER"
  TARGET_HOME="$HOME"
fi

[ -n "$TARGET_HOME" ] || die "could not determine target home directory"

if [ "$USE_CURRENT_ENV_PATHS" -eq 1 ]; then
  CONFIG_HOME="${XDG_CONFIG_HOME:-$TARGET_HOME/.config}"
  CARGO_DIR="${CARGO_HOME:-$TARGET_HOME/.cargo}"
else
  CONFIG_HOME="$TARGET_HOME/.config"
  CARGO_DIR="$TARGET_HOME/.cargo"
fi

# Shell-quote an arbitrary string for POSIX sh -c (used by the su fallback).
sh_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Execute a single file operation as TARGET_USER when TARGET_SWITCH_USER=1 so the kernel
# enforces TARGET_USER's permissions (preventing privileged symlink traversal) and newly
# created files/directories are owned by TARGET_USER automatically.
#   run_target_op write-file /home/node/.npmrc < "$tmp"
run_target_op() {
  _op="$1"
  _path="$2"

  if [ "$TARGET_SWITCH_USER" -eq 0 ]; then
    case "$_op" in
      test-f)     test -f "$_path" ;;
      cat-file)   cat "$_path" ;;
      mkdir-p)    mkdir -p "$_path" ;;
      write-file) cat > "$_path" ;;
      *)          die "internal error: unknown op $_op" ;;
    esac
    return $?
  fi

  if [ "$(id -u)" -eq 0 ]; then
    if command -v setpriv >/dev/null 2>&1; then
      case "$_op" in
        test-f)     setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --init-groups -- test -f "$_path" ;;
        cat-file)   setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --init-groups -- cat "$_path" ;;
        mkdir-p)    setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --init-groups -- mkdir -p "$_path" ;;
        write-file) setpriv --reuid="$TARGET_UID" --regid="$TARGET_GID" --init-groups -- sh -c 'cat > "$1"' sh "$_path" ;;
        *)          die "internal error: unknown op $_op" ;;
      esac
    elif command -v sudo >/dev/null 2>&1; then
      case "$_op" in
        test-f)     sudo -u "$TARGET_USER" -- test -f "$_path" ;;
        cat-file)   sudo -u "$TARGET_USER" -- cat "$_path" ;;
        mkdir-p)    sudo -u "$TARGET_USER" -- mkdir -p "$_path" ;;
        write-file) sudo -u "$TARGET_USER" -- sh -c 'cat > "$1"' sh "$_path" ;;
        *)          die "internal error: unknown op $_op" ;;
      esac
    elif command -v su >/dev/null 2>&1; then
      _qpath="$(sh_quote "$_path")"
      case "$_op" in
        test-f)     su -s /bin/sh "$TARGET_USER" -c "test -f $_qpath" ;;
        cat-file)   su -s /bin/sh "$TARGET_USER" -c "cat $_qpath" ;;
        mkdir-p)    su -s /bin/sh "$TARGET_USER" -c "mkdir -p $_qpath" ;;
        write-file) su -s /bin/sh "$TARGET_USER" -c "cat > $_qpath" ;;
        *)          die "internal error: unknown op $_op" ;;
      esac
    else
      die "need setpriv, sudo, or su to write user configs as $TARGET_USER"
    fi
  elif command -v sudo >/dev/null 2>&1; then
    case "$_op" in
      test-f)     sudo -u "$TARGET_USER" -- test -f "$_path" ;;
      cat-file)   sudo -u "$TARGET_USER" -- cat "$_path" ;;
      mkdir-p)    sudo -u "$TARGET_USER" -- mkdir -p "$_path" ;;
      write-file) sudo -u "$TARGET_USER" -- sh -c 'cat > "$1"' sh "$_path" ;;
      *)          die "internal error: unknown op $_op" ;;
    esac
  else
    die "root or sudo is required to write user configs as $TARGET_USER"
  fi
}

ensure_user_dir() {
  run_target_op mkdir-p "$1"
}

user_file_exists() {
  run_target_op test-f "$1"
}

read_user_file() {
  run_target_op cat-file "$1"
}

# Write stdin to a user config file, creating parent dirs and preserving existing
# file permissions on already existing files.
#   write_user_file /home/agent/.npmrc < content
write_user_file() {
  _dest="$1"
  _tmp="$WORK_DIR/user-file"
  cat > "$_tmp"
  ensure_user_dir "$(dirname "$_dest")"
  run_target_op write-file "$_dest" < "$_tmp"
  rm -f "$_tmp"
}

# Write stdin to a root-owned system file with the given mode.
#   write_root_file /etc/apt/apt.conf.d/99-no-retries 0644 < content
write_root_file() {
  _dest="$1"
  _mode="$2"
  _tmp="$WORK_DIR/root-file"
  cat > "$_tmp"
  run_as_root mkdir -p "$(dirname "$_dest")"
  run_as_root tee "$_dest" >/dev/null < "$_tmp"
  run_as_root chmod "$_mode" "$_dest"
  rm -f "$_tmp"
}

# Idempotently set a flat key/value pair in an existing key<delim>value file
# (e.g. .npmrc with delim="=" sep="=", or YAML with delim=":" sep=": ").
#   set_flat_kv /home/agent/.npmrc min-release-age "=" "=" 7
set_flat_kv() {
  _file="$1"
  _key="$2"
  _delim="$3"
  _sep="$4"
  _val="$5"
  _in="$WORK_DIR/kv-in"
  _out="$WORK_DIR/kv-out"

  if user_file_exists "$_file"; then
    read_user_file "$_file" > "$_in"
  else
    : > "$_in"
  fi

  awk -v key="$_key" -v delim="$_delim" -v sep="$_sep" -v val="$_val" '
    BEGIN { done = 0 }
    {
      # For YAML (delim ":"), only match top-level (unindented) keys so nested mappings
      # are never rewritten at column 0.
      if (delim == ":" && (substr($0, 1, 1) == " " || substr($0, 1, 1) == "\t")) {
        print
        next
      }
      t = $0
      sub(/^[ \t]+/, "", t)
      if (substr(t, 1, 1) != "#" && substr(t, 1, 1) != ";") {
        pos = index(t, delim)
        if (pos > 0) {
          lhs = substr(t, 1, pos - 1)
          sub(/[ \t]+$/, "", lhs)
          if (lhs == key) {
            if (!done) {
              print key sep val
              done = 1
            }
            next
          }
        }
      }
      print
    }
    END {
      if (!done) {
        print key sep val
      }
    }
  ' "$_in" > "$_out"

  write_user_file "$_file" < "$_out"
  rm -f "$_in" "$_out"
}

# Idempotently set a top-level key = value in a TOML file, inserting before the
# first [table] header so the key stays at the document root.
#   set_toml_top_kv /home/agent/.config/uv/uv.toml exclude-newer '"7 days"'
set_toml_top_kv() {
  _file="$1"
  _key="$2"
  _val="$3"
  _in="$WORK_DIR/toml-in"
  _out="$WORK_DIR/toml-out"

  if user_file_exists "$_file"; then
    read_user_file "$_file" > "$_in"
  else
    : > "$_in"
  fi

  awk -v key="$_key" -v val="$_val" '
    BEGIN { in_top = 1; done = 0; blanks = ""; has_blanks = 0 }
    {
      t = $0
      sub(/^[ \t]+/, "", t)
      if (in_top && substr(t, 1, 1) == "[") {
        if (!done) {
          print key " = " val
          done = 1
        }
        if (has_blanks) {
          printf "%s", blanks
          blanks = ""
          has_blanks = 0
        }
        in_top = 0
        print
        next
      }
      if (in_top) {
        if (t == "") {
          blanks = blanks $0 "\n"
          has_blanks = 1
          next
        }
        if (has_blanks) {
          printf "%s", blanks
          blanks = ""
          has_blanks = 0
        }
        if (substr(t, 1, 1) != "#") {
          pos = index(t, "=")
          if (pos > 0) {
            lhs = substr(t, 1, pos - 1)
            sub(/[ \t]+$/, "", lhs)
            if (lhs == key) {
              if (!done) {
                print key " = " val
                done = 1
              }
              next
            }
          }
        }
      }
      print
    }
    END {
      if (in_top) {
        if (!done) {
          print key " = " val
        }
        if (has_blanks) {
          printf "%s", blanks
        }
      }
    }
  ' "$_in" > "$_out"

  write_user_file "$_file" < "$_out"
  rm -f "$_in" "$_out"
}

# Idempotently set key = value inside [section] of an INI or TOML file.
# Preserves all other sections, keys, and comments.
#   set_section_kv /home/agent/.cargo/config.toml registry global-min-publish-age '"7 days"'
set_section_kv() {
  _file="$1"
  _sec="$2"
  _key="$3"
  _val="$4"
  _in="$WORK_DIR/sec-in"
  _out="$WORK_DIR/sec-out"

  if user_file_exists "$_file"; then
    read_user_file "$_file" > "$_in"
  else
    : > "$_in"
  fi

  awk -v sec="$_sec" -v key="$_key" -v val="$_val" '
    BEGIN {
      in_sec = 0
      sec_found = 0
      key_done = 0
      blanks = ""
      has_blanks = 0
      last_non_blank = 0
    }
    {
      t = $0
      sub(/^[ \t]+/, "", t)
      last_non_blank = (t != "")

      if (substr(t, 1, 1) == "[") {
        if (in_sec) {
          if (!key_done) {
            print key " = " val
            key_done = 1
          }
          if (has_blanks) {
            printf "%s", blanks
            blanks = ""
            has_blanks = 0
          }
          in_sec = 0
        }
        if (substr(t, 1, 2) != "[[") {
          h = t
          sub(/^\[[ \t]*/, "", h)
          sub(/[ \t]*\][ \t]*([#;].*)?$/, "", h)
          if (h == sec) {
            in_sec = 1
            sec_found = 1
          }
        }
        print
        next
      }

      if (in_sec) {
        if (t == "") {
          blanks = blanks $0 "\n"
          has_blanks = 1
          next
        }
        if (has_blanks) {
          printf "%s", blanks
          blanks = ""
          has_blanks = 0
        }
        if (substr(t, 1, 1) != "#" && substr(t, 1, 1) != ";") {
          pos = index(t, "=")
          if (pos > 0) {
            lhs = substr(t, 1, pos - 1)
            sub(/[ \t]+$/, "", lhs)
            if (lhs == key) {
              if (!key_done) {
                print key " = " val
                key_done = 1
              }
              next
            }
          }
        }
      }
      print
    }
    END {
      if (in_sec) {
        if (!key_done) {
          print key " = " val
        }
        if (has_blanks) {
          printf "%s", blanks
        }
      } else if (!sec_found) {
        if (NR > 0 && last_non_blank) {
          print ""
        }
        print "[" sec "]"
        print key " = " val
      }
    }
  ' "$_in" > "$_out"

  write_user_file "$_file" < "$_out"
  rm -f "$_in" "$_out"
}

# Check whether a TOML/INI file already defines [section].
#   toml_has_section /home/agent/.config/mise/config.toml settings.self_update
toml_has_section() {
  _file="$1"
  _sec="$2"
  user_file_exists "$_file" || return 1
  _in="$WORK_DIR/sec-check"
  read_user_file "$_file" > "$_in"
  _found=0
  if awk -v sec="$_sec" '
    BEGIN { found = 0 }
    {
      t = $0
      sub(/^[ \t]+/, "", t)
      if (substr(t, 1, 1) == "[" && substr(t, 1, 2) != "[[") {
        h = t
        sub(/^\[[ \t]*/, "", h)
        sub(/[ \t]*\][ \t]*([#;].*)?$/, "", h)
        if (h == sec) {
          found = 1
          exit
        }
      }
    }
    END { exit (found ? 0 : 1) }
  ' "$_in"; then
    _found=1
  fi
  rm -f "$_in"
  [ "$_found" -eq 1 ]
}

harden_user_configs() {
  log "writing user-level package manager configs under $TARGET_HOME (min release age: ${MIN_AGE_DAYS}d)"

  # npm (~/.npmrc): preserves any existing unrelated settings.
  _npmrc="$TARGET_HOME/.npmrc"
  set_flat_kv "$_npmrc" "min-release-age" "=" "=" "$MIN_AGE_DAYS"
  set_flat_kv "$_npmrc" "ignore-scripts" "=" "=" "true"
  set_flat_kv "$_npmrc" "update-notifier" "=" "=" "false"
  set_flat_kv "$_npmrc" "allow-git" "=" "=" "root"
  set_flat_kv "$_npmrc" "allow-directory" "=" "=" "root"
  set_flat_kv "$_npmrc" "allow-file" "=" "=" "root"
  set_flat_kv "$_npmrc" "allow-remote" "=" "=" "root"

  # pnpm (~/.config/pnpm/config.yaml): minimumReleaseAge is in minutes.
  _pnpm_cfg="$CONFIG_HOME/pnpm/config.yaml"
  if user_file_exists "$_pnpm_cfg"; then
    set_flat_kv "$_pnpm_cfg" "minimumReleaseAge" ":" ": " "$PNPM_MIN_AGE_MINUTES"
    set_flat_kv "$_pnpm_cfg" "minimumReleaseAgeStrict" ":" ": " "true"
    set_flat_kv "$_pnpm_cfg" "trustPolicy" ":" ": " "no-downgrade"
    set_flat_kv "$_pnpm_cfg" "blockExoticSubdeps" ":" ": " "true"
  else
    write_user_file "$_pnpm_cfg" <<EOF
minimumReleaseAge: ${PNPM_MIN_AGE_MINUTES}

minimumReleaseAgeStrict: true

trustPolicy: no-downgrade

blockExoticSubdeps: true
EOF
  fi

  # uv (~/.config/uv/uv.toml)
  set_toml_top_kv "$CONFIG_HOME/uv/uv.toml" "exclude-newer" "\"${MIN_AGE_DAYS} days\""

  # pip (~/.config/pip/pip.conf; requires pip 26.1+)
  set_section_kv "$CONFIG_HOME/pip/pip.conf" "global" "uploaded-prior-to" "P${MIN_AGE_DAYS}D"

  # cargo ($CARGO_HOME/config.toml, or legacy $CARGO_HOME/config if already present,
  # because Cargo gives extensionless `config` precedence over `config.toml`; requires Rust 1.100+)
  if user_file_exists "$CARGO_DIR/config"; then
    _cargo_cfg="$CARGO_DIR/config"
  else
    _cargo_cfg="$CARGO_DIR/config.toml"
  fi
  set_section_kv "$_cargo_cfg" "registry" "global-min-publish-age" "\"${MIN_AGE_DAYS} days\""

  # yarn (~/.yarnrc.yml; requires Yarn 4.12+ Berry)
  set_flat_kv "$TARGET_HOME/.yarnrc.yml" "npmMinimalAgeGate" ":" ": " "${MIN_AGE_DAYS}d"

  # bun (~/.bunfig.toml; minimumReleaseAge is in seconds, requires Bun 1.3+)
  set_section_kv "$TARGET_HOME/.bunfig.toml" "install" "minimumReleaseAge" "$BUN_MIN_AGE_SECONDS"

  # mise (~/.config/mise/config.toml; mirrors shell-base/mise.toml [settings]).
  # If [settings.self_update] already exists as an explicit table, update it there so we
  # never redefine the table via a dotted key under [settings] (invalid TOML).
  _mise_cfg="$CONFIG_HOME/mise/config.toml"
  set_section_kv "$_mise_cfg" "settings" "minimum_release_age" "\"${MIN_AGE_DAYS}d\""
  if toml_has_section "$_mise_cfg" "settings.self_update"; then
    set_section_kv "$_mise_cfg" "settings.self_update" "minimum_release_age" "\"${MISE_SELF_UPDATE_DAYS}d\""
  else
    set_section_kv "$_mise_cfg" "settings" "self_update.minimum_release_age" "\"${MISE_SELF_UPDATE_DAYS}d\""
  fi
}

harden_profile_env() {
  log "writing /etc/profile.d/99-harden-package-managers.sh"
  write_root_file /etc/profile.d/99-harden-package-managers.sh 0644 <<EOF
# Package-manager supply-chain hardening (mirrors shell-base/shell-base.dockerfile).
export NPM_CONFIG_MIN_RELEASE_AGE=${MIN_AGE_DAYS}
export NPM_CONFIG_IGNORE_SCRIPTS=true
export NPM_CONFIG_UPDATE_NOTIFIER=false
export NPM_CONFIG_ALLOW_GIT=root
export NPM_CONFIG_ALLOW_DIRECTORY=root
export NPM_CONFIG_ALLOW_FILE=root
export NPM_CONFIG_ALLOW_REMOTE=root
export YARN_ENABLE_SCRIPTS=false
EOF

  if [ -d /etc/fish ]; then
    log "writing /etc/fish/conf.d/99-harden-package-managers.fish"
    write_root_file /etc/fish/conf.d/99-harden-package-managers.fish 0644 <<EOF
# Package-manager supply-chain hardening (mirrors shell-base/shell-base.dockerfile).
set -gx NPM_CONFIG_MIN_RELEASE_AGE ${MIN_AGE_DAYS}
set -gx NPM_CONFIG_IGNORE_SCRIPTS true
set -gx NPM_CONFIG_UPDATE_NOTIFIER false
set -gx NPM_CONFIG_ALLOW_GIT root
set -gx NPM_CONFIG_ALLOW_DIRECTORY root
set -gx NPM_CONFIG_ALLOW_FILE root
set -gx NPM_CONFIG_ALLOW_REMOTE root
set -gx YARN_ENABLE_SCRIPTS false
EOF
  fi
}

harden_apt() {
  if [ ! -d /etc/apt ] || ! command -v apt-config >/dev/null 2>&1; then
    log "apt not found; skipping apt hardening"
    return 0
  fi

  log "configuring apt Acquire::Retries \"0\""
  write_root_file /etc/apt/apt.conf.d/99-no-retries 0644 <<'EOF'
Acquire::Retries "0";
EOF
  apt-config dump | grep -Fq 'Acquire::Retries "0";' || die "apt-config did not pick up Acquire::Retries \"0\""

  if [ "$SKIP_APT_HTTPS" -eq 1 ]; then
    log "skipping apt HTTPS rewrite (--skip-apt-https)"
    return 0
  fi

  log "switching apt sources from http:// to https://"
  if ! dpkg-query -W -f='${Status}\n' ca-certificates 2>/dev/null | grep -Fq 'install ok installed' || \
     [ ! -s /etc/ssl/certs/ca-certificates.crt ]; then
    die "ca-certificates is not installed (or /etc/ssl/certs/ca-certificates.crt is missing); install ca-certificates before switching apt to HTTPS (or pass --skip-apt-https)"
  fi

  # Collect active apt source files (apt only parses /etc/apt/sources.list and
  # /etc/apt/sources.list.d/*.{sources,list}; backups like *.save/*.bak are ignored).
  set --
  [ -f /etc/apt/sources.list ] && set -- "$@" /etc/apt/sources.list
  for _src in /etc/apt/sources.list.d/*.sources /etc/apt/sources.list.d/*.list; do
    [ -f "$_src" ] || continue
    set -- "$@" "$_src"
  done

  if [ "$#" -gt 0 ]; then
    run_as_root sed -i '/^[[:space:]]*#/!s|[Hh][Tt][Tt][Pp]://|https://|g' "$@"

    # Fail closed: only grep exit status 1 (no match) passes. Status 0 means an http://
    # source remains; status >= 2 means a file could not be read.
    _rc=0
    grep -HniE '^[^#]*http://' "$@" || _rc=$?
    if [ "$_rc" -ne 1 ]; then
      die "apt sources above still use http:// (or could not be read)"
    fi
  fi
}

harden_user_configs

if [ "$SKIP_PROFILE" -eq 0 ]; then
  harden_profile_env
fi

if [ "$SKIP_APT" -eq 0 ]; then
  harden_apt
fi

log "done"
