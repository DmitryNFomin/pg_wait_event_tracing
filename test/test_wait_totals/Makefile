# Makefile for test_wait_totals, the wait-event producer used by the TAP
# tests.  PGXS only; installed by "make install-test-module" at the top.

MODULE_big = test_wait_totals
OBJS = \
	$(WIN32RES) \
	test_wait_totals.o
PGFILEDESC = "test_wait_totals - producer of wait events for consumer tests"

EXTENSION = test_wait_totals
DATA = test_wait_totals--1.0.sql

PG_CONFIG ?= pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
