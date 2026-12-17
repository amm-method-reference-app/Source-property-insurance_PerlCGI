#!/usr/bin/perl
# Tests for renewal invitations: only bound policies are invited, the deadline is 20 working days
# (weekends and holidays skipped), one invitation per policy per date, one response only, no
# response after the deadline, and the batch lapse leaves answered invitations alone.
# Throwaway database built from the real schema. Run: perl t/invitation.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Invitation;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/inv.db", '', '', { RaiseError => 1, PrintError => 0 });
END { $dbh->disconnect if $dbh }
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});

my %u;
for my $spec (['uw', 'UNDERWRITER'], ['admin', 'ADMIN'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, @$spec[0, 0, 1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

$dbh->do(q{INSERT INTO customers (last_name, first_name) VALUES ('Invite','Ivy')});
my $cust = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
$dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
           VALUES (?,'5 Offer Road','Inviteton','IV5 5OR','MASONRY',1999,30000000)}, undef, $cust);
my $prop = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
sub policy {
    my ($no, $status) = @_;
    $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents, premium_cents,
               deductible_cents, start_date, end_date) VALUES (?,?,?,?,30000000,80000,50000,'2026-07-01','2027-07-01')},
             undef, $no, $cust, $prop, $status);
    return $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
}
my $bound = policy('INV-B', 'BOUND');
my $quoted = policy('INV-Q', 'QUOTED');

# Sending.
my $sent = PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-06-01', '');
is($sent->{respond_by}, '2026-06-29', 'deadline is 20 working days after the send date');
my $hol_sent = PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-06-02', '2026-06-08,2026-06-15');
is($hol_sent->{respond_by}, '2026-07-02', 'two listed holidays move the 30 June deadline to 2 July');
eval { PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-06-01', '') };
like($@, qr/already invited on 2026-06-01/, 'a second invitation on the same date is refused');
eval { PIMS::Invitation::send($dbh, $u{uw}, $quoted, '2026-06-01', '') };
like($@, qr/only to BOUND policies/, 'a quoted policy is not invited');
eval { PIMS::Invitation::send($dbh, $u{uw}, 99999, '2026-06-01', '') };
like($@, qr/Policy not found/, 'unknown policy refused');
eval { PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-02-30', '') };
like($@, qr/not a real calendar date/, 'an impossible send date is refused');
eval { PIMS::Invitation::send($dbh, $u{viewer}, $bound, '2026-06-03', '') };
like($@, qr/Access denied/, 'viewer cannot send invitations');

# Responding.
my $inv = $sent->{invitation_id};
eval { PIMS::Invitation::respond($dbh, $u{uw}, $inv, 'MAYBE', '2026-06-05') };
like($@, qr/Response must be one of/, 'a response other than accepted or declined is refused');
PIMS::Invitation::respond($dbh, $u{uw}, $inv, 'ACCEPTED', '2026-06-05');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $inv),
   'ACCEPTED', 'acceptance is recorded');
eval { PIMS::Invitation::respond($dbh, $u{uw}, $inv, 'DECLINED', '2026-06-06') };
like($@, qr/already has a response \(ACCEPTED\)/, 'a second response is refused');

# A response after the deadline is refused; a response on the deadline day is accepted.
my $late_resp = PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-06-03', '');   # deadline 2026-07-01
eval { PIMS::Invitation::respond($dbh, $u{uw}, $late_resp->{invitation_id}, 'ACCEPTED', '2026-07-02') };
like($@, qr/deadline \(2026-07-01\) has passed/, 'a response after the deadline is refused');
my $on_deadline = PIMS::Invitation::respond($dbh, $u{uw}, $late_resp->{invitation_id}, 'DECLINED', '2026-07-01');
is($on_deadline, 'DECLINED', 'a response on the deadline day is accepted');

# Lapse: an unanswered invitation past its deadline lapses; answered ones do not change.
my $late = PIMS::Invitation::send($dbh, $u{uw}, $bound, '2026-03-02', '');
my $n = PIMS::Invitation::lapse_overdue($dbh, $u{admin}, '2026-12-01');
# Unanswered and past deadline: the 2 June send ($hol_sent) and the 2 March send ($late). The 1 June
# send was accepted, and the 3 June send was declined on its deadline, so neither lapses.
is($n, 2, 'exactly the two unanswered invitations past their deadline lapse');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $late->{invitation_id}),
   'LAPSED', 'the unanswered March invitation is marked lapsed');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $hol_sent->{invitation_id}),
   'LAPSED', 'the unanswered 2 June invitation (deadline 2 July) is marked lapsed');
is($dbh->selectrow_array(q{SELECT response FROM renewal_invitations WHERE invitation_id = ?}, undef, $inv),
   'ACCEPTED', 'an accepted invitation is never changed by the lapse run');
is(PIMS::Invitation::lapse_overdue($dbh, $u{admin}, '2026-12-01'), 0, 'running the lapse again changes nothing');
eval { PIMS::Invitation::lapse_overdue($dbh, $u{uw}, '2026-12-01') };
like($@, qr/Access denied/, 'underwriter cannot run the lapse job');

# History.
my $hist = PIMS::Invitation::for_policy($dbh, $u{viewer}, $bound);
is(scalar @$hist, 4, 'all four invitations on the policy are listed');
is($hist->[0]{sent_on}, '2026-03-02', 'history is ordered by send date');

done_testing();
