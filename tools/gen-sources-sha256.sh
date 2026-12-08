#!/bin/bash
#
# gen-sources-sha256.sh - list (and optionally copy) the module files taken
# byte for byte from a commit of the PostgreSQL fork.
#
# Usage:
#   tools/gen-sources-sha256.sh [--extract DIR] [--out DIR] [--core COMMIT]
#                               FORK_GIT_DIR REV
#
#   FORK_GIT_DIR  a clone of the fork (work tree or bare repository)
#   REV           the release tag of the fork (pg_wait_event_tracing-1.0),
#                 or a commit id while that tag does not exist yet
#   --extract DIR also write every guarded file into DIR, at its path in
#                 this repository
#   --out DIR     where SOURCES.sha256 and SOURCES.origin are written
#                 (default: the --extract directory, else the current one)
#   --core COMMIT the core commit the fork commit is based on, written to
#                 SOURCES.origin (default: the CF 6984 v18 core commit)
#
# SOURCES.sha256 has one line "<sha256>  <path>" per guarded file, sorted
# with LC_ALL=C sort -k2.  SOURCES.origin has three lines: fork_tag (REV as
# given), fork_commit and core_commit.
#
# Every file of the module's two fork directories is either mapped to a
# path here or on the exact exclusion list below; any other file is an
# error, so that a new fork file cannot be missed.
#
# Needs: bash, git, sha256sum (GNU coreutils), sort, mktemp.

set -euo pipefail

DEFAULT_CORE=807fcba7b6e7c6e0f4e272f8a3eee0415b3e45fd
M=contrib/pg_wait_event_tracing
T=src/test/modules/test_wait_totals

usage()
{
	echo "usage: $0 [--extract DIR] [--out DIR] [--core COMMIT] FORK_GIT_DIR REV" >&2
	exit 2
}

die()
{
	echo "gen-sources-sha256.sh: $*" >&2
	exit 1
}

extract=
out=
core=$DEFAULT_CORE
while [ $# -gt 0 ]; do
	case "$1" in
		--extract) [ $# -ge 2 ] || usage; extract=$2; shift 2 ;;
		--out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
		--core) [ $# -ge 2 ] || usage; core=$2; shift 2 ;;
		--) shift; break ;;
		-*) usage ;;
		*) break ;;
	esac
done
[ $# -eq 2 ] || usage
fork=$1
rev=$2
if [ -z "$out" ]; then
	if [ -n "$extract" ]; then out=$extract; else out=.; fi
fi

case "$core" in
	*[!0-9a-f]*) die "--core must be a full commit id: $core" ;;
esac
[ ${#core} -eq 40 ] || die "--core must be a full commit id: $core"

commit=$(git -C "$fork" rev-parse --verify --quiet "$rev^{commit}") \
	|| die "$rev does not name a commit in $fork"

# Print the path in this repository for a fork path.  Return 1 for a path on
# the exclusion list, 2 for a path that is neither mapped nor excluded.
map_path()
{
	local p=$1 rest
	case "$p" in
		"$M/Makefile" | "$M/meson.build" | "$T/Makefile" | "$T/meson.build")
			return 1 ;;
		"$M/pg_wait_event_tracing.c" | "$M/pg_wait_event_tracing.control" | \
		"$M/pg_wait_event_tracing--1.0.sql" | "$M/pg_wait_event_tracing.conf")
			echo "${p#"$M/"}"; return 0 ;;
		"$T/test_wait_totals.c" | "$T/test_wait_totals.control" | \
		"$T/test_wait_totals--1.0.sql")
			echo "test/test_wait_totals/${p#"$T/"}"; return 0 ;;
	esac
	case "$p" in
		"$T/sql/"* | "$T/expected/"*)
			rest=${p#"$T/"}; rest=${rest#*/}
			case "$rest" in */*) return 2 ;; esac
			return 1 ;;
		"$M/sql/"*.sql | "$M/expected/"*.out)
			rest=${p#"$M/"}
			case "${rest#*/}" in */*) return 2 ;; esac
			echo "$rest"; return 0 ;;
		"$M/t/0"[0-9][0-9]_*.pl)
			rest=${p#"$M/"}
			case "${rest#t/}" in */*) return 2 ;; esac
			# t/000_regress.pl belongs to this repository, not to the fork.
			[ "$rest" != t/000_regress.pl ] || return 2
			echo "$rest"; return 0 ;;
	esac
	return 2
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

git -C "$fork" ls-tree -r "$commit" -- "$M" "$T" > "$tmp/tree" \
	|| die "git ls-tree failed in $fork"
[ -s "$tmp/tree" ] || die "$commit has no files under $M or $T"

: > "$tmp/sha"
: > "$tmp/targets"
errors=0
while IFS=$'\t' read -r meta path; do
	read -r mode type oid <<< "$meta"
	rc=0
	target=$(map_path "$path") || rc=$?
	if [ $rc -eq 1 ]; then
		continue
	elif [ $rc -ne 0 ]; then
		echo "gen-sources-sha256.sh: $path is neither mapped nor excluded" >&2
		errors=1
		continue
	fi
	if [ "$type" != blob ] || { [ "$mode" != 100644 ] && [ "$mode" != 100755 ]; }; then
		echo "gen-sources-sha256.sh: $path is not a regular file (mode $mode)" >&2
		errors=1
		continue
	fi
	if grep -qxF -- "$target" "$tmp/targets"; then
		echo "gen-sources-sha256.sh: two fork files map to $target" >&2
		errors=1
		continue
	fi
	echo "$target" >> "$tmp/targets"
	hash=$(git -C "$fork" cat-file blob "$oid" | sha256sum | cut -d' ' -f1)
	[ ${#hash} -eq 64 ] || die "sha256sum failed for $path"
	printf '%s  %s\n' "$hash" "$target" >> "$tmp/sha"
	if [ -n "$extract" ]; then
		mkdir -p "$extract/$(dirname "$target")"
		git -C "$fork" cat-file blob "$oid" > "$extract/$target"
		if [ "$mode" = 100755 ]; then
			chmod 755 "$extract/$target"
		else
			chmod 644 "$extract/$target"
		fi
	fi
done < "$tmp/tree"
[ $errors -eq 0 ] || die "stopped: the file map does not cover $commit"

mkdir -p "$out"
LC_ALL=C sort -k2 "$tmp/sha" > "$out/SOURCES.sha256"
printf 'fork_tag=%s\nfork_commit=%s\ncore_commit=%s\n' "$rev" "$commit" "$core" \
	> "$out/SOURCES.origin"
echo "gen-sources-sha256.sh: $(wc -l < "$out/SOURCES.sha256" | tr -d ' ') files from $commit"
