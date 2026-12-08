#!/bin/bash
#
# check-sources.sh - check that the guarded files are the fork's files.
#
# Usage (from the repository root):
#   tools/check-sources.sh [--offline] [--fork URL_OR_PATH]
#
#   --offline   run steps 1 and 2 only (no blob comparison with the fork)
#   --fork      the fork to fetch from in step 3 (default: FORK_URL below)
#
# Step 1, content: every file listed in SOURCES.sha256 has its hash in the
#   work tree.
# Step 2, completeness and mode: the tracked files that match the guarded
#   patterns are exactly the files listed in SOURCES.sha256, and each of
#   them is a regular file with mode 100644 in the index (not a symlink,
#   not executable).  The guarded patterns are *.c, *.control, *.sql,
#   *.conf, a *.h file at the top level, sql/*, expected/*, t/*.pl and
#   test/test_wait_totals/*, except t/000_regress.pl and
#   test/test_wait_totals/Makefile, which belong to this repository.
# Step 3, provenance (needs the network for the default fork): fetch the
#   fork commit named in SOURCES.origin, check that the tag peels to it,
#   rerun tools/gen-sources-sha256.sh on it (with its own pinned core
#   commit, so a changed core_commit line fails) and compare both files,
#   check that the blob of every listed file in the index is the blob of
#   the same file in the fork commit, and check that the fork commit
#   changes nothing of the core commit outside the module's own directories
#   and the in-tree build lists.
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

# Step 2: completeness and mode.
git rev-parse --is-inside-work-tree > /dev/null 2>&1 \
	|| fail "step 2: not a git work tree, git ls-files cannot list the tracked files"
# "<mode> <blob> <stage>\t<path>" for every tracked file, from the index.
git -c core.quotepath=off ls-files -s > "$tmp/stage"
cut -f2- "$tmp/stage" | LC_ALL=C sort -u > "$tmp/all"
: > "$tmp/guarded"
while IFS= read -r p; do
	case "$p" in
		t/000_regress.pl | test/test_wait_totals/Makefile) continue ;;
	esac
	case "$p" in
		*/*) ;;
		*.h) echo "$p" >> "$tmp/guarded"; continue ;;
	esac
	case "$p" in
		*.c | *.control | *.sql | *.conf | sql/* | expected/* | t/*.pl | test/test_wait_totals/*)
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
while IFS= read -r p; do
	modes=$(awk -F '\t' -v p="$p" '$2 == p { split($1, f, " "); print f[1] "/" f[3] }' "$tmp/stage" | tr '\n' ' ')
	[ "$modes" = "100644/0 " ] \
		|| fail "step 2: $p: mode/stage in the index is ${modes% }, not 100644/0 (a regular, not executable file)"
done < "$tmp/listed"
echo "check-sources.sh: step 2 (completeness, mode 100644) ok"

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

# No --core: the generator writes its own pinned core commit, so the
# core_commit line of SOURCES.origin is compared with that, not with itself.
# --extract writes every guarded file of the fork commit at its path in this
# repository, by the generator's own file map.
bash tools/gen-sources-sha256.sh --extract "$tmp/ext" --out "$tmp/gen" "$repo" "$fork_tag" > /dev/null \
	|| fail "step 3: tools/gen-sources-sha256.sh failed on $fork_commit"
diff -u "$tmp/gen/SOURCES.sha256" SOURCES.sha256 >&2 \
	|| fail "SOURCES.sha256: differs from the file generated from $fork_commit (diff above)"
diff -u "$tmp/gen/SOURCES.origin" SOURCES.origin >&2 \
	|| fail "SOURCES.origin: differs from the file generated from $fork_commit (diff above)"

# The committed or staged blob, not only the work-tree file, is the fork's.
while IFS= read -r p; do
	want=$(git hash-object --no-filters -- "$tmp/ext/$p") \
		|| fail "step 3: $p: not written by tools/gen-sources-sha256.sh --extract"
	have=$(awk -F '\t' -v p="$p" '$2 == p { split($1, f, " "); print f[2] }' "$tmp/stage")
	[ "$have" = "$want" ] \
		|| fail "step 3: $p: blob $have in the index, the fork commit $fork_commit has $want"
done < "$tmp/listed"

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
