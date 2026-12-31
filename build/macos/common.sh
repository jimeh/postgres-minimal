# shellcheck shell=bash disable=SC2034,SC2154
# Shared by the scripts of build/macos. The caller sets repo to this repository.
# These scripts work with the Bash 3.2 of macOS.

# Only the tools of macOS and Xcode, and nothing of Homebrew.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

# The oldest macOS that the archives support.
oldest_macos=11.0

# in_clean_environment DIRECTORY COMMAND... runs a command without the variables
# of the user, which can change compilers, PostgreSQL, and OpenSSL. DIRECTORY is
# for temporary files, and in place of the home directory.
in_clean_environment() {
  env -i PATH="$PATH" HOME="$1" TMPDIR="$1" \
    ${DEVELOPER_DIR:+"DEVELOPER_DIR=$DEVELOPER_DIR"} "${@:2}"
}

# sign PACKAGE IDENTITY [OPTION...] signs all libraries, and then all programs.
# The identity - gives an ad hoc signature, which names nobody.
sign() {
  # Bash ignores errexit when the caller handles the status.
  codesign --force --sign "$2" "${@:3}" "$1"/lib/* || return
  codesign --force --sign "$2" "${@:3}" --options runtime \
    --entitlements "$repo/build/macos/entitlements.plist" "$1"/bin/*
}

# pack DIRECTORY ARCHIVE packs DIRECTORY/postgresql. Every file gets the time of
# COPYRIGHT. The archive has no names of users, no attributes of macOS, and only
# plain headers, so that every tar can unpack it.
pack() {
  (
    cd "$1"
    find postgresql -exec touch -r postgresql/COPYRIGHT {} +
    find postgresql | LC_ALL=C sort |
      tar --create --format ustar --no-recursion --no-xattrs \
        --no-mac-metadata --uid 0 --gid 0 --uname '' --gname '' \
        --files-from - --file - |
      gzip -9 --no-name
  ) >"$2"
}
