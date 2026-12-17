package PIMS::ClaimSLA;
# Claim service levels. A claim must have its first activity (any claim note or assignment) within
# the first-response target, and must be settled or closed within the settlement target from the
# loss date. Breaches are reported with the days late, so claims handlers can see what needs
# attention first. Targets come from configuration and are passed in, never hard-coded in queries.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(iso_date bounded_int);

our $FIRST_RESPONSE_DAYS_DEFAULT = 5;
our $SETTLE_DAYS_DEFAULT         = 90;

# Whole days from $from to $to (both ISO dates), negative when $to is earlier.
sub days_between {
    my ($from, $to) = @_;
    my ($y1, $m1, $d1) = $from =~ /^(\d{4})-(\d{2})-(\d{2})$/ or die "Bad date '$from'\n";
    my ($y2, $m2, $d2) = $to   =~ /^(\d{4})-(\d{2})-(\d{2})$/ or die "Bad date '$to'\n";
    my $j1 = _jdn($y1, $m1, $d1);
    my $j2 = _jdn($y2, $m2, $d2);
    return $j2 - $j1;
}

# Julian day number from a Gregorian calendar date (integer arithmetic, no time-zone issues).
sub _jdn {
    my ($y, $m, $d) = @_;
    my $a = int((14 - $m) / 12);
    my $yy = $y + 4800 - $a;
    my $mm = $m + 12 * $a - 3;
    return $d + int((153 * $mm + 2) / 5) + 365 * $yy + int($yy / 4) - int($yy / 100) + int($yy / 400) - 32045;
}

# Open claims that have breached a target as of $as_of. Each breach row:
# { claim_id, claim_no, loss_date, age_days, first_response_breach, days_over_response, settle_breach, days_over_settle }.
sub breaches {
    my ($dbh, $user, $as_of, %t) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $date = iso_date('As-of date', $as_of);
    my $resp = bounded_int('First-response target', $t{first_response_days} // $FIRST_RESPONSE_DAYS_DEFAULT, 1, 365);
    my $settle = bounded_int('Settlement target', $t{settle_days} // $SETTLE_DAYS_DEFAULT, 1, 730);

    my $claims = $dbh->selectall_arrayref(
        q{SELECT c.claim_id, c.claim_no, c.loss_date, c.status,
                 (SELECT MIN(a.created_at) FROM claim_activity a WHERE a.claim_id = c.claim_id) AS first_touch,
                 c.settled_at
          FROM claims c WHERE c.loss_date <= ? ORDER BY c.loss_date, c.claim_id},
        { Slice => {} }, $date);

    my @out;
    for my $c (@$claims) {
        my $age = days_between($c->{loss_date}, $date);
        my $touched = $c->{first_touch} ? substr($c->{first_touch}, 0, 10) : undef;
        my $resp_late = !$touched ? ($age - $resp) : (days_between($c->{loss_date}, $touched) - $resp);
        my $resp_breach = (!$touched && $age > $resp) || ($touched && $resp_late > 0) ? 1 : 0;
        my $settle_late = $age - $settle;
        my $settle_breach = ($c->{status} eq 'OPEN' && $settle_late > 0) ? 1 : 0;
        next unless $resp_breach || $settle_breach;
        push @out, {
            claim_id => $c->{claim_id}, claim_no => $c->{claim_no}, loss_date => $c->{loss_date},
            age_days => $age,
            first_response_breach => $resp_breach,
            days_over_response => $resp_breach ? ($touched ? $resp_late : $age - $resp) : 0,
            settle_breach => $settle_breach,
            days_over_settle => $settle_breach ? $settle_late : 0,
        };
    }
    return \@out;
}

# Summary: counts of breaches by type, and the worst (oldest) open claim.
sub summary {
    my ($dbh, $user, $as_of, %t) = @_;
    my $rows = breaches($dbh, $user, $as_of, %t);
    my $resp = scalar grep { $_->{first_response_breach} } @$rows;
    my $settle = scalar grep { $_->{settle_breach} } @$rows;
    my ($worst) = sort { $b->{age_days} <=> $a->{age_days} } @$rows;
    return { total => scalar @$rows, response_breaches => $resp, settle_breaches => $settle,
             worst_claim => $worst ? $worst->{claim_no} : undef,
             worst_age_days => $worst ? $worst->{age_days} : 0 };
}

1;
