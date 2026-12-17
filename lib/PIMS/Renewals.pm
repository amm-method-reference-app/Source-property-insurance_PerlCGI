package PIMS::Renewals;
# Renewal pricing. For each bound policy ending within a window, the renewal premium is priced with
# the current rating factors and the property's risk band is recorded. A policy is priced at most
# once per pricing date, so rerunning on the same day changes nothing; a later date reprices it.
# Policies that already have a successor are skipped.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Policy;
use PIMS::Validate qw(iso_date bounded_int);
use PIMS::DB;

sub price_due {
    my ($dbh, $user, $today, $days_ahead) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    iso_date('Pricing date', $today);
    bounded_int('Days ahead', $days_ahead, 1, 365);
    my $rows = $dbh->selectall_arrayref(
        q{SELECT p.policy_id, p.sum_insured_cents, pr.property_id, pr.construction, pr.year_built
          FROM policies p JOIN properties pr ON pr.property_id = p.property_id
          WHERE p.status = 'BOUND' AND p.end_date >= ? AND p.end_date <= date(?, '+' || ? || ' days')
            AND p.policy_id NOT IN (SELECT renewed_from FROM policies WHERE renewed_from IS NOT NULL)
            AND NOT EXISTS (SELECT 1 FROM renewal_quotes q WHERE q.policy_id = p.policy_id AND q.priced_on = ?)
          ORDER BY p.policy_id},
        { Slice => {} }, $today, $today, int($days_ahead), $today);
    my $rating = PIMS::Policy::load_rating($dbh);
    my $year = substr($today, 0, 4);
    return PIMS::DB::transact($dbh, sub {
        my $n = 0;
        for my $r (@$rows) {
            my $premium = PIMS::Policy::calculate_premium(
                sum_insured_cents => $r->{sum_insured_cents}, construction => $r->{construction},
                property_age => $year - $r->{year_built}, rating => $rating);
            my $risk = PIMS::Policy::_risk_for($dbh, { property_id => $r->{property_id},
                construction => $r->{construction}, year_built => $r->{year_built} });
            $dbh->do(q{INSERT INTO renewal_quotes (policy_id, premium_cents, risk_band, priced_on) VALUES (?,?,?,?)
                       ON CONFLICT (policy_id) DO UPDATE SET premium_cents = excluded.premium_cents,
                       risk_band = excluded.risk_band, priced_on = excluded.priced_on},
                     undef, $r->{policy_id}, $premium, $risk->{band}, $today);
            $n++;
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'renewal.price', 'policy', undef) if $n;
        return $n;
    });
}

sub quotes_for {
    my ($dbh, $user, $priced_on) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('Pricing date', $priced_on);
    return $dbh->selectall_arrayref(
        q{SELECT p.policy_no, q.premium_cents, q.risk_band, q.priced_on
          FROM renewal_quotes q JOIN policies p ON p.policy_id = q.policy_id
          WHERE q.priced_on = ? ORDER BY p.policy_no},
        { Slice => {} }, $priced_on);
}

1;
