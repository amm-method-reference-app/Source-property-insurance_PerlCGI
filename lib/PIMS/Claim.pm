package PIMS::Claim;
# First notice of loss, reserves, payments and settlement. Payments may not exceed the reserve
# and any payment over the approval threshold requires an ADMIN.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::DB;

sub _next_claim_no {
    my ($dbh) = @_;
    my ($n) = $dbh->selectrow_array(q{SELECT COALESCE(MAX(claim_id), 0) + 1 FROM claims});
    return sprintf('CLM-%06d', $n);
}

sub open_claim {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $pol = $dbh->selectrow_hashref(q{SELECT policy_id, status, start_date, end_date FROM policies WHERE policy_id = ?},
                                      undef, $a{policy_id});
    die "Policy not found\n" unless $pol;
    die "Claims can only be opened on a BOUND policy (status is $pol->{status})\n" unless $pol->{status} eq 'BOUND';
    my $loss = $a{loss_date} // '';
    die "Loss date must be YYYY-MM-DD\n" unless $loss =~ /^\d{4}-\d{2}-\d{2}$/;
    die "Loss date is outside the policy period\n" if $loss lt $pol->{start_date} || $loss gt $pol->{end_date};
    my $desc = $a{description} // '';
    $desc =~ s/^\s+|\s+$//g;
    die "Description is required\n" unless length $desc;

    return PIMS::DB::transact($dbh, sub {
        my $no = _next_claim_no($dbh);
        $dbh->do(q{INSERT INTO claims (claim_no, policy_id, loss_date, description, status) VALUES (?,?,?,?,'OPEN')},
                 undef, $no, $pol->{policy_id}, $loss, $desc);
        my $id = $dbh->last_insert_id(undef, undef, 'claims', 'claim_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.open', 'claim', $id);
        return { claim_id => $id, claim_no => $no };
    });
}

# Searches claims by claim number, policy number or customer surname. Results are bounded.
sub search_claims {
    my ($dbh, $user, $term, $limit) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $t = $term // '';
    $t =~ s/^\s+|\s+$//g;
    die "Enter at least 2 characters to search\n" if length($t) < 2;
    die "Search text is at most 60 characters\n" if length($t) > 60;
    my $like = '%' . $t . '%';
    my $lim = int($limit // 50);
    die "Limit must be between 1 and 500\n" if $lim < 1 || $lim > 500;
    return $dbh->selectall_arrayref(
        q{SELECT c.claim_id, c.claim_no, p.policy_no, cu.last_name, cu.first_name, c.loss_date, c.status,
                 c.reserve_cents, c.paid_cents
          FROM claims c JOIN policies p ON p.policy_id = c.policy_id
          JOIN customers cu ON cu.customer_id = p.customer_id
          WHERE c.claim_no LIKE ? OR p.policy_no LIKE ? OR cu.last_name LIKE ?
          ORDER BY c.claim_id DESC LIMIT ?},
        { Slice => {} }, $like, $like, $like, $lim);
}

sub set_reserve {
    my ($dbh, $user, $claim_id, $amount_text) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Reserve cannot be negative\n" if $cents < 0;
    my $c = _open_claim($dbh, $claim_id);
    die "Reserve cannot be below amount already paid\n" if $cents < $c->{paid_cents};
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE claims SET reserve_cents = ? WHERE claim_id = ?}, undef, $cents, $claim_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.reserve', 'claim', $claim_id);
        return $cents;
    });
}

sub pay {
    my ($dbh, $user, $claim_id, $amount_text, $cfg) = @_;
    PIMS::Security::authorize($user, 'claim.pay');
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Payment must be positive\n" unless $cents > 0;
    die "Internal error: configuration is required for payments\n" unless $cfg;
    # A payment hold applies while a fraud review is open on the claim.
    my ($open_review) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM fraud_reviews WHERE claim_id = ? AND status = 'OPEN'}, undef, $claim_id);
    die "Payments are on hold while a fraud review is open\n" if $open_review;
    my $approval = $cfg->get('payment_approval_cents');
    die "Payments over " . PIMS::Money::format_cents($approval) . " need an ADMIN approver\n"
        if $cents > $approval && $user->{role} ne 'ADMIN';

    return PIMS::DB::transact($dbh, sub {
        my $c = _open_claim($dbh, $claim_id);
        die "Payment exceeds the outstanding reserve\n" if $c->{paid_cents} + $cents > $c->{reserve_cents};
        my $rows = $dbh->do(q{UPDATE claims SET paid_cents = paid_cents + ? WHERE claim_id = ? AND paid_cents + ? <= reserve_cents},
                            undef, $cents, $claim_id, $cents);
        die "Concurrent change to claim $claim_id; reload and retry\n" unless $rows == 1;
        $dbh->do(q{INSERT INTO claim_payments (claim_id, amount_cents, paid_by) VALUES (?,?,?)},
                 undef, $claim_id, $cents, $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.pay', 'claim', $claim_id);
        return $c->{paid_cents} + $cents;
    });
}

sub close_claim {
    my ($dbh, $user, $claim_id) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    _open_claim($dbh, $claim_id);
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE claims SET status = 'CLOSED', reserve_cents = paid_cents
                              WHERE claim_id = ? AND status = 'OPEN'}, undef, $claim_id);
        die "Claim $claim_id is already closed\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.close', 'claim', $claim_id);
        return 'CLOSED';
    });
}

sub flag_fraud {
    my ($dbh, $user, $claim_id) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    _open_claim($dbh, $claim_id);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE claims SET fraud_flag = 1 WHERE claim_id = ?}, undef, $claim_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.fraud_flag', 'claim', $claim_id);
        return 1;
    });
}

sub _open_claim {
    my ($dbh, $claim_id) = @_;
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, status, reserve_cents, paid_cents FROM claims WHERE claim_id = ?},
                                    undef, $claim_id);
    die "Claim not found\n" unless $c;
    return $c;
}

1;
