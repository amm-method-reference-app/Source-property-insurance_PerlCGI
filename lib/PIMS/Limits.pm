package PIMS::Limits;
# Cover limit control. Claim payments on a policy must never exceed its sum insured, and a claim's
# paid amount must never exceed its reserve. The payment path already enforces these rules; this
# module is the independent check, run as a report, so the claims team can see any breach that
# slipped in through an older or imported record. A breach is reported, never corrected here.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;

# Policies whose total claim payments exceed the sum insured. Each row:
# { policy_id, policy_no, sum_insured_cents, paid_cents, excess_cents }.
sub policy_breaches {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT p.policy_id, p.policy_no, p.sum_insured_cents,
                 COALESCE(SUM(c.paid_cents), 0) AS paid_cents
          FROM policies p LEFT JOIN claims c ON c.policy_id = p.policy_id
          GROUP BY p.policy_id
          HAVING COALESCE(SUM(c.paid_cents), 0) > p.sum_insured_cents
          ORDER BY p.policy_id}, { Slice => {} });
    for my $r (@$rows) {
        $r->{excess_cents} = $r->{paid_cents} - $r->{sum_insured_cents};
    }
    return $rows;
}

# Claims whose paid amount exceeds the reserve held on them.
sub reserve_breaches {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT claim_id, claim_no, reserve_cents, paid_cents FROM claims
          WHERE paid_cents > reserve_cents ORDER BY claim_id}, { Slice => {} });
    for my $r (@$rows) {
        $r->{excess_cents} = $r->{paid_cents} - $r->{reserve_cents};
    }
    return $rows;
}

# Headroom left on a policy for further claim payments: sum insured less paid to date, never
# negative. Used on the claims screen before a payment is entered.
sub headroom_cents {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my ($sum, $paid) = $dbh->selectrow_array(
        q{SELECT p.sum_insured_cents, COALESCE(SUM(c.paid_cents), 0)
          FROM policies p LEFT JOIN claims c ON c.policy_id = p.policy_id
          WHERE p.policy_id = ? GROUP BY p.policy_id}, undef, $policy_id);
    die "Policy not found\n" unless defined $sum;
    my $left = $sum - $paid;
    return $left < 0 ? 0 : $left;
}

# Summary counts for the dashboard.
sub summary {
    my ($dbh, $user) = @_;
    my $p = policy_breaches($dbh, $user);
    my $r = reserve_breaches($dbh, $user);
    return { policy_breaches => scalar @$p, reserve_breaches => scalar @$r,
             total_excess_cents => _sum(map { $_->{excess_cents} } @$p, @$r) };
}

sub _sum {
    my $t = 0;
    $t += $_ for @_;
    return $t;
}

1;
