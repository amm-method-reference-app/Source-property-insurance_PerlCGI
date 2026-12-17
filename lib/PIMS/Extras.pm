package PIMS::Extras;
# Commissions, instalment plans, claim recoveries, fraud clearance, and underwriting moratoriums.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::DB;
use PIMS::PlanGuard;

# ---- Commissions ----
sub set_commission {
    my ($dbh, $user, $policy_id, $broker, $rate_bp) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    die "Broker name is required\n" unless defined $broker && $broker =~ /\S/;
    die "Commission rate must be 0 to 3000 basis points (0% to 30%)\n"
        unless defined $rate_bp && $rate_bp =~ /^\d+$/ && $rate_bp <= 3000;
    my $p = $dbh->selectrow_hashref(q{SELECT policy_id, premium_cents FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless $p;
    my $amount = PIMS::Money::percent_of($p->{premium_cents}, $rate_bp);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO commissions (policy_id, broker, rate_bp, amount_cents) VALUES (?,?,?,?)
                   ON CONFLICT(policy_id) DO UPDATE SET broker = excluded.broker, rate_bp = excluded.rate_bp,
                   amount_cents = excluded.amount_cents},
                 undef, $policy_id, $broker, $rate_bp, $amount);
        PIMS::Audit::record($dbh, $user->{user_id}, 'commission.set', 'policy', $policy_id);
        return $amount;
    });
}

# ---- Instalment plans: split an amount into $n equal instalments, the last one absorbs rounding ----
sub instalments {
    my ($total_cents, $n) = @_;
    die "Instalments must be between 2 and 12\n" unless $n >= 2 && $n <= 12;
    my $base = int($total_cents / $n);
    my @parts = ($base) x $n;
    $parts[-1] += $total_cents - $base * $n;
    return @parts;
}

sub create_instalment_plan {
    my ($dbh, $user, $policy_id, $total_text, $n, $first_due) = @_;
    PIMS::Security::authorize($user, 'billing.write');
    my $total = PIMS::Money::parse_cents($total_text);
    die "Plan total must be positive\n" unless $total > 0;
    die "First due date must be YYYY-MM-DD\n" unless ($first_due // '') =~ /^\d{4}-\d{2}-\d{2}$/;
    my $st = $dbh->selectrow_array(q{SELECT status FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless defined $st;
    die "Instalment plans need a BOUND policy\n" unless $st eq 'BOUND';
    # A plan is refused while the policy is already behind on payment (see PIMS::PlanGuard).
    PIMS::PlanGuard::require_allowed($dbh, $user, $policy_id, $first_due);
    my @parts = instalments($total, $n);
    my ($y, $m, $d) = split /-/, $first_due;
    return PIMS::DB::transact($dbh, sub {
        my @ids;
        for my $i (0 .. $#parts) {
            my $mm = $m + $i;
            my $yy = $y + int(($mm - 1) / 12);
            $mm = ($mm - 1) % 12 + 1;
            my $due = sprintf('%04d-%02d-%02d', $yy, $mm, $d);
            $dbh->do(q{INSERT INTO invoices (policy_id, amount_cents, due_date) VALUES (?,?,?)},
                     undef, $policy_id, $parts[$i], $due);
            push @ids, $dbh->last_insert_id(undef, undef, 'invoices', 'invoice_id');
        }
        PIMS::Audit::record($dbh, $user->{user_id}, 'plan.create', 'policy', $policy_id);
        return \@ids;
    });
}

# ---- Claim recoveries (subrogation and salvage). Recoveries cannot exceed what was paid. ----
sub record_recovery {
    my ($dbh, $user, $claim_id, $source, $amount_text) = @_;
    PIMS::Security::authorize($user, 'claim.pay');
    die "Source must be SUBROGATION or SALVAGE\n" unless $source eq 'SUBROGATION' || $source eq 'SALVAGE';
    my $cents = PIMS::Money::parse_cents($amount_text);
    die "Recovery must be positive\n" unless $cents > 0;
    return PIMS::DB::transact($dbh, sub {
        my ($paid, $recovered) = $dbh->selectrow_array(
            q{SELECT c.paid_cents, COALESCE((SELECT SUM(r.amount_cents) FROM recoveries r WHERE r.claim_id = c.claim_id), 0)
              FROM claims c WHERE c.claim_id = ?}, undef, $claim_id);
        die "Claim not found\n" unless defined $paid;
        die "Recoveries cannot exceed the amount paid on the claim\n" if $recovered + $cents > $paid;
        $dbh->do(q{INSERT INTO recoveries (claim_id, source, amount_cents, received_by) VALUES (?,?,?,?)},
                 undef, $claim_id, $source, $cents, $user->{user_id});
        PIMS::Audit::record($dbh, $user->{user_id}, 'recovery.record', 'claim', $claim_id);
        return $recovered + $cents;
    });
}

# ---- Fraud review outcome: clears the flag only with a recorded reason; the flag cannot be removed silently. ----
sub clear_fraud_flag {
    my ($dbh, $user, $claim_id, $reason) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    die "A reason is required to clear a fraud flag\n" unless defined $reason && $reason =~ /\S/;
    my $c = $dbh->selectrow_hashref(q{SELECT claim_id, fraud_flag FROM claims WHERE claim_id = ?}, undef, $claim_id);
    die "Claim not found\n" unless $c;
    die "Claim is not flagged for fraud\n" unless $c->{fraud_flag};
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{UPDATE claims SET fraud_flag = 0 WHERE claim_id = ?}, undef, $claim_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'claim.fraud_cleared:' . substr($reason, 0, 120), 'claim', $claim_id);
        return 1;
    });
}

# ---- Underwriting moratoriums: no new quotes for a postcode prefix while active ----
sub set_moratorium {
    my ($dbh, $user, $prefix, $reason, $active) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    die "Postcode prefix must be 1-4 letters or digits\n" unless defined $prefix && $prefix =~ /^[A-Za-z0-9]{1,4}$/;
    die "Reason is required\n" unless defined $reason && $reason =~ /\S/;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO moratoriums (postcode_prefix, reason, active) VALUES (?,?,?)
                   ON CONFLICT(postcode_prefix) DO UPDATE SET reason = excluded.reason, active = excluded.active},
                 undef, uc $prefix, $reason, $active ? 1 : 0);
        PIMS::Audit::record($dbh, $user->{user_id}, $active ? 'moratorium.set' : 'moratorium.clear', 'moratorium', uc $prefix);
        return 1;
    });
}

sub is_moratorium {
    my ($dbh, $postcode) = @_;
    my $pc = uc($postcode // '');
    $pc =~ s/\s+//g;
    my $hit = $dbh->selectrow_array(
        q{SELECT postcode_prefix FROM moratoriums WHERE active = 1 AND ? LIKE postcode_prefix || '%'
          ORDER BY length(postcode_prefix) DESC LIMIT 1}, undef, $pc);
    return $hit;
}

1;
