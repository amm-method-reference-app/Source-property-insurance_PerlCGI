package PIMS::Underwriting;
# Underwriting referral queue, decisions and reinsurance cessions.
# A referred policy is decided once; an approval moves it to QUOTED so it can then be bound.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::DB;

sub referral_queue {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT r.referral_id, p.policy_id, p.policy_no, p.premium_cents, r.reason
          FROM referrals r JOIN policies p ON p.policy_id = r.policy_id
          WHERE r.decision IS NULL ORDER BY r.referral_id},
        { Slice => {} });
}

# Creates a referral record for a REFERRED policy. Called by the quote flow.
sub open_referral {
    my ($dbh, $user, $policy_id, $reason) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO referrals (policy_id, reason) VALUES (?,?)}, undef, $policy_id, $reason);
        my $id = $dbh->last_insert_id(undef, undef, 'referrals', 'referral_id');   # read before the audit insert
        PIMS::Audit::record($dbh, $user->{user_id}, 'referral.open', 'policy', $policy_id);
        return $id;
    });
}

sub decide {
    my ($dbh, $user, $referral_id, $decision) = @_;
    PIMS::Security::authorize($user, 'policy.bind');
    die "Decision must be APPROVED or DECLINED\n" unless $decision eq 'APPROVED' || $decision eq 'DECLINED';
    my $r = $dbh->selectrow_hashref(q{SELECT referral_id, policy_id, decision FROM referrals WHERE referral_id = ?},
                                    undef, $referral_id);
    die "Referral not found\n" unless $r;
    die "Referral already decided\n" if defined $r->{decision};
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE referrals SET decision = ?, decided_by = ?, decided_at = datetime('now')
                              WHERE referral_id = ? AND decision IS NULL},
                            undef, $decision, $user->{user_id}, $referral_id);
        die "Referral was decided concurrently\n" unless $rows == 1;
        my $to = $decision eq 'APPROVED' ? 'QUOTED' : 'DECLINED';
        $dbh->do(q{UPDATE policies SET status = ? WHERE policy_id = ? AND status = 'REFERRED'},
                 undef, $to, $r->{policy_id});
        PIMS::Audit::record($dbh, $user->{user_id}, "referral.$decision", 'policy', $r->{policy_id});
        return $to;
    });
}

# Cedes a share of a policy's sum insured above the treaty retention to one reinsurer.
sub cede {
    my ($dbh, $user, $policy_id, $treaty_id) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $p = $dbh->selectrow_hashref(q{SELECT policy_id, status, sum_insured_cents FROM policies WHERE policy_id = ?},
                                    undef, $policy_id);
    die "Policy not found\n" unless $p;
    die "Only BOUND policies can be ceded\n" unless $p->{status} eq 'BOUND';
    my $t = $dbh->selectrow_hashref(q{SELECT treaty_id, share_bp, retention_cents, active FROM treaties WHERE treaty_id = ?},
                                    undef, $treaty_id);
    die "Treaty not found\n" unless $t;
    die "Treaty is not active\n" unless $t->{active};
    my $above = $p->{sum_insured_cents} - $t->{retention_cents};
    return 0 if $above <= 0;
    my $ceded = PIMS::Money::percent_of($above, $t->{share_bp});
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO cessions (policy_id, treaty_id, ceded_cents) VALUES (?,?,?)},
                 undef, $policy_id, $treaty_id, $ceded);
        PIMS::Audit::record($dbh, $user->{user_id}, 'cession.create', 'policy', $policy_id);
        return $ceded;
    });
}

1;
