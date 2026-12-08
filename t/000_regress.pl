
# Copyright (c) 2026, PostgreSQL Global Development Group

# Run the module's SQL regression scripts under PGXS.
#
# PGXS has no "make check", and "make installcheck" with REGRESS would run
# the scripts against a running server that does not preload the module.
# This test starts its own node with pg_wait_event_tracing.conf appended (as
# --temp-config does in the fork's in-tree "make check") and runs pg_regress
# against it.  The working directory is the repository root: PGXS's
# prove_installcheck changes to it before it runs prove.
use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;
$node->append_conf('postgresql.conf',
	slurp_file('pg_wait_event_tracing.conf'));
$node->start;

# --outputdir points to the path where to place the output files.
my $outputdir = $PostgreSQL::Test::Utils::tmp_check . '/regress';

my $rc = system_log(
	$ENV{PG_REGRESS},
	'--bindir=',
	'--host=' . $node->host,
	'--port=' . $node->port,
	'--dbname=contrib_regression',
	'--inputdir=.',
	'--expecteddir=.',
	"--outputdir=$outputdir",
	'pg_wait_event_tracing',
	'pg_wait_event_tracing_trace',
	'pg_wait_event_tracing_totals');

# Dump out the regression diffs file, if there is one
if ($rc != 0)
{
	my $diffs = "$outputdir/regression.diffs";
	if (-e $diffs)
	{
		diag("=== dumping $diffs ===\n" . slurp_file($diffs) . "=== EOF ===");
	}
}

# Report results
is($rc, 0, 'regression tests pass');

$node->stop;

done_testing();
