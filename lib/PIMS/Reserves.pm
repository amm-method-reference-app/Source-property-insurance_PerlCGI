package PIMS::Reserves;
# Reserve changes with a reason and a history row, and a settlement step that closes a claim
# only when the settlement does not exceed the reserve and the paid total is within it.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::Validate qw(required_text);
use PIMS::DB;

sub change_reserve {
    my ($dbh, $user, $claim_id, $amount_text, $reason) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Reserve cannot be negative\n" if $cents < 0;
    my $why = required_text('Reason for the reserve change', $reason, 200);
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, status, reserve_cents, paid_cents FROM claims WHERE claim_id = ?},
                                    undef, $claim_id);
    die "Claim not found\n" unless $c;
    die "Claim is closed; reserves cannot change\n" if $c->{status} eq 'CLOSED';
    die "Reserve cannot be below the amount already paid\n" if $cents < $c->{paid_cents};
    return $cents if $cents == $c->{reserve_cents};
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE claims SET reserve_cents = ? WHERE claim_id = ?}, undef, $cents, $claim_id);
        $dbh->do(q{INSERT INTO reserve_history (claim_id, old_cents, new_cents, reason, user_id) VALUES (?,?,?,?,?)},
                 undef, $claim_id, $c->{reserve_cents}, $cents, $why, $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'reserve.change', 'claim', $claim_id);
        return $cents;
    });
}

sub reserve_history {
    my ($dbh, $user, $claim_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT h.history_id, h.changed_at, h.old_cents, h.new_cents, h.reason, u.username
          FROM reserve_history h LEFT JOIN users u ON u.user_id = h.user_id
          WHERE h.claim_id = ? ORDER BY h.history_id},
        { Slice => {} }, $claim_id);
}

# Settles a claim: records the agreed settlement and closes it. The settlement cannot exceed
# the reserve, and cannot be below what has already been paid.
sub settle {
    my ($dbh, $user, $claim_id, $amount_text, $date) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $settle = PIMS::Money::parse_cents($amount_text);
    die "Settlement must be zero or positive\n" if $settle < 0;
    die "Settlement date must be YYYY-MM-DD\n" unless ($date // '') =~ /^\d{4}-\d{2}-\d{2}$/;
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, status, reserve_cents, paid_cents FROM claims WHERE claim_id = ?},
                                    undef, $claim_id);
    die "Claim not found\n" unless $c;
    die "Claim is already closed\n" if $c->{status} eq 'CLOSED';
    die "Settlement cannot exceed the reserve of " . PIMS::Money::format_cents($c->{reserve_cents}) . "\n"
        if $settle > $c->{reserve_cents};
    die "Settlement cannot be below the amount already paid\n" if $settle < $c->{paid_cents};
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE claims SET status = 'CLOSED', settlement_cents = ?, settled_at = ?,
                              reserve_cents = ? WHERE claim_id = ? AND status = 'OPEN'},
                            undef, $settle, $date, $settle, $claim_id);
        die "Claim changed concurrently; reload and retry\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.settle', 'claim', $claim_id);
        return $settle;
    });
}

1;
