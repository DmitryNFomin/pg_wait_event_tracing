# pg_wait_event_tracing

`pg_wait_event_tracing` collects wait events of a PostgreSQL server: how often each wait event occurred, how long
it took, and, at the trace level, the individual waits of a session with the statements they belong to. It is a
consumer of the wait-event drain API that the core patch of CommitFest entry 6984 (v18) adds: the server records
every completed wait of a process that has enabled timing in a small buffer of that process, and hands the buffered
records to the module at safe points. Nothing of the module runs inside a wait.

The module is developed in a fork of PostgreSQL, in `contrib/pg_wait_event_tracing/`. This repository carries the
same source files, byte for byte, with a build and test setup for PGXS (see "Where the sources come from").

## What it needs

- A PostgreSQL server built from the source tree with the CF 6984 v18 core patch. `SOURCES.origin` names the core
  commit the module was tested against (`core_commit`). The patched server reports version `20devel`.
- The server's development files (`pg_config`, the server headers and the PGXS makefiles), which `make install`
  of the server installs.

Built against a server without the patch, the compilation stops early. Against PostgreSQL 19 or an unpatched
20devel server it stops at once with

```
#error "pg_wait_event_tracing needs the wait-event drain API (CF 6984 v18)"
```

Two checks give this message: the server's version is below 20, or its `utils/wait_event.h` does not define
`WAIT_EVENT_MAX_CONSUMERS`. A compiler that goes on after the first error then also reports that
`utils/wait_event_timing.h` does not exist; that header exists only with the core patch. Against PostgreSQL 18 or
older the compilation stops even earlier, at a server header that does not exist there (`storage/locktag.h`).

## Build and install

Get the sources with `git clone https://github.com/DmitryNFomin/pg_wait_event_tracing.git`. The build needs only the
files; `tools/check-sources.sh` needs the git work tree.

```
make PG_CONFIG=/path/to/pg_config
make PG_CONFIG=/path/to/pg_config install
```

`PG_CONFIG` defaults to the `pg_config` found on `PATH`. The build uses PGXS only; there is no meson build here, and
`make check` is not supported by PGXS (use `make installcheck`, below).

The module must be loaded at server start. In `postgresql.conf`:

```
shared_preload_libraries = 'pg_wait_event_tracing'
```

Without the preload, loading it in a session (`LOAD`) raises an error. After a restart, in each database where the
views and functions are wanted:

```
CREATE EXTENSION pg_wait_event_tracing;
```

The extension has one version, `1.0`, and no update path. `pg_get_loaded_modules()` reports the library as
`pg_wait_event_tracing` version `1.0`. The extension is not relocatable.

## Settings

| Setting | Values (default) | Who can change it | Meaning |
|---|---|---|---|
| `pg_wait_event_tracing.capture` | `off`, `stats`, `trace` (`off`) | superuser; also in the configuration files | `off`: nothing is collected. `stats`: per-process counts, times and histograms, and the instance totals. `trace`: also a ring of individual waits and statement markers per process. |
| `pg_wait_event_tracing.max_tranches` | 16 to 65534 (192) | server start | LWLock tranches tracked per process. Also sizes the lifetime ledger of every ProcNumber (see "Memory"). |
| `pg_wait_event_tracing.trace_buffer_records` | 16 to 16384 (2048) | reload | Records in the process's local wait event buffer at the trace level. |
| `pg_wait_event_tracing.trace_ring_size` | 8 kB to 32 MB, a power of two (4 MB) | server start | Size of the per-process trace ring. |
| `pg_wait_event_tracing.drain_at_idle` | `on`, `off` (`off`) | superuser | Asks for a drain at the end of each transaction, so that other sessions see an idle backend's last waits sooner (see "Behaviour"). |

With `capture = off` at server start the module registers nothing per process and does no work per statement,
transaction or wait.

The module registers one custom cumulative statistics kind, id 31, under the name `pg_wait_event_tracing`, when
`pg_wait_event_tracing.capture` is not `off` at server start. The id is reserved for it on
https://wiki.postgresql.org/wiki/CustomCumulativeStats. The kind stores nothing. If another loaded module registers
the same id, the server does not start and reports the duplicate.

## Views and functions

The extension script revokes `PUBLIC` access from the views below, the trace readers and the totals functions,
and grants them to `pg_read_all_stats`. The reset and administrative functions check privileges in C, as noted.

Per process (processes that capture now):
- `pg_stat_wait_event_timing`: per process and wait event, calls, total and average time, maximum time and a
  histogram. `pg_wait_event_timing_histogram_buckets` names the 32 histogram buckets (powers of two in
  nanoseconds); the script grants it to no one, so only its owner and superusers can read it.
- `pg_stat_wait_event_timing_overflow`: per process, waits that did not fit the tables (LWLock tranches beyond
  `max_tranches`, events outside the flat table), resets, and waits the server dropped because the process's
  buffer was full.
- `pg_wait_event_tracing_processes`: what each process last published about its capture state (level, whether the
  consumer is registered, whether the process has a timing buffer, installed hooks, drains, records, dropped
  waits and markers, a failed state change, a pending change, the transaction callback).
- `pg_stat_reset_wait_event_timing(pid)` resets one process's statistics, with the same permission rules as
  `pg_signal_backend()`; the other process applies the reset at its next drain. Without an argument it resets
  the caller's own statistics at once. `pg_stat_reset_wait_event_timing_all()` resets all;
  superuser only.
- `pg_wait_event_tracing_capacity()` and `pg_wait_event_tracing_hooks_installed()` (whether this module's
  statement hooks are installed in the calling session) are executable by everyone.

Trace level:
- `pg_backend_wait_event_trace`: the calling session's ring. `pg_get_wait_event_trace(procnumber)`: the ring of
  another process, including rings whose owner has exited.
- `pg_wait_event_trace_by_statement(procnumber)`: the waits of a ring summed per statement and wait event.
  `pg_wait_event_trace_attribute(records)` applies the same rule to an array of `pg_wait_event_trace_record`; it
  is executable by everyone. The rule and its known ambiguities are described in the comments of
  `pg_wait_event_tracing--1.0.sql`.
- `pg_stat_clear_orphaned_wait_event_rings()` frees the rings of exited processes; superuser only.

Instance totals (all processes that ever captured since server start, exited ones included):
- `pg_stat_wait_event_totals`: per wait event, calls, total and average time. Three reserved negative keys stand
  for the LWLock overflow (`-1`), the flat overflow (`-2`) and the waits the server dropped (`-3`).
- `pg_stat_wait_event_totals_info`: one row of bookkeeping: the incarnation, the reserved rows, the reset
  generation and times, transaction counts of capturing processes, and the number of ledgers.
- `pg_stat_reset_wait_event_totals()`: resets the totals; superuser only.
- `pg_wait_event_snapshot()`: the totals as one `jsonb` document.
- `pg_wait_event_diff(a, b, include_idle)`: what happened between two snapshots, per wait event, with
  per-wait and per-transaction ratios. `pg_wait_event_diff_check(a, b)` validates two snapshots and returns the
  interval and the transactions between them.
- `pg_wait_event_report(seconds, include_idle)`: snapshot, sleep, snapshot, diff. Run it from a session with
  capture off, or its own sleep is counted.

Superuser only: `pg_wait_event_tracing_bench_drain(n, k)` and `pg_wait_event_tracing_bench_trace(n, k,
ring_records)`, micro-benchmarks of the drain path.

### NULL arguments

`pg_wait_event_report` is `STRICT`: `pg_wait_event_report(1, NULL)` returns no rows, does not sleep and raises no
notice. `pg_wait_event_diff` is not strict: `pg_wait_event_diff(a, b, NULL)` treats `include_idle` as false and
leaves out the idle events (wait event type `Activity` and the `Client` event `ClientRead`).

## Behaviour

- Visibility of idle backends. The views show what has been drained. A backend's last waits before it goes idle
  stay in its buffer until its next activity or its exit: with `drain_at_idle = off` (the default) the statistics
  and the totals of an idle backend lag by up to 10 ms of its wait activity or three quarters of its buffer (1536
  waits with the default 2048 records), plus its commit's WAL flush and synchronous replication waits.
  `drain_at_idle = on` drains at commit and, at the trace level, at the end of each top-level statement, at a small
  cost per transaction. An aborted transaction's last waits, and the commit marker of a read-only commit, still
  wait for the backend's next activity.
- Idle markers. At the trace level the `Idle` and `IdleInTransaction` markers are written when the idle period
  ends, that is, when the next request arrives, not when it starts.
- Depth after a switch. Statement frames are pushed only at the trace level. When a session switches to `trace`
  inside a running statement (a function, a `CALL`), the frames of the calls already on the stack are missing, so
  their statements show depth 0 until the outer statement ends.
- Processes not covered. The syslogger never captures. A process that runs no transaction and is started after
  `capture` was switched on at run time (an auxiliary process restarted after a crash, an I/O worker launched
  later, a restarted walreceiver, a background worker that does not connect to a database) starts without
  capturing and picks the setting up at the next reload; `SELECT pg_reload_conf()` is enough. A backend started
  after the switch captures from the commit of its start-up transaction.
- Coexistence with another consumer. The server's timing switch and wait context tag are per process, not per
  consumer. The module disables timing only if it enabled it. If another consumer disables and later enables
  timing again while this module is registered, the module cannot tell that buffer from its own, and its `off`
  disables the other consumer's timing.
- The totals reset is not transactional. `BEGIN; SELECT pg_stat_reset_wait_event_totals(); ROLLBACK;` keeps the reset.
- The totals reset is a scan-based cut, not an instantaneous one: it reads every ledger and publishes the sums as
  a baseline that readers subtract; it never modifies a ledger. A wait that a process had not delivered to its
  ledger when the reset read that ledger is counted after the reset.
- Superuser-only functions. `pg_stat_reset_wait_event_totals()`, `pg_stat_reset_wait_event_timing_all()`,
  `pg_stat_clear_orphaned_wait_event_rings()` and the two benchmark functions check for superuser in C, whatever
  is granted in SQL.
- Incarnation. The totals start from zero at every server start, a crash restart included, and the
  `incarnation` in `pg_stat_wait_event_totals_info` and in each snapshot changes with them. `pg_wait_event_diff`
  refuses two snapshots of different incarnations.
- Unregistered LWLock tranche ids. A module that reports an LWLock wait event with a tranche id it never
  registered makes the server's name lookup raise an error. As ledgers are never cleared, the totals view,
  `pg_wait_event_snapshot()` and so `pg_wait_event_report()` then fail until the server restarts. Locks created
  with `LWLockInitialize()` always have a registered tranche.

### Memory

Every ProcNumber that has ever captured gets a lifetime ledger in dynamic shared memory, which stays allocated
while the server runs: about 20 kB at the default `max_tranches` (192), about 3 MB at its maximum (65534). The
bound is that size times the number of ProcNumbers that have ever captured (at most `MaxBackends` plus the
auxiliary processes). Reading the totals reads every ledger, so its cost grows with the number of ledgers and with
`max_tranches`.

## Tests

The tests run against an installed server, with `make installcheck`. They start their own server instances
(`PostgreSQL::Test::Cluster`) from the installed binaries; no running server is used. `t/000_regress.pl` runs the
three SQL regression scripts with `pg_regress` against such an instance, with the module preloaded.

Prerequisites, each checked by `tools/check-prereqs.sh` before any test runs (`make installcheck` stops with a
message that names what is missing and how to install it):

| Prerequisite | How to install it |
|---|---|
| a server configured with `--enable-tap-tests` (meson: `-Dtap_tests=enabled`); this needs Perl's `IPC::Run` | configure, build and install the server with it |
| `pg_regress` in the PGXS directory | `make install` of the server installs it |
| `test_wait_totals`, a test module of this repository | `make PG_CONFIG=/path/to/pg_config install-test-module` |
| `test_wait_timing`, a test module of the core patch | `make -C src/test/modules/test_wait_timing install` in the server's source tree (meson: `meson compile -C <build dir> install-test-files`) |
| `auto_explain` | `make -C contrib/auto_explain install` in the server's source tree (meson installs it by default) |
| `injection_points`, only if the server was configured with `--enable-injection-points` | `make -C src/test/modules/injection_points install` in the server's source tree (meson: `meson compile -C <build dir> install-test-files`) |
| this module | `make PG_CONFIG=/path/to/pg_config install` |

Then, as a user that may run `initdb` (not root):

```
make PG_CONFIG=/path/to/pg_config installcheck
```

Some tests need a server built with `--enable-cassert`, and some need injection points; on other servers those test
files, or the parts of a file that need it, are skipped. PL/Perl and PL/Python parts skip when the languages are not
installed. Test output is in `tmp_check/`; a failing regression script leaves its differences in
`tmp_check/regress/regression.diffs`, which the test also prints.

## Where the sources come from

The module's files are copies of the files of one commit of the fork, https://github.com/DmitryNFomin/postgres;
nothing in them is edited here.

- `SOURCES.sha256` lists every copied file with its SHA-256 hash, in the format of `sha256sum`.
- `SOURCES.origin` names the fork's tag (`fork_tag`), the commit it points to (`fork_commit`) and the core commit
  the fork commit is based on (`core_commit`).

The copied files keep the paths of the fork in their header comments (`contrib/pg_wait_event_tracing/...`). This
repository's own files are the makefiles, `t/000_regress.pl`, `tools/`, the CI workflow and the documentation.

To check the copies:

```
tools/check-sources.sh --offline
```

checks every hash, that every tracked file of the copied kinds is listed, and that each listed file is a regular
file with mode 100644 in the index. Without `--offline` it also fetches the fork commit from the fork
(`--fork <URL or path>`; the default is the fork's public URL), regenerates both files from it with
`tools/gen-sources-sha256.sh` and compares them, compares the committed blob of every listed file with the
fork's, and checks that the fork commit changes no core file of `core_commit` outside the module's directories.
CI runs it on every push.

`tools/gen-sources-sha256.sh --extract <dir> <fork clone> <tag>` writes the copied files and both `SOURCES` files
from a fork commit; that is how this repository's copies are made.

The tools need `bash`, `git` and GNU `sha256sum` (coreutils).

## License

PostgreSQL License, see `LICENSE`.
