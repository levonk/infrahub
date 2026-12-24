#!/bin/sh

report_if_symlink() {
  path="$1"
  stat_output="$(/usr/bin/stat -f '%HT' "$path" 2>&1)"
  stat_rc=$?
  if [ "$stat_rc" -eq 0 ]; then
    if [ "$stat_output" = "Symbolic Link" ]; then
      printf '%s -> %s\n' "$path" "$(/usr/bin/readlink "$path")"
    fi
  else
    case "$stat_output" in
      *"No such file or directory"*) ;;
      *) printf 'UNINSPECTABLE %s: %s\n' "$path" "$stat_output" ;;
    esac
  fi
}

report_expected_symlink() {
  path="$1"
  expected_target="$2"
  stat_output="$(/usr/bin/stat -f '%HT' "$path" 2>&1)"
  stat_rc=$?
  if [ "$stat_rc" -ne 0 ]; then
    case "$stat_output" in
      *"No such file or directory"*) printf 'MISSING_CRITICAL %s\n' "$path" ;;
      *) printf 'UNINSPECTABLE %s: %s\n' "$path" "$stat_output" ;;
    esac
  elif [ "$stat_output" != "Symbolic Link" ]; then
    printf 'NOT_SYMLINK_CRITICAL %s (%s)\n' "$path" "$stat_output"
  else
    actual_target="$(/usr/bin/readlink "$path" 2>/dev/null)"
    if [ "$actual_target" != "$expected_target" ]; then
      printf 'UNEXPECTED_CRITICAL %s -> %s\n' "$path" "$actual_target"
    fi
  fi
}

report_if_unapproved_symlink() {
  path="$1"
  approved_target="$2"
  stat_output="$(/usr/bin/stat -f '%HT' "$path" 2>/dev/null)"
  if [ "$stat_output" = "Symbolic Link" ]; then
    actual_target="$(/usr/bin/readlink "$path" 2>/dev/null)"
    if [ "$actual_target" != "$approved_target" ]; then
      printf 'UNEXPECTED_CRITICAL %s -> %s\n' "$path" "$actual_target"
    fi
  fi
}

report_required_directory() {
  path="$1"
  stat_output="$(/usr/bin/stat -f '%HT' "$path" 2>&1)"
  stat_rc=$?
  if [ "$stat_rc" -ne 0 ]; then
    case "$stat_output" in
      *"No such file or directory"*) printf 'MISSING_CRITICAL %s\n' "$path" ;;
      *) printf 'UNINSPECTABLE %s: %s\n' "$path" "$stat_output" ;;
    esac
  elif [ "$stat_output" = "Symbolic Link" ]; then
    printf '%s -> %s\n' "$path" "$(/usr/bin/readlink "$path")"
  elif [ "$stat_output" != "Directory" ]; then
    printf 'NOT_DIRECTORY_CRITICAL %s (%s)\n' "$path" "$stat_output"
  fi
}

# Boot-critical system roots. /etc, /var, and /tmp are intentionally
# omitted because macOS implements them as standard symlinks; their
# canonical /private targets are checked instead.
for system_path in \
  "/System" \
  "/System/Applications" \
  "/System/Cryptexes" \
  "/System/DriverKit" \
  "/System/KernelKit" \
  "/System/Volumes" \
  "/System/Volumes/Data" \
  "/System/Volumes/Preboot" \
  "/System/Volumes/VM" \
  "/System/Library" \
  "/System/Library/CoreServices" \
  "/System/Library/Frameworks" \
  "/System/Library/PrivateFrameworks" \
  "/System/Library/Extensions" \
  "/System/Library/Caches" \
  "/usr" \
  "/usr/bin" \
  "/usr/sbin" \
  "/usr/lib" \
  "/usr/libexec" \
  "/usr/local" \
  "/usr/share" \
  "/usr/standalone" \
  "/bin" \
  "/sbin" \
  "/Applications" \
  "/Library" \
  "/private" \
  "/private/etc" \
  "/private/var" \
  "/private/var/db" \
  "/private/var/empty" \
  "/private/var/folders" \
  "/private/var/log" \
  "/private/var/root" \
  "/private/var/run" \
  "/private/var/tmp" \
  "/private/var/vm" \
  "/private/tmp" \
  "/Volumes" \
  "/Users" \
  "/Users/Shared"
do
  report_required_directory "$system_path"
done

# Apple implements these canonical boot paths as fixed symlinks. Validate
# their exact expected targets rather than treating Apple's own layout as
# permission to relocate anything else.
report_expected_symlink "/etc" "private/etc"
report_expected_symlink "/var" "private/var"
report_expected_symlink "/tmp" "private/tmp"

# Direct children of these roots are operating-system mount, boot, runtime,
# and service structure. /System/Cryptexes is intentionally not expanded
# because its Apple-managed cryptex entries are themselves standard symlinks.
for system_root in "/System" "/System/Volumes" "/private" "/private/var"; do
  if [ -d "$system_root" ] && [ ! -L "$system_root" ]; then
    for system_child in "$system_root"/*; do
      [ -e "$system_child" ] || [ -L "$system_child" ] || continue
      report_if_symlink "$system_child"
    done
  fi
done

# /usr/X11 and /usr/X11R6 are optional Apple compatibility symlinks. Permit
# only their canonical target; every other direct child of /usr must not be a
# symlink. Do not expand /usr/share or /usr/lib because OS vendor content may
# legitimately contain symlinks below those infrastructure directories.
if [ -d "/usr" ] && [ ! -L "/usr" ]; then
  for usr_child in /usr/*; do
    [ -e "$usr_child" ] || [ -L "$usr_child" ] || continue
    case "$usr_child" in
      "/usr/X11"|"/usr/X11R6")
        report_if_unapproved_symlink "$usr_child" "../private/var/select/X11"
        ;;
      *)
        report_if_symlink "$usr_child"
        ;;
    esac
  done
fi

# Library direct children are operating-system and service structure,
# not cold data. Reject any top-level symlink rather than trying to
# maintain a list that becomes stale as macOS adds service directories.
# /System/Library/User Template is the one Apple-provided firmlink-style
# symlink in this scan; require its known local target exactly.
for library_root in "/Library" "/System/Library"; do
  if [ -d "$library_root" ] && [ ! -L "$library_root" ]; then
    for library_child in "$library_root"/*; do
      [ -e "$library_child" ] || [ -L "$library_child" ] || continue
      if [ "$library_child" = "/System/Library/User Template" ]; then
        user_template_target="$(/usr/bin/readlink "$library_child" 2>/dev/null)"
        if [ "$user_template_target" != "../../Library/User Template" ]; then
          printf 'UNEXPECTED_CRITICAL %s -> %s\n' "$library_child" "$user_template_target"
        fi
      else
        report_if_symlink "$library_child"
      fi
    done
  fi
done

# User homes: the home root and Apple's standard top-level folders are
# fixed account structure. Every direct child of ~/Library is likewise
# treated as login/session infrastructure; app-specific leaves inside
# those folders may still be cleaned individually after verification.
for home in /Users/*; do
  [ -d "$home" ] || continue
  report_if_symlink "$home"
  [ ! -L "$home" ] || continue
  for rel in \
    "Applications" \
    "Desktop" \
    "Documents" \
    "Downloads" \
    "Library" \
    "Movies" \
    "Music" \
    "Pictures" \
    "Public" \
    "Sites" \
    ".ssh"
  do
    report_if_symlink "$home/$rel"
  done
  if [ -d "$home/Library" ] && [ ! -L "$home/Library" ]; then
    for library_child in "$home"/Library/*; do
      [ -e "$library_child" ] || [ -L "$library_child" ] || continue
      report_if_symlink "$library_child"
    done
  fi
done
