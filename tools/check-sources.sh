#!/bin/bash
#
# check-sources.sh - check that the guarded files are the fork's files.
#
# Usage (from the repository root):
#   tools/check-sources.sh [--offline] [--fork URL_OR_PATH]
#
#   --offline   run steps 1 and 2 only
#   --fork      the fork to fetch from in step 3 (default: FORK_URL below)
#
# Step 1, content: every file listed in SOURCES.sha256 has its hash.
# Step 2, completeness: the tracked files that match the guarded patterns
#   are exactly the files listed in SOURCES.sha256.
# Step 3, provenance (needs the network for the default fork): fetch the
#   fork commit named in SOURCES.origin, check that the tag peels to it,
#   rerun tools/gen-sources-sha256.sh on it and compare both files, and
#   check that the fork commit changes nothing of the core commit outside
#   the module's own directories and the in-tree build lists.
#
# Exits non-zero on the first failing step; every failure names the file.
#
# Needs: bash, git, sha256sum (GNU coreutils, for --strict), sort, comm,
# diff, mktemp.

set -euo pipefail

FORK_URL=https://github.com/DmitryNFomin/postgres.git

offline=
fork=$FORK_URL
while [ $# -gt 0 ]; do
	case "$1" in
		--offline) offline=1; shift ;;
		--fork) [ $# -ge 2 ] || { echo "usage: $0 [--offline] [--fork URL_OR_PATH]" >&2; exit 2; }
			fork=$2; shift 2 ;;
		*) echo "usage: $0 [--offline] [--fork URL_OR_PATH]" >&2; exit 2 ;;
	esac
done

fail()
{
	echo "check-sources.sh: FAIL: $*" >&2
	exit 1
}

[ -f SOURCES.sha256 ] || fail "SOURCES.sha256: missing (run from the repository root)"
[ -f SOURCES.origin ] || fail "SOURCES.origin: missing"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Step 1: content.
if ! sha256sum --strict --quiet -c SOURCES.sha256 > "$tmp/c" 2>&1; then
	cat "$tmp/c" >&2
	fail "step 1: a guarded file differs from SOURCES.sha256 or is missing (lines above)"
fi
echo "check-sources.sh: step 1 (content) ok: $(wc -l < SOURCES.sha256 | tr -d ' ') files"

# Step 2: completeness.
git rev-parse --is-inside-work-tree > /dev/null 2>&1 \
	|| fail "step 2: not a git work tree, git ls-files cannot list the tracked files"
git ls-files > "$tmp/all"
: > "$tmp/guarded"
while IFS= read -r p; do
	case "$p" in
		t/000_regress.pl | test/test_wait_totals/Makefile) continue ;;
	esac
	case "$p" in
		*.c | *.control | *.sql | *.conf | sql/* | expected/* | t/0*.pl | test/test_wait_totals/*)
			echo "$p" >> "$tmp/guarded" ;;
	esac
done < "$tmp/all"
LC_ALL=C sort "$tmp/guarded" > "$tmp/have"
cut -c67- SOURCES.sha256 | LC_ALL=C sort > "$tmp/listed"
if ! cmp -s "$tmp/have" "$tmp/listed"; then
	LC_ALL=C comm -23 "$tmp/have" "$tmp/listed" | sed 's/^/  tracked, not in SOURCES.sha256: /' >&2
	LC_ALL=C comm -13 "$tmp/have" "$tmp/listed" | sed 's/^/  in SOURCES.sha256, not tracked: /' >&2
	fail "step 2: the tracked guarded files and SOURCES.sha256 differ (files above)"
fi
echo "check-sources.sh: step 2 (completeness) ok"

if [ -n "$offline" ]; then
	echo "check-sources.sh: step 3 (provenance) skipped: --offline"
	exit 0
fi

# Step 3: provenance.
origin_value()
{
	local v
	v=$(sed -n "s/^$1=//p" SOURCES.origin)
	[ -n "$v" ] || fail "SOURCES.origin: no $1 line"
	echo "$v"
}
fork_tag=$(origin_value fork_tag)
fork_commit=$(origin_value fork_commit)
core_commit=$(origin_value core_commit)

repo=$tmp/fork.git
git init -q --bare "$repo"
case "$fork_tag" in
	*[!0-9a-f]*)
		git -C "$repo" fetch -q --depth=50 "$fork" tag "$fork_tag" \
			|| fail "step 3: cannot fetch tag $fork_tag from $fork"
		got=$(git -C "$repo" rev-parse --verify --quiet "refs/tags/$fork_tag^{commit}") \
			|| fail "step 3: tag $fork_tag does not peel to a commit"
		;;
	*)
		# No tag yet: SOURCES.origin names the commit itself.
		echo "check-sources.sh: note: fork_tag is a commit id, not a tag"
		git -C "$repo" fetch -q --depth=50 "$fork" "$fork_tag" \
			|| fail "step 3: cannot fetch commit $fork_tag from $fork"
		got=$(git -C "$repo" rev-parse --verify --quiet "$fork_tag^{commit}") \
			|| fail "step 3: $fork_tag is not a commit"
		;;
esac
[ "$got" = "$fork_commit" ] \
	|| fail "SOURCES.origin: $fork_tag is $got, fork_commit says $fork_commit"

bash tools/gen-sources-sha256.sh --out "$tmp/gen" --core "$core_commit" "$repo" "$fork_tag" > /dev/null \
	|| fail "step 3: tools/gen-sources-sha256.sh failed on $fork_commit"
diff -u "$tmp/gen/SOURCES.sha256" SOURCES.sha256 >&2 \
	|| fail "SOURCES.sha256: differs from the file generated from $fork_commit (diff above)"
diff -u "$tmp/gen/SOURCES.origin" SOURCES.origin >&2 \
	|| fail "SOURCES.origin: differs from the file generated from $fork_commit (diff above)"

if ! git -C "$repo" cat-file -e "$core_commit^{commit}" 2> /dev/null; then
	git -C "$repo" fetch -q --depth=1 "$fork" "$core_commit" \
		|| fail "step 3: cannot fetch core commit $core_commit from $fork"
fi
if ! git -C "$repo" diff --quiet "$core_commit" "$fork_commit" -- . \
	':!contrib/pg_wait_event_tracing' ':!src/test/modules/test_wait_totals' \
	':!contrib/Makefile' ':!contrib/meson.build' \
	':!src/test/modules/Makefile' ':!src/test/modules/meson.build'; then
	git -C "$repo" diff --stat "$core_commit" "$fork_commit" -- . \
		':!contrib/pg_wait_event_tracing' ':!src/test/modules/test_wait_totals' \
		':!contrib/Makefile' ':!contrib/meson.build' \
		':!src/test/modules/Makefile' ':!src/test/modules/meson.build' >&2
	fail "step 3: $fork_commit changes core files of $core_commit (files above)"
fi
echo "check-sources.sh: step 3 (provenance) ok: $fork_tag = $fork_commit on core $core_commit"
