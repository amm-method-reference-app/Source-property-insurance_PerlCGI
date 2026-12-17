package PIMS::Policy;
# Quote, underwriting referral, bind, cancel, reinstate and endorsement of policies.
# Status transitions are enforced here (the trusted boundary), not only in the UI.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::History;
use PIMS::Risk;
use PIMS::DB;
use PIMS::Checklist;

# Allowed status transitions. A key may only move to a value listed for it.
my %TRANSITIONS = (
    QUOTED    => { BOUND => 1, REFERRED => 1, DECLINED => 1 },
    REFERRED  => { BOUND => 1, DECLINED => 1 },
    BOUND     => { CANCELLED => 1, EXPIRED => 1, LAPSED => 1 },
    CANCELLED => { BOUND => 1 },    # reinstatement
    LAPSED    => { BOUND => 1 },    # reinstated once arrears are paid
    EXPIRED   => {},
    DECLINED  => {},
);

sub can_transition {
    my ($from, $to) = @_;
    return exists $TRANSITIONS{$from} && $TRANSITIONS{$from}{$to} ? 1 : 0;
}

# Premium in cents from basis-point rate on sum insured, adjusted by construction and age.
# Pure function so it can be unit-tested without a database.
# Default factors, used to seed the rating_factors table. At run time the table is authoritative
# when a database handle is supplied; these defaults keep the pure function usable in isolation.
our %DEFAULT_RATING = (
    BASE_RATE_BP     => { '' => 35 },
    CONSTRUCTION_PCT => { MASONRY => 100, FRAME => 130, STEEL => 90 },
    AGE_PCT          => { 0 => 100, 21 => 110, 51 => 120 },   # minimum age in years -> percent
);

sub load_rating {
    my ($dbh) = @_;
    my %r;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT factor_type, factor_key, min_value, value FROM rating_factors ORDER BY factor_type, min_value});
    for my $row (@$rows) {
        my ($type, $key, $min, $val) = @$row;
        $r{$type}{ $type eq 'AGE_PCT' ? $min : $key } = $val;
    }
    return %r ? \%r : \%DEFAULT_RATING;
}

sub calculate_premium {
    my (%a) = @_;
    my $r = $a{rating} // \%DEFAULT_RATING;
    my $rate_bp = $r->{BASE_RATE_BP}{''} // $DEFAULT_RATING{BASE_RATE_BP}{''};
    my $factor = $r->{CONSTRUCTION_PCT}{ $a{construction} // '' };
    die "Unknown construction\n" unless defined $factor;
    my $age = $a{property_age} // 0;
    # AGE_PCT maps a minimum age to a percentage; the highest minimum not above the age applies.
    my $age_factor = 100;
    for my $min (sort { $a <=> $b } keys %{ $r->{AGE_PCT} }) {
        $age_factor = $r->{AGE_PCT}{$min} if $age >= $min;
    }
    my $base = PIMS::Money::percent_of($a{sum_insured_cents}, $rate_bp);
    my $premium = PIMS::Money::percent_of(PIMS::Money::percent_of($base, $factor * 100), $age_factor * 100);
    return $premium < 1 ? 1 : $premium;
}

sub _next_policy_no {
    my ($dbh) = @_;
    my ($n) = $dbh->selectrow_array(q{SELECT COALESCE(MAX(policy_id), 0) + 1 FROM policies});
    return sprintf('POL-%06d', $n);
}

sub quote {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $prop = $dbh->selectrow_hashref(
        q{SELECT property_id, customer_id, construction, year_built, replacement_value_cents, postcode
          FROM properties WHERE property_id = ?}, undef, $a{property_id});
    die "Property not found\n" unless $prop;
    # Moratoriums block new quotes for a postcode area; checked here so every quote path honours them.
    my $pc = uc($prop->{postcode} // '');
    $pc =~ s/\s+//g;
    my ($blocked) = $dbh->selectrow_array(
        q{SELECT postcode_prefix FROM moratoriums WHERE active = 1 AND ? LIKE postcode_prefix || '%'
          ORDER BY length(postcode_prefix) DESC LIMIT 1}, undef, $pc);
    die "New quotes are suspended for postcode area $blocked\n" if defined $blocked;
    my $sum = PIMS::Money::parse_cents($a{sum_insured});
    die "Sum insured must be positive\n" unless $sum > 0;
    die "Sum insured cannot exceed replacement value\n" if $sum > $prop->{replacement_value_cents};
    my $deductible = PIMS::Money::parse_cents($a{deductible} // '250');
    die "Deductible cannot be negative\n" if $deductible < 0;
    my $start = $a{start_date} // '';
    my $end = $a{end_date} // '';
    die "Dates must be YYYY-MM-DD\n" unless $start =~ /^\d{4}-\d{2}-\d{2}$/ && $end =~ /^\d{4}-\d{2}-\d{2}$/;
    die "End date must be after start date\n" unless $end gt $start;

    my $age = (localtime)[5] + 1900 - $prop->{year_built};
    my $premium = calculate_premium(
        sum_insured_cents => $sum, construction => $prop->{construction}, property_age => $age);
    my $threshold = $a{cfg}->get('referral_premium_cents');
    # Risk score from the property record and its prior claims. A HIGH band refers the quote; the score
    # is stored on the policy so the referral reason can be shown to the underwriter.
    my $risk = _risk_for($dbh, $prop);
    my $status = ($premium > $threshold || $risk->{band} eq 'HIGH') ? 'REFERRED' : 'QUOTED';

    return PIMS::DB::transact($dbh, sub {
        my $no = _next_policy_no($dbh);
        $dbh->do(q{INSERT INTO policies (policy_no, customer_id, property_id, status, sum_insured_cents,
                   premium_cents, deductible_cents, start_date, end_date, risk_score) VALUES (?,?,?,?,?,?,?,?,?,?)},
                 undef, $no, $prop->{customer_id}, $prop->{property_id}, $status, $sum, $premium,
                 $deductible, $start, $end, $risk->{score});
        my $id = $dbh->last_insert_id(undef, undef, 'policies', 'policy_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'policy.quote', 'policy', $id);
        return { policy_id => $id, policy_no => $no, status => $status, premium_cents => $premium,
                 risk_score => $risk->{score}, risk_band => $risk->{band}, risk_reasons => $risk->{reasons} };
    });
}

# Builds the risk inputs for a property from its record and the claims on its policies.
sub _risk_for {
    my ($dbh, $prop) = @_;
    my ($claims) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM claims c JOIN policies p ON p.policy_id = c.policy_id WHERE p.property_id = ?},
        undef, $prop->{property_id});
    my $p = $dbh->selectrow_hashref(q{SELECT flood_zone, alarm, roof_year FROM properties WHERE property_id = ?},
                                    undef, $prop->{property_id}) // {};
    my $r = PIMS::Risk::score(
        construction => $prop->{construction}, flood_zone => $p->{flood_zone} // 'LOW',
        alarm => $p->{alarm} // 0, roof_year => $p->{roof_year}, year_built => $prop->{year_built},
        as_of_year => (localtime)[5] + 1900, prior_claims => $claims // 0);
    return { score => $r->{score}, band => PIMS::Risk::band($r->{score}), reasons => $r->{reasons} };
}

sub _set_status {
    my ($dbh, $user, $policy_id, $to, $action) = @_;
    my $cur = $dbh->selectrow_hashref(q{SELECT policy_id, status FROM policies WHERE policy_id = ?},
                                      undef, $policy_id);
    die "Policy not found\n" unless $cur;
    die "Cannot $action a policy in status $cur->{status}\n" unless can_transition($cur->{status}, $to);
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE policies SET status = ? WHERE policy_id = ? AND status = ?},
                            undef, $to, $policy_id, $cur->{status});
        die "Policy status changed concurrently; reload and retry\n" unless $rows == 1;
        PIMS::History::record_status($dbh, $user->{user_id}, $policy_id, $cur->{status}, $to, $action);
        PIMS::Audit::record($dbh, $user->{user_id}, $action, 'policy', $policy_id);
        return $to;
    });
}

sub bind {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'policy.bind');
    my $p = $dbh->selectrow_hashref(q{SELECT status, premium_cents FROM policies WHERE policy_id = ?},
                                    undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Referred policies need underwriter approval before binding\n" if $p->{status} eq 'REFERRED'
        && $user->{role} ne 'ADMIN' && $user->{role} ne 'UNDERWRITER';
    # Where an underwriting checklist has been opened for the policy, it must be complete first.
    # A policy with no checklist is bound as before (the checklist is opt-in per policy).
    my ($opened) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM checklist_items WHERE policy_id = ?}, undef, $policy_id);
    PIMS::Checklist::require_complete($dbh, $user, $policy_id) if $opened;
    return _set_status($dbh, $user, $policy_id, 'BOUND', 'policy.bind');
}

sub decline {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    return _set_status($dbh, $user, $policy_id, 'DECLINED', 'policy.decline');
}

sub cancel {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    return _set_status($dbh, $user, $policy_id, 'CANCELLED', 'policy.cancel');
}

sub reinstate {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'policy.bind');
    return _set_status($dbh, $user, $policy_id, 'BOUND', 'policy.reinstate');
}

sub search_policies {
    my ($dbh, $user, %f) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my @where = ('1=1');
    my @args;
    if (length($f{status} // '')) { push @where, 'p.status = ?'; push @args, $f{status}; }
    if (length($f{policy_no} // '')) { push @where, 'p.policy_no LIKE ?'; push @args, '%' . $f{policy_no} . '%'; }
    my $sql = 'SELECT p.policy_id, p.policy_no, p.status, p.premium_cents, p.end_date, c.last_name, c.first_name '
            . 'FROM policies p JOIN customers c ON c.customer_id = p.customer_id '
            . 'WHERE ' . join(' AND ', @where) . ' ORDER BY p.policy_id LIMIT ?';
    push @args, int($f{limit} // 50);
    return $dbh->selectall_arrayref($sql, { Slice => {} }, @args);
}

1;
