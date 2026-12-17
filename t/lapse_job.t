#!/usr/bin/perl
# Tests for the scheduled invitation lapse job: unanswered invitations past their deadline lapse,
# answered and not-yet-due ones do not, a second run changes nothing, the run is logged to job_runs
# as OK, and the job is registered in the batch runner's schedule.
# Throwaway database built from the real schema. Run: perl t/lapse_job.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Jobs;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/lapse.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
$dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES ('sys','sys','ADMIN','s','h')});
my $sys = $dbh->last_insert_id(undef, undef, 'users', 'user_id');

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Lapse','Job')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'1 Job Row','Batchton','BT1 1JR','MASONRY',1995,30000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
$dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
           deductible_cents, start_date, end_date) VALUES ('JOB-1',?,?,'BOUND',30000000,80000,50000,'2026-01-01','2027-01-01')},
         undef, $cust, $prop);
my $pol = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');

# Invitations: overdue and unanswered (lapses); overdue and answered (kept); not yet due (kept).
sub inv {
    my ($sent, $due, $response) = @_;
    $dbh->do(q{INSERT INTO renewal_invitations (policy_id, sent_on, respond_by, response, responded_on) VALUES (?,?,?,?,?)},
             undef, $pol, $sent, $due, $response, $response ? $due : undef);
    return $dbh->last_insert_id(undef, undef, 'renewal_invitations', 'invitation_id');
}
my $overdue_open = inv('2026-03-01', '2026-03-30', undef);
my $overdue_answered = inv('2026-03-02', '2026-03-31', 'ACCEPTED');
my $not_due = inv('2026-06-20', '2026-07-20', undef);

my $r = PIMS::Jobs::lapse_invitations($dbh, '2026-06-30');
is($r->{status}, 'OK', 'the lapse job succeeds');
is($r->{lapsed}, 1, 'exactly one overdue unanswered invitation lapses');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $overdue_open),
   'LAPSED', 'the overdue unanswered invitation is marked lapsed');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $overdue_answered),
   'ACCEPTED', 'an answered invitation is never changed');
ok(!defined $dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $not_due),
   'an invitation not yet due stays unanswered');

my $again = PIMS::Jobs::lapse_invitations($dbh, '2026-06-30');
is($again->{lapsed}, 0, 'a second run lapses nothing more');

is($dbh->selectrow_array(q{SELECT status FROM job_runs WHERE job_name = 'lapse_invitations' ORDER BY job_run_id DESC LIMIT 1}),
   'OK', 'the run is logged as OK in job_runs');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM job_runs WHERE job_name = 'lapse_invitations'}), 2,
   'both runs are logged');

# The batch runner must schedule the job.
my $runner = do { local $/; open my $f, '<', "$Bin/../bin/run_jobs.pl" or die $!; <$f> };
like($runner, qr/\[ lapse_invitations\s+=>/, 'the batch runner schedules lapse_invitations');
my $pos_lapse = index($runner, 'lapse_invitations   =>');
my $pos_purge = index($runner, 'purge_notifications =>');
ok($pos_lapse > 0 && $pos_lapse < $pos_purge, 'the lapse runs before notifications are purged');

done_testing();
