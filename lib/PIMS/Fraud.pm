package PIMS::Fraud;
# Fraud review cases. An open review places a payment hold on the claim: no payment can be made
# while the case is open. A case is closed as CLEARED (hold lifted) or CONFIRMED (claim closed as fraud).
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(required_text);
use PIMS::DB;

sub open_review {
    my ($dbh, $user, $claim_id, $note) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $why = required_text('Review note', $note, 500);
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, status FROM claims WHERE claim_id = ?}, undef, $claim_id);
    die "Claim not found\n" unless $c;
    die "Claim is closed\n" if $c->{status} eq 'CLOSED';
    my ($existing) = $dbh->selectrow_array(q{SELECT review_id FROM fraud_reviews WHERE claim_id = ? AND status = 'OPEN'},
                                           undef, $claim_id);
    die "A review is already open on this claim\n" if $existing;
    return PIMS::DB::transact($dbh, sub {
        # A claim may have only one review row; a re-opened review replaces the earlier cleared one.
        $dbh->do(q{DELETE FROM fraud_reviews WHERE claim_id = ? AND status <> 'OPEN'}, undef, $claim_id);
        $dbh->do(q{INSERT INTO fraud_reviews (claim_id, status, opened_by, note) VALUES (?, 'OPEN', ?, ?)},
                 undef, $claim_id, $user->{user_id}, $why);
        $dbh->do(q{UPDATE claims SET fraud_flag = 1 WHERE claim_id = ?}, undef, $claim_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'fraud.open', 'claim', $claim_id);
        return $dbh->last_insert_id(undef, undef, 'fraud_reviews', 'review_id');
    });
}

sub decide {
    my ($dbh, $user, $claim_id, $outcome, $note) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $o = PIMS::Validate::in_list('Outcome', $outcome, 'CLEARED', 'CONFIRMED');
    my $why = required_text('Decision note', $note, 500);
    my $r = $dbh->selectrow_hashref(q{SELECT review_id, status, opened_by FROM fraud_reviews WHERE claim_id = ?},
                                    undef, $claim_id);
    die "No open fraud review on this claim\n" unless $r && $r->{status} eq 'OPEN';
    die "The reviewer who opened the case cannot also decide it\n"
        if $r->{opened_by} == $user->{user_id} && $user->{role} ne 'ADMIN';
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE fraud_reviews SET status = ?, decided_by = ?, note = note || ' | ' || ?,
                              decided_at = datetime('now') WHERE review_id = ? AND status = 'OPEN'},
                            undef, $o, $user->{user_id}, $why, $r->{review_id});
        die "Review changed concurrently\n" unless $rows == 1;
        if ($o eq 'CLEARED') {
            $dbh->do(q{UPDATE claims SET fraud_flag = 0 WHERE claim_id = ?}, undef, $claim_id);
        } else {
            $dbh->do(q{UPDATE claims SET status = 'CLOSED', reserve_cents = paid_cents WHERE claim_id = ? AND status = 'OPEN'},
                     undef, $claim_id);
        }
        PIMS::Audit::record($dbh, $user->{user_id}, "fraud.$o", 'claim', $claim_id);
        return $o;
    });
}

# True while a fraud review is open on the claim. Payments check this before posting.
sub hold_on {
    my ($dbh, $claim_id) = @_;
    my ($open) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM fraud_reviews WHERE claim_id = ? AND status = 'OPEN'},
                                       undef, $claim_id);
    return $open ? 1 : 0;
}

sub open_cases {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT f.review_id, c.claim_no, f.opened_at, f.note FROM fraud_reviews f JOIN claims c ON c.claim_id = f.claim_id
          WHERE f.status = 'OPEN' ORDER BY f.review_id}, { Slice => {} });
}

1;
