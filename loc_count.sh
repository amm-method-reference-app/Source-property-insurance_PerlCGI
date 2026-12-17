#!/bin/sh
# Counts physical and code lines for Perl and SQL sources.
# code = nonblank lines that are not comment-only (lines beginning with '#'; SQL '--').
count() {
  f="$1"
  total=$(wc -l < "$f")
  code=$(grep -v -E '^[[:space:]]*($|#|--)' "$f" | wc -l)
  echo "$total $code $f"
}
echo "physical code file"
for f in $(find lib bin web t -type f \( -name '*.pm' -o -name '*.pl' -o -name '*.cgi' -o -name '*.t' \) | sort); do count "$f"; done | awk '{p+=$1; c+=$2; print} END {print p, c, "TOTAL application+tests (perl)"}'
echo "--- SQL (reported separately)"; count db/schema.sql
