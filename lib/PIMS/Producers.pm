package PIMS::Producers;
# Producers (agencies) who place policies. Each producer has a commission rate in basis points
# (0-30%). Assigning a producer to a bound policy records the link; the commission owed on the
# policy's premium is derived from the rate and written to the ledger when the policy is bound.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;
use PIMS::Validate qw(required_text bounded_int in_list);
use PIMS::Audit;
use PIMS::DB;
use PIMS::Ledger;

sub add_producer {
    my ($dbh, $user, $code, $agency, $commission_bp) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $c = uc required_text('Producer code', $code, 12);
    die "Producer code must be 3-12 letters or digits\n" unless $c =~ /^[A-Z0-9]{3,12}$/;
    my $name = required_text('Agency name', $agency, 80);
    die "Agency name must be at least 2 characters\n" if length $name < 2;
    my $bp = bounded_int('Commission (basis points)', $commission_bp, 0, 3000);
    $dbh->do(q{INSERT INTO producers (producer_code, agency_name, commission_bp) VALUES (?,?,?)},
             undef, $c, $name, $bp);
    my $id = $dbh->last_insert_id(undef, undef, 'producers', 'producer_id');
    PIMS::Audit::record($dbh, $user->{user_id}, 'producer.add', 'producer', $id);
    return $id;
}

sub set_commission {
    my ($dbh, $user, $producer_id, $commission_bp) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $bp = bounded_int('Commission (basis points)', $commission_bp, 0, 3000);
    my $n = $dbh->do(q{UPDATE producers SET commission_bp = ? WHERE producer_id = ?}, undef, $bp, $producer_id);
    die "Producer not found\n" unless $n == 1;
    PIMS::Audit::record($dbh, $user->{user_id}, 'producer.rate', 'producer', $producer_id);
    return $bp;
}

sub deactivate {
    my ($dbh, $user, $producer_id) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $n = $dbh->do(q{UPDATE producers SET active = 0 WHERE producer_id = ?}, undef, $producer_id);
    die "Producer not found\n" unless $n == 1;
    PIMS::Audit::record($dbh, $user->{user_id}, 'producer.deactivate', 'producer', $producer_id);
    return 1;
}

# Assigns a producer to a bound policy. A policy has at most one producer; reassignment is refused
# once commission has been posted for it, so the ledger and the producer always agree.
sub assign {
    my ($dbh, $user, $policy_id, $producer_id) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $p = $dbh->selectrow_hashref(
        q{SELECT producer_id, active FROM producers WHERE producer_id = ?}, undef, $producer_id);
    die "Producer not found\n" unless $p;
    die "Producer is inactive\n" unless $p->{active};
    my $pol = $dbh->selectrow_hashref(
        q{SELECT policy_id, status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $pol;
    die "Producers can only be assigned to bound policies\n" unless $pol->{status} eq 'BOUND';
    my $posted = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM ledger_journals WHERE journal_ref = ?}, undef, "COM-$policy_id");
    die "Commission has already been posted for this policy\n" if $posted;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO policy_producers (policy_id, producer_id) VALUES (?,?)
                   ON CONFLICT(policy_id) DO UPDATE SET producer_id = excluded.producer_id,
                   assigned_at = datetime('now')}, undef, $policy_id, $producer_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'producer.assign', 'policy', $policy_id);
        return 1;
    });
}

# Commission owed on a policy: the producer rate applied to the policy premium, half-up in cents.
sub commission_for_policy {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $row = $dbh->selectrow_hashref(
        q{SELECT p.premium_cents, pr.commission_bp, pr.producer_code
          FROM policy_producers pp JOIN producers pr ON pr.producer_id = pp.producer_id
          JOIN policies p ON p.policy_id = pp.policy_id WHERE pp.policy_id = ?}, undef, $policy_id);
    return undef unless $row;
    return { cents => PIMS::Money::percent_of($row->{premium_cents}, $row->{commission_bp}),
             producer_code => $row->{producer_code}, rate_bp => $row->{commission_bp} };
}

# Posts commission for a bound policy as a ledger journal (COM-<policy_id>), once.
sub post_commission {
    my ($dbh, $user, $policy_id, $posted_on) = @_;
    my $c = commission_for_policy($dbh, $user, $policy_id)
        or die "No producer is assigned to this policy\n";
    return 0 if $c->{cents} == 0;
    PIMS::Ledger::post($dbh, $user, "COM-$policy_id", "Commission to $c->{producer_code}", $posted_on, [
        { account => 'COMMISSION_EXPENSE', debit  => $c->{cents} },
        { account => 'CASH',               credit => $c->{cents} },
    ]);
    return $c->{cents};
}

sub list_producers {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT pr.producer_id, pr.producer_code, pr.agency_name, pr.commission_bp, pr.active,
                 COUNT(pp.policy_id) AS policies
          FROM producers pr LEFT JOIN policy_producers pp ON pp.producer_id = pr.producer_id
          GROUP BY pr.producer_id ORDER BY pr.producer_code}, { Slice => {} });
}

1;
