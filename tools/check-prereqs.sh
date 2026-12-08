#!/bin/bash
#
# check-prereqs.sh - fail "make installcheck" early when something the tests
# need is not installed in the server's installation.
#
# Run by "make installcheck" (target check-prereqs), which passes:
#   PG_CONFIG                the pg_config of the server (default: pg_config)
#   enable_tap_tests         "yes" when the server was configured with TAP tests
#   enable_injection_points  "yes" when the server has injection points
# Both enable_* values come from the server's PGXS Makefile.global.
#
# Checks, in this order, with one message per missing item:
#   1. the server was configured with TAP tests
#   2. pg_regress is installed in the PGXS directory
#   3. the test_wait_totals and test_wait_timing extensions are installed
#   4. auto_explain is installed
#   5. injection_points is installed, if the server has injection points
#   6. pg_wait_event_tracing itself is installed
#
# Needs: bash, pg_config, dirname.

set -u

PG_CONFIG=${PG_CONFIG:-pg_config}
enable_tap_tests=${enable_tap_tests:-}
enable_injection_points=${enable_injection_points:-}

missing=0
report()
{
	echo "check-prereqs.sh: MISSING: $1" >&2
	echo "    install it with: $2" >&2
	missing=$((missing + 1))
}

pgxs=$("$PG_CONFIG" --pgxs) || { echo "check-prereqs.sh: cannot run $PG_CONFIG --pgxs" >&2; exit 1; }
sharedir=$("$PG_CONFIG" --sharedir) || { echo "check-prereqs.sh: cannot run $PG_CONFIG --sharedir" >&2; exit 1; }
pkglibdir=$("$PG_CONFIG" --pkglibdir) || { echo "check-prereqs.sh: cannot run $PG_CONFIG --pkglibdir" >&2; exit 1; }
extdir=$sharedir/extension
coretree="in the PostgreSQL source tree this server was built from"

# 1. TAP tests.  Without them PGXS's installcheck only prints "TAP tests not
# enabled" and succeeds, and the PostgreSQL::Test modules are not installed.
if [ "$enable_tap_tests" != yes ]; then
	report "TAP test support: the server was not configured with --enable-tap-tests (meson: -Dtap_tests=enabled)" \
		"configure the server with --enable-tap-tests (meson: -Dtap_tests=enabled), then build and install it again"
fi

# 2. pg_regress, used by t/000_regress.pl.
pg_regress=$(dirname "$pgxs")/../../src/test/regress/pg_regress
if [ ! -f "$pg_regress" ]; then
	report "pg_regress (expected at $pg_regress)" \
		"make install $coretree (it installs src/test/regress/pg_regress)"
fi

# 3. Test extensions.
if [ ! -f "$extdir/test_wait_totals.control" ]; then
	report "extension test_wait_totals (no $extdir/test_wait_totals.control)" \
		"make install-test-module PG_CONFIG=$PG_CONFIG (in this repository)"
fi
if [ ! -f "$extdir/test_wait_timing.control" ]; then
	report "extension test_wait_timing (no $extdir/test_wait_timing.control)" \
		"make -C src/test/modules/test_wait_timing install $coretree (meson: meson compile -C <build dir> install-test-files)"
fi

# 4. auto_explain, loaded by t/007_lazy_hooks.pl.
found=
for f in "$pkglibdir"/auto_explain.so "$pkglibdir"/auto_explain.dylib "$pkglibdir"/auto_explain.dll; do
	[ -f "$f" ] && found=1
done
if [ -z "$found" ]; then
	report "module auto_explain (no auto_explain.so, .dylib or .dll in $pkglibdir)" \
		"make -C contrib/auto_explain install $coretree"
fi

# 5. injection_points, only when the server has injection points: the tests
# that need it skip otherwise.
if [ "$enable_injection_points" = yes ] && [ ! -f "$extdir/injection_points.control" ]; then
	report "extension injection_points (no $extdir/injection_points.control; the server has injection points)" \
		"make -C src/test/modules/injection_points install $coretree (meson: meson compile -C <build dir> install-test-files)"
fi

# 6. The module itself.
if [ ! -f "$extdir/pg_wait_event_tracing.control" ]; then
	report "extension pg_wait_event_tracing (no $extdir/pg_wait_event_tracing.control)" \
		"make install PG_CONFIG=$PG_CONFIG (in this repository)"
fi

if [ $missing -ne 0 ]; then
	echo "check-prereqs.sh: $missing prerequisite(s) missing; no test was run" >&2
	exit 1
fi
echo "check-prereqs.sh: all prerequisites installed"
