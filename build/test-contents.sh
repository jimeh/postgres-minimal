# shellcheck shell=bash disable=SC2154
# The checks of an archive that are the same on every system. test-contents.sh
# in build/linux and build/macos sources this, and then checks the programs and
# the libraries. The caller sets:
#   repo       this repository
#   archive    the archive
#   temporary  an empty directory
#   ending     the ending of the modules of the server
#   libraries  a regular expression for the other files in lib

# shellcheck source=build/package.sh
source "$repo/build/package.sh"

# These have no functions for SQL, and so no control file.
readonly modules="auth_delay auto_explain passwordcheck pg_overexplain \
pg_plan_advice"

failed=0
fail() {
  echo "$*" >&2
  failed=1
}

list="$(tar --list --gzip --file "${archive:?}")"
allowed="^postgresql/(
COPYRIGHT|THIRD-PARTY-NOTICES
|(bin|lib|share|share/extension|share/tsearch_data|share/timezonesets)/
|bin/[a-z_]+
|lib/[a-z0-9_]+[.]${ending:?}|lib/(${libraries:?})
|share/[a-z_]+([.]conf)?[.](bki|sql|sample|txt)
|share/extension/[a-z_]+([.]control|--[0-9.-]+[.]sql)
|share/timezone/.*
|share/timezonesets/[A-Za-z]+([.]txt)?
|share/tsearch_data/[a-z_]+[.](affix|dict|rules|stop|syn|ths)
)?\$"
# The status is 1 without such files, and higher if grep fails.
status=0
unexpected="$(grep --extended-regexp --invert-match \
  "${allowed//$'\n'/}" <<<"$list")" || status=$?
if [[ "$status" -ne 1 ]]; then
  fail "unexpected files:"$'\n'"$unexpected"
fi

mkdir "${temporary:?}/unpacked"
tar --extract --same-permissions --gzip --file "$archive" \
  --directory "$temporary/unpacked"
cd "$temporary/unpacked/postgresql" || exit

if [[ ! -s COPYRIGHT || ! -s THIRD-PARTY-NOTICES ]]; then
  fail "a license file is missing"
fi
for text in "==== openssl " "==== zlib " "==== lz4 " "==== zstd " \
  "Apache License" "xxHash - Extremely Fast Hash algorithm"; do
  if ! grep --quiet --fixed-strings "$text" THIRD-PARTY-NOTICES; then
    fail "THIRD-PARTY-NOTICES does not have: $text"
  fi
done

if [[ "$(ls bin)" != "$(printf '%s\n' "${programs[@]}")" ]]; then
  fail "unexpected or missing programs: $(ls bin)"
fi
while read -r extension; do
  names="$extension"
  if [[ "$extension" == spi ]]; then
    names="autoinc insert_username moddatetime refint"
  fi
  for name in $names; do
    module="$name"
    if [[ " $modules " != *" $name "* ]]; then
      # shellcheck disable=SC2016
      module="$(sed -n "s|^module_pathname = '\$libdir/\(.*\)'|\1|p" \
        "share/extension/$name.control")" || true
    fi
    if [[ -z "$module" || ! -f "lib/$module.$ending" ]]; then
      fail "the extension $name is incomplete"
    fi
  done
done <"$repo/build/extensions"
if [[ -n "$(find . -perm -4000 -o -perm -2000 -o -perm -0020 \
  -o -perm -0002)" ]]; then
  fail "files that others can write, or with special rights"
fi

# finish KIND COUNT ends the test, after the checks of COUNT files.
finish() {
  if [[ "$2" -lt 20 ]]; then
    fail "found only $2 $1 files"
  fi
  if [[ "$failed" -ne 0 ]]; then
    exit 1
  fi
  echo "$(($(wc -l <<<"$list"))) entries and $2 $1 files are right"
}
