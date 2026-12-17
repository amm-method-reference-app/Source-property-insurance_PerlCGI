package PIMS::History;
# Policy status history and claim activity. Every status change is recorded here so the history
# screen shows the real trail, not just the current status.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::DB;
use PIMS::Reserves;

sub record_status {
    my ($dbh, $user_id, $policy_id, $from, $to, $action) = @_;
    $dbh->do(q{INSERT INTO policy_history (policy_id, from_status, to_status, action, user_id) VALUES (?,?,?,?,?)},
             undef, $policy_id, $from, $to, $action, $user_id);
    return 1;
}

sub policy_history {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT h.history_id, h.changed_at, h.action, h.from_status, h.to_status, u.username
          FROM policy_history h LEFT JOIN users u ON u.user_id = h.user_id
          WHERE h.policy_id = ? ORDER BY h.history_id},
        { Slice => {} }, $policy_id);
}

# Assigns a claim to a handler (a user with a claims role) and records the reason as an activity note.
sub assign_claim {
    my ($dbh, $user, $claim_id, $handler_id, $note) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    die "A note is required when assigning a claim\n" unless defined $note && $note =~ /\S/;
    my $h = $dbh->selectrow_hashref(q{SELECT user_id, role, active FROM users WHERE user_id = ?}, undef, $handler_id);
    die "Handler not found\n" unless $h;
    die "Handler is disabled\n" unless $h->{active};
    die "Claims can only be assigned to a claims handler or admin\n"
        unless $h->{role} eq 'CLAIMS' || $h->{role} eq 'ADMIN';
    my $c = $dbh->selectrow_array(q{SELECT claim_id FROM claims WHERE claim_id = ? AND status = 'OPEN'}, undef, $claim_id);
    die "Open claim not found\n" unless $c;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO claim_activity (claim_id, assigned_to, note, user_id) VALUES (?,?,?,?)},
                 undef, $claim_id, $handler_id, "Assigned: $note", $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.assign', 'claim', $claim_id);
        return 1;
    });
}

sub add_claim_note {
    my ($dbh, $user, $claim_id, $note) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    $note =~ s/^\s+|\s+$//g if defined $note;
    die "Note is required\n" unless defined $note && length $note;
    die "Note is too long (max 500)\n" if length $note > 500;
    my $c = $dbh->selectrow_array(q{SELECT claim_id FROM claims WHERE claim_id = ?}, undef, $claim_id);
    die "Claim not found\n" unless $c;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO claim_activity (claim_id, note, user_id) VALUES (?,?,?)},
                 undef, $claim_id, $note, $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.note', 'claim', $claim_id);
        return 1;
    });
}

sub claim_activity {
    my ($dbh, $user, $claim_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT a.activity_id, a.created_at, a.note, u.username
          FROM claim_activity a LEFT JOIN users u ON u.user_id = a.user_id
          WHERE a.claim_id = ? ORDER BY a.activity_id},
        { Slice => {} }, $claim_id);
}

# Everything on one claim screen: the claim record, its reserve history, its activity and any fraud review.
sub claim_detail {
    my ($dbh, $user, $claim_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $c = $dbh->selectrow_hashref(
        q{SELECT c.claim_id, c.claim_no, c.policy_id, p.policy_no, c.loss_date, c.description, c.status,
                 c.reserve_cents, c.paid_cents, c.fraud_flag, c.settlement_cents, c.settled_at, c.subro_status
          FROM claims c JOIN policies p ON p.policy_id = c.policy_id WHERE c.claim_id = ?}, undef, $claim_id);
    return undef unless $c;
    $c->{reserve_history} = PIMS::Reserves::reserve_history($dbh, $user, $claim_id);
    $c->{activity}        = claim_activity($dbh, $user, $claim_id);
    $c->{fraud_review}    = $dbh->selectrow_hashref(
        q{SELECT status, note, opened_at, decided_at FROM fraud_reviews WHERE claim_id = ?}, undef, $claim_id);
    return $c;
}

# Everything on one policy screen: the policy record, its invoices and its recorded status history.
sub policy_detail {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $p = $dbh->selectrow_hashref(
        q{SELECT p.policy_id, p.policy_no, p.status, p.customer_id, c.last_name, c.first_name, p.property_id,
                 p.sum_insured_cents, p.premium_cents, p.deductible_cents, p.start_date, p.end_date,
                 p.risk_score, p.renewed_from
          FROM policies p JOIN customers c ON c.customer_id = p.customer_id WHERE p.policy_id = ?},
        undef, $policy_id);
    return undef unless $p;
    $p->{invoices} = $dbh->selectall_arrayref(
        q{SELECT invoice_id, amount_cents, due_date, status FROM invoices WHERE policy_id = ? ORDER BY invoice_id},
        { Slice => {} }, $policy_id);
    $p->{history} = policy_history($dbh, $user, $policy_id);
    return $p;
}

1;
