#!/usr/bin/perl
# Tests for rating-factor and lookup administration, and session administration.
# Runs on a throwaway database built from the real schema. Run: perl t/admin_ops.t
use strict;
use warnings;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use lib "$Bin/../lib";
use Test::More;
use DBI;
use PIMS::Security;
use PIMS::Ratings;
use PIMS::Sessions;

my $dir = tempdir(CLEANUP => 1);
my $dbh = DBI->connect("dbi:SQLite:dbname=$dir/admin.db", '', '', { RaiseError => 1, PrintError => 0 });
$dbh->do('PRAGMA foreign_keys = ON');
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
$dbh->do($_) for grep { /\S/ } split /;\s*\n/, $schema;
$dbh->do(q{INSERT INTO pims_meta (key, value) VALUES ('demo_marker', 'PIMS-DEMO-DATABASE')});
for my $row (['BASE_RATE_BP', '', 0, 35], ['CONSTRUCTION_PCT', 'MASONRY', 0, 100], ['CONSTRUCTION_PCT', 'FRAME', 0, 130],
             ['CONSTRUCTION_PCT', 'STEEL', 0, 90], ['AGE_PCT', 'age', 0, 100], ['AGE_PCT', 'age', 21, 110]) {
    $dbh->do(q{INSERT INTO rating_factors (factor_type, factor_key, min_value, value) VALUES (?,?,?,?)}, undef, @$row);
}

my %u;
for my $spec (['admin', 'ADMIN'], ['uw', 'UNDERWRITER'], ['viewer', 'VIEWER']) {
    my ($salt, $hash) = PIMS::Security::hash_password('Pw-Test-2005!');
    $dbh->do(q{INSERT INTO users (username, full_name, role, password_salt, password_hash) VALUES (?,?,?,?,?)},
             undef, $spec->[0], $spec->[0], $spec->[1], $salt, $hash);
    $u{ $spec->[0] } = { user_id => $dbh->last_insert_id(undef, undef, 'users', 'user_id'), role => $spec->[1] };
}

# ---- Rating factors ----
is(scalar @{ PIMS::Ratings::list_factors($dbh, $u{viewer}) }, 6, 'factors listed for report readers');
is(PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'CONSTRUCTION_PCT', key => 'STEEL', min_value => 0, value => 95), 95,
   'construction factor updated');
is($dbh->selectrow_array(q{SELECT value FROM rating_factors WHERE factor_type = 'CONSTRUCTION_PCT' AND factor_key = 'STEEL'}),
   95, 'updated factor stored');
is(PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'AGE_PCT', key => 'age', min_value => 51, value => 120), 120,
   'new age band added');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{uw}, type => 'BASE_RATE_BP', key => '', value => 40); 1 }, 'underwriter cannot change rates');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'BOGUS', key => '', value => 40); 1 }, 'unknown factor type refused');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'CONSTRUCTION_PCT', key => 'WOOD', value => 100); 1 },
   'construction key outside the list refused');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'BASE_RATE_BP', key => '', value => 0); 1 }, 'zero rate refused');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'BASE_RATE_BP', key => '', value => 9999); 1 }, 'rate above range refused');
ok(!eval { PIMS::Ratings::set_factor($dbh, $u{admin}, type => 'AGE_PCT', key => 'age', min_value => 'x', value => 100); 1 },
   'non-numeric minimum value refused');
ok(PIMS::Ratings::remove_factor($dbh, $u{admin}, type => 'AGE_PCT', key => 'age', min_value => 51), 'extra age band removed');
ok(!eval { PIMS::Ratings::remove_factor($dbh, $u{admin}, type => 'BASE_RATE_BP', key => '', min_value => 0); 1 },
   'the last base rate cannot be removed');
like($@, qr/last BASE_RATE_BP factor/, 'refusal explains the last-factor rule');
ok(!eval { PIMS::Ratings::remove_factor($dbh, $u{admin}, type => 'AGE_PCT', key => 'age', min_value => 99); 1 },
   'removing a missing band is refused');

# ---- Lookups ----
ok(PIMS::Ratings::set_lookup($dbh, $u{admin}, 'construction', 'BRICK', 'Brick'), 'lookup added');
is(scalar @{ PIMS::Ratings::lookups_in($dbh, $u{viewer}, 'construction') }, 1, 'lookup listed');
PIMS::Ratings::set_lookup($dbh, $u{admin}, 'construction', 'BRICK', 'Brick (solid)');
is($dbh->selectrow_array(q{SELECT label FROM lookups WHERE category = 'construction' AND code = 'BRICK'}),
   'Brick (solid)', 'relabelling a lookup updates it in place');
ok(!eval { PIMS::Ratings::set_lookup($dbh, $u{admin}, 'Bad Category', 'X', 'x'); 1 }, 'bad category refused');
ok(!eval { PIMS::Ratings::set_lookup($dbh, $u{admin}, 'construction', 'lower', 'x'); 1 }, 'lowercase code refused');
ok(!eval { PIMS::Ratings::set_lookup($dbh, $u{admin}, 'construction', 'OK', ''); 1 }, 'blank label refused');
ok(!eval { PIMS::Ratings::set_lookup($dbh, $u{uw}, 'construction', 'NEW', 'New'); 1 }, 'underwriter cannot edit lookups');

# ---- Sessions ----
my $now = '2026-06-01 12:00:00';
my $live = 'a' x 40;
my $stale = 'b' x 40;
$dbh->do(q{INSERT INTO sessions (session_id, user_id, created_at, expires_at, csrf_token) VALUES (?,?,?,?,?)},
         undef, $live, $u{uw}{user_id}, '2026-06-01 11:00:00', '2026-06-01 13:00:00', 'c' x 40);
$dbh->do(q{INSERT INTO sessions (session_id, user_id, created_at, expires_at, csrf_token) VALUES (?,?,?,?,?)},
         undef, $stale, $u{viewer}{user_id}, '2026-05-01 09:00:00', '2026-05-01 10:00:00', 'd' x 40);
is(scalar @{ PIMS::Sessions::active_sessions($dbh, $u{admin}, $now) }, 1, 'only unexpired sessions are listed');
ok(!eval { PIMS::Sessions::active_sessions($dbh, $u{uw}, $now); 1 }, 'underwriter cannot list sessions');
ok(!eval { PIMS::Sessions::end_session($dbh, $u{admin}, $live, $live); 1 }, 'admin cannot end own session from here');
ok(PIMS::Sessions::end_session($dbh, $u{admin}, $live, 'z' x 40), 'admin ends another session');
ok(!eval { PIMS::Sessions::end_session($dbh, $u{admin}, $live, undef); 1 }, 'ended session cannot be ended again');
ok(!eval { PIMS::Sessions::end_session($dbh, $u{admin}, 'not-a-session', undef); 1 }, 'malformed session id refused');
is(PIMS::Sessions::purge_expired($dbh, $u{admin}, $now), 1, 'expired session purged');
is($dbh->selectrow_array(q{SELECT COUNT(*) FROM sessions}), 0, 'no sessions remain');

# ---- Login review ----
for my $i (1 .. 3) {
    $dbh->do(q{INSERT INTO login_log (username, outcome, logged_at) VALUES ('target','BAD_PASSWORD','2026-06-01 10:00:0' || ?)}, undef, $i);
}
$dbh->do(q{INSERT INTO login_log (username, outcome) VALUES ('occasional','BAD_PASSWORD')});
$dbh->do(q{INSERT INTO login_log (username, outcome) VALUES ('target','OK')});
my $sus = PIMS::Sessions::suspicious_logins($dbh, $u{admin}, 3);
is(scalar @$sus, 1, 'one name reaches the failure threshold');
is($sus->[0]{username}, 'target', 'the repeated name is flagged');
is($sus->[0]{failures}, 3, 'successful logins are not counted as failures');
ok(!eval { PIMS::Sessions::suspicious_logins($dbh, $u{uw}, 3); 1 }, 'underwriter cannot read login review');
ok(!eval { PIMS::Sessions::suspicious_logins($dbh, $u{admin}, 0); 1 }, 'zero threshold refused');

$dbh->disconnect;
done_testing();
