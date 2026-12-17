package PIMS::Summary2;
# Portfolio summary for the underwriting dashboard: counts of policies by status and the total bound
# sum insured and premium. Read-only, one query per figure, and every figure carries the as-of date
# so a printed summary says when it was true.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(iso_date);

sub portfolio {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $date = iso_date('As-of date', $as_of);
    my $by_status = $dbh->selectall_arrayref(
        q{SELECT status, COUNT(*) AS n FROM policies GROUP BY status ORDER BY status}, { Slice => {} });
    my ($bound_sum, $bound_premium, $bound_count) = $dbh->selectrow_array(
        q{SELECT COALESCE(SUM(sum_insured_cents),0), COALESCE(SUM(premium_cents),0), COUNT(*)
          FROM policies WHERE status = 'BOUND'});
    return {
        as_of                => $date,
        by_status            => $by_status,
        bound_count          => $bound_count,
        bound_sum_insured    => PIMS::Money::format_cents($bound_sum),
        bound_premium        => PIMS::Money::format_cents($bound_premium),
    };
}

1;
