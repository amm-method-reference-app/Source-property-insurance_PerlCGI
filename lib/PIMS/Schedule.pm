package PIMS::Schedule;
# Policy schedule: the plain-text summary of cover sent to a customer once a policy is bound. It
# is built from the stored policy, property and producer rows, so it always matches the database.
# Only bound (or renewed/cancelled-with-history) policies get a schedule; quotes do not.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::History;

my %CONSTRUCTION = (MASONRY => 'Masonry', FRAME => 'Timber frame', STEEL => 'Steel frame');

sub build {
    my ($dbh, $user, $policy_id) = @_;
    my $d = PIMS::History::policy_detail($dbh, $user, $policy_id)
        or die "Policy not found\n";
    die "A schedule is only issued for a bound policy\n" unless $d->{status} eq 'BOUND';
    my $prop = $dbh->selectrow_hashref(
        q{SELECT pr.address, pr.city, pr.postcode, pr.construction, pr.year_built,
                 pr.replacement_value_cents, pr.flood_zone, pr.alarm
          FROM policies p JOIN properties pr ON pr.property_id = p.property_id WHERE p.policy_id = ?},
        undef, $policy_id);
    my $prod = $dbh->selectrow_hashref(
        q{SELECT pr.producer_code, pr.agency_name FROM policy_producers pp
          JOIN producers pr ON pr.producer_id = pp.producer_id WHERE pp.policy_id = ?},
        undef, $policy_id);

    my @lines = (
        'POLICY SCHEDULE',
        '===============',
        'Policy number : ' . $d->{policy_no},
        'Insured       : ' . join(' ', grep { defined && length } $d->{first_name}, $d->{last_name}),
        'Period        : ' . $d->{start_date} . ' to ' . $d->{end_date},
        '',
        'PROPERTY',
        '--------',
        'Address       : ' . join(', ', grep { defined && length } @$prop{qw(address city postcode)}),
        'Construction  : ' . ($CONSTRUCTION{ $prop->{construction} } // $prop->{construction}) . ', built ' . $prop->{year_built},
        'Flood zone    : ' . $prop->{flood_zone} . ($prop->{alarm} ? ', intruder alarm fitted' : ', no alarm'),
        '',
        'COVER',
        '-----',
        'Sum insured   : ' . PIMS::Money::format_cents($d->{sum_insured_cents}),
        'Deductible    : ' . PIMS::Money::format_cents($d->{deductible_cents}),
        'Premium       : ' . PIMS::Money::format_cents($d->{premium_cents}),
    );
    push @lines, 'Producer      : ' . $prod->{agency_name} . ' (' . $prod->{producer_code} . ')' if $prod;
    push @lines, '',
                 'Synthetic demonstration document. Not a contract of insurance.';
    return join("\n", @lines) . "\n";
}

# Checks the schedule against the stored figures: every amount in the text must match the row.
sub verify {
    my ($dbh, $user, $policy_id) = @_;
    my $text = build($dbh, $user, $policy_id);
    my $d = PIMS::History::policy_detail($dbh, $user, $policy_id);
    my @checks = (
        [ 'sum insured', PIMS::Money::format_cents($d->{sum_insured_cents}) ],
        [ 'deductible',  PIMS::Money::format_cents($d->{deductible_cents}) ],
        [ 'premium',     PIMS::Money::format_cents($d->{premium_cents}) ],
        [ 'policy number', $d->{policy_no} ],
    );
    my @missing = grep { index($text, $_->[1]) < 0 } @checks;
    return { ok => (@missing ? 0 : 1), missing => [ map { $_->[0] } @missing ] };
}

1;
