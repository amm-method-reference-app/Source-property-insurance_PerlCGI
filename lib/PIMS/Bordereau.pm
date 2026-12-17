package PIMS::Bordereau;
# Reinsurance bordereau and claims ageing. The bordereau lists every cession per treaty with the
# policy it came from, and totals ceded amounts per reinsurer so the two can be reconciled. Claims
# ageing buckets open claims by the days since their loss date, as of a given date.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(iso_date);
use PIMS::Report;
use PIMS::DB;

# Bucket labels in order; a claim falls in the first bucket whose upper bound it does not exceed.
my @AGE_BUCKETS = ([30, '0-30 days'], [60, '31-60 days'], [90, '61-90 days'], [999999, 'Over 90 days']);

sub bordereau_rows {
    my ($dbh, $user, $treaty_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $where = '';
    my @args;
    if (defined $treaty_id && length $treaty_id) {
        die "Treaty id must be a number\n" unless $treaty_id =~ /^\d+$/;
        $where = 'WHERE t.treaty_id = ?';
        push @args, $treaty_id;
    }
    return $dbh->selectall_arrayref(
        qq{SELECT t.reinsurer, t.treaty_id, p.policy_no, p.sum_insured_cents, c.ceded_cents
           FROM cessions c JOIN treaties t ON t.treaty_id = c.treaty_id
           JOIN policies p ON p.policy_id = c.policy_id $where
           ORDER BY t.reinsurer, t.treaty_id, p.policy_no},
        { Slice => {} }, @args);
}

sub bordereau_csv {
    my ($dbh, $user, $treaty_id) = @_;
    my $rows = bordereau_rows($dbh, $user, $treaty_id);
    my $body = [ map { [ $_->{reinsurer}, $_->{treaty_id}, $_->{policy_no},
                         PIMS::Money::format_cents($_->{sum_insured_cents}),
                         PIMS::Money::format_cents($_->{ceded_cents}) ] } @$rows ];
    return PIMS::Report::to_csv([qw(Reinsurer Treaty Policy SumInsured Ceded)], $body);
}

# Total ceded per reinsurer, from the same rows the bordereau lists.
sub totals_by_reinsurer {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = bordereau_rows($dbh, $user);
    my %total;
    $total{ $_->{reinsurer} } += $_->{ceded_cents} for @$rows;
    return [ map { +{ reinsurer => $_, ceded_cents => $total{$_} } } sort keys %total ];
}

# Open claims grouped by age since loss, as of $as_of.
sub claims_ageing {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('As-of date', $as_of);
    my $rows = $dbh->selectall_arrayref(
        q{SELECT claim_id, CAST(julianday(?) - julianday(loss_date) AS INTEGER) AS age_days,
                 reserve_cents - paid_cents AS outstanding_cents
          FROM claims WHERE status = 'OPEN' AND loss_date <= ?},
        undef, $as_of, $as_of);
    my %bucket = map { $_->[1] => { label => $_->[1], count => 0, outstanding_cents => 0 } } @AGE_BUCKETS;
    for my $r (@$rows) {
        my $age = $r->[1];
        $age = 0 if $age < 0;
        my $label = (grep { $age <= $_->[0] } @AGE_BUCKETS)[0][1];
        $bucket{$label}{count}++;
        $bucket{$label}{outstanding_cents} += $r->[2];
    }
    return [ map { $bucket{ $_->[1] } } @AGE_BUCKETS ];
}

1;
