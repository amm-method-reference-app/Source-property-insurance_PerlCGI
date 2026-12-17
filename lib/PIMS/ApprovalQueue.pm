package PIMS::ApprovalQueue;
# Second-person approval for large claim payments. A claims user asks for a payment above the
# direct-payment limit; an ADMIN approves or rejects it. Approval posts the payment through
# PIMS::Claim::pay in the same transaction as the status change, so a payment that fails (for
# example because a fraud hold is open or the reserve is short) leaves the request PENDING.
# The person who asked for a payment cannot approve it.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::Claim;
use PIMS::Validate qw(required_text in_list);
use PIMS::DB;

# Formats cents as the decimal text that PIMS::Claim::pay expects.
sub _decimal {
    my ($cents) = @_;
    return sprintf('%d.%02d', int($cents / 100), $cents % 100);
}

sub request {
    my ($dbh, $user, $claim_id, $amount_text, $reason, $cfg) = @_;
    PIMS::Security::authorize($user, 'claim.pay');
    die "Claim id is required\n" unless ($claim_id // '') =~ /^\d+$/;
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Payment must be positive\n" unless $cents > 0;
    my $limit = $cfg->get('payment_approval_cents');
    die 'Payments up to ' . _decimal($limit) . " can be paid directly; only larger payments need approval\n"
        if $cents <= $limit;
    my $why = required_text('Reason', $reason, 300);
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, status FROM claims WHERE claim_id = ?}, undef, $claim_id);
    die "Claim not found\n" unless $c;
    die "Claim is closed\n" if $c->{status} eq 'CLOSED';
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO payment_requests (claim_id, amount_cents, reason, requested_by) VALUES (?,?,?,?)},
                 undef, $claim_id, $cents, $why, $user->{user_id});
        my $id = $dbh->last_insert_id(undef, undef, 'payment_requests', 'request_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'payment.request', 'claim', $claim_id);
        return $id;
    });
}

sub pending {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    return $dbh->selectall_arrayref(
        q{SELECT r.request_id, c.claim_no, r.amount_cents, r.reason, u.username, r.requested_at
          FROM payment_requests r JOIN claims c ON c.claim_id = r.claim_id
          JOIN users u ON u.user_id = r.requested_by
          WHERE r.status = 'PENDING' ORDER BY r.request_id},
        { Slice => {} });
}

sub decide {
    my ($dbh, $user, $request_id, $outcome, $note, $cfg) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Request id is required\n" unless ($request_id // '') =~ /^\d+$/;
    in_list('Outcome', $outcome, 'APPROVED', 'REJECTED');
    my $why = required_text('Decision note', $note, 300);
    my $r = $dbh->selectrow_hashref(
        q{SELECT request_id, claim_id, amount_cents, status, requested_by FROM payment_requests WHERE request_id = ?},
        undef, $request_id);
    die "Request not found\n" unless $r;
    die "Request is already $r->{status}\n" unless $r->{status} eq 'PENDING';
    die "The person who requested a payment cannot approve it\n" if $r->{requested_by} == $user->{user_id};
    return PIMS::DB::transact($dbh, sub {
        # A failed payment dies here and the status change below never happens.
        PIMS::Claim::pay($dbh, $user, $r->{claim_id}, _decimal($r->{amount_cents}), $cfg) if $outcome eq 'APPROVED';
        my $rows = $dbh->do(
            q{UPDATE payment_requests SET status = ?, decided_by = ?, decision_note = ?, decided_at = datetime('now')
              WHERE request_id = ? AND status = 'PENDING'},
            undef, $outcome, $user->{user_id}, $why, $request_id);
        die "Request changed concurrently\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, "payment.$outcome", 'claim', $r->{claim_id});
        return $outcome;
    });
}

1;
