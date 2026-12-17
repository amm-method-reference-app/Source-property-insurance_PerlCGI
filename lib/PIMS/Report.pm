package PIMS::Report;
# Reports and RFC 4180 CSV output. Fields containing comma, quote or newline are quoted,
# and embedded quotes are doubled. Spreadsheet formula injection is neutralised with a leading apostrophe.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;

sub csv_field {
    my ($v) = @_;
    $v = '' unless defined $v;
    $v = "'" . $v if $v =~ /^[=+\-\@]/;
    if ($v =~ /[",\r\n]/) {
        $v =~ s/"/""/g;
        $v = qq{"$v"};
    }
    return $v;
}

sub to_csv {
    my ($headers, $rows) = @_;
    my @lines = (join(',', map { csv_field($_) } @$headers));
    for my $r (@$rows) {
        push @lines, join(',', map { csv_field($_) } @$r);
    }
    return join("\r\n", @lines) . "\r\n";
}

sub policy_report {
    my ($dbh, $user, %f) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my @where = ('1=1');
    my @args;
    if (length($f{status} // '')) { push @where, 'p.status = ?'; push @args, $f{status}; }
    my $rows = $dbh->selectall_arrayref(
        'SELECT p.policy_no, c.last_name, c.first_name, p.status, p.sum_insured_cents, p.premium_cents, p.end_date '
      . 'FROM policies p JOIN customers c ON c.customer_id = p.customer_id '
      . 'WHERE ' . join(' AND ', @where) . ' ORDER BY p.policy_no', undef, @args);
    my $body = [ map { [ @$_[0..3], PIMS::Money::format_cents($_->[4]), PIMS::Money::format_cents($_->[5]), $_->[6] ] } @$rows ];
    return to_csv([qw(Policy Surname Forename Status SumInsured Premium EndDate)], $body);
}

sub claims_report {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        'SELECT cl.claim_no, p.policy_no, cl.loss_date, cl.status, cl.reserve_cents, cl.paid_cents, cl.fraud_flag '
      . 'FROM claims cl JOIN policies p ON p.policy_id = cl.policy_id ORDER BY cl.claim_no');
    my $body = [ map { [ $_->[0], $_->[1], $_->[2], $_->[3], PIMS::Money::format_cents($_->[4]),
                         PIMS::Money::format_cents($_->[5]), $_->[6] ? 'Y' : 'N' ] } @$rows ];
    return to_csv([qw(Claim Policy LossDate Status Reserve Paid FraudFlag)], $body);
}

sub billing_report {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        'SELECT i.invoice_id, p.policy_no, i.due_date, i.status, i.amount_cents, '
      . 'i.amount_cents - COALESCE((SELECT SUM(pm.amount_cents) FROM payments pm WHERE pm.invoice_id = i.invoice_id),0) '
      . 'FROM invoices i JOIN policies p ON p.policy_id = i.policy_id ORDER BY i.invoice_id');
    my $body = [ map { [ @$_[0..3], PIMS::Money::format_cents($_->[4]), PIMS::Money::format_cents($_->[5]) ] } @$rows ];
    return to_csv([qw(Invoice Policy DueDate Status Amount Balance)], $body);
}

sub complaints_report {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT c.complaint_id, cu.last_name, c.received_on, c.due_on, c.status, c.resolved_on
          FROM complaints c JOIN customers cu ON cu.customer_id = c.customer_id ORDER BY c.complaint_id});
    my $body = [ map { [ @$_[0..5] ] } @$rows ];
    return to_csv([qw(Complaint Surname Received Due Status Resolved)], $body);
}

sub reconciliation_report {
    my ($dbh, $user, $batch_ref) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "Batch reference is required\n" unless defined $batch_ref && length $batch_ref;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT line_no, policy_no, amount_cents, value_date, match_status FROM reconciliation_lines
          WHERE batch_ref = ? ORDER BY line_no}, undef, $batch_ref);
    my $body = [ map { [ $_->[0], $_->[1], PIMS::Money::format_cents($_->[2]), $_->[3], $_->[4] ] } @$rows ];
    return to_csv([qw(Line Policy Amount ValueDate Status)], $body);
}

sub reserve_register {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT cl.claim_no, c.last_name, cl.status, cl.reserve_cents, cl.paid_cents,
                 cl.reserve_cents - cl.paid_cents AS outstanding
          FROM claims cl JOIN policies p ON p.policy_id = cl.policy_id JOIN customers c ON c.customer_id = p.customer_id
          WHERE cl.status = 'OPEN' ORDER BY cl.claim_no});
    my $body = [ map { [ $_->[0], $_->[1], $_->[2], map { PIMS::Money::format_cents($_) } @$_[3..5] ] } @$rows ];
    return to_csv([qw(Claim Surname Status Reserve Paid Outstanding)], $body);
}

# Receivables ageing: open invoices grouped by days past due at $as_of.
sub receivables_ageing {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    die "As-of date must be YYYY-MM-DD\n" unless ($as_of // '') =~ /^\d{4}-\d{2}-\d{2}$/;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT i.invoice_id, p.policy_no, i.due_date, i.amount_cents,
                 i.amount_cents - COALESCE((SELECT SUM(pm.amount_cents) FROM payments pm WHERE pm.invoice_id = i.invoice_id),0) AS open_cents,
                 CAST(julianday(?) - julianday(i.due_date) AS INTEGER) AS days_late
          FROM invoices i JOIN policies p ON p.policy_id = i.policy_id
          WHERE i.status = 'OPEN' ORDER BY i.invoice_id}, undef, $as_of);
    my $body = [ map {
        my $d = $_->[5];
        my $bucket = $d <= 0 ? 'Current' : $d <= 30 ? '1-30' : $d <= 60 ? '31-60' : $d <= 90 ? '61-90' : 'Over 90';
        [ $_->[0], $_->[1], $_->[2], PIMS::Money::format_cents($_->[4]), $d, $bucket ]
    } @$rows ];
    return to_csv([qw(Invoice Policy DueDate OpenAmount DaysLate Bucket)], $body);
}

# Broker commissions by broker name.
sub commission_summary {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT broker, COUNT(*), SUM(amount_cents) FROM commissions GROUP BY broker ORDER BY broker});
    my $body = [ map { [ $_->[0], $_->[1], PIMS::Money::format_cents($_->[2]) ] } @$rows ];
    return to_csv([qw(Broker Policies Commission)], $body);
}

# Moratoriums in force, for underwriting review.
sub moratorium_register {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT postcode_prefix, reason, CASE active WHEN 1 THEN 'ACTIVE' ELSE 'CLEARED' END FROM moratoriums ORDER BY postcode_prefix});
    return to_csv([qw(Prefix Reason Status)], $rows);
}

1;
