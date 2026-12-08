# Makefile for pg_wait_event_tracing, built with PGXS only:
#   make PG_CONFIG=/path/to/pg_config
#   make PG_CONFIG=/path/to/pg_config install install-test-module
#   make PG_CONFIG=/path/to/pg_config installcheck
# "make check" is not supported by PGXS.

MODULE_big = pg_wait_event_tracing
OBJS = \
	$(WIN32RES) \
	pg_wait_event_tracing.o

EXTENSION = pg_wait_event_tracing
DATA = pg_wait_event_tracing--1.0.sql
PGFILEDESC = "pg_wait_event_tracing - statistics and trace collection for wait events"

TAP_TESTS = 1
export enable_injection_points

PG_CONFIG ?= pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)

.PHONY: install-test-module clean-test-module check-prereqs
install-test-module:
	$(MAKE) -C test/test_wait_totals PG_CONFIG='$(PG_CONFIG)' install
clean-test-module:
	$(MAKE) -C test/test_wait_totals PG_CONFIG='$(PG_CONFIG)' clean
clean: clean-test-module
installcheck: check-prereqs
check-prereqs:
	PG_CONFIG='$(PG_CONFIG)' enable_tap_tests='$(enable_tap_tests)' \
	enable_injection_points='$(enable_injection_points)' $(SHELL) tools/check-prereqs.sh
