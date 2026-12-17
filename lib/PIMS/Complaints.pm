package PIMS::Complaints;
# Customer complaints with a response deadline. A complaint is due 14 days after it is received
# (the demo rule, held in COMPLAINT_DAYS). It is OPEN until resolved as UPHELD or REJECTED.
# Overdue complaints are those still OPEN past their due date at a given date.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(iso_date required_text in_list);
use PIMS::DB;

use constant COMPLAINT_DAYS => 14;

sub _due_for {
    my ($received) = @_;
    my ($y, $m, $d) = split /-/, $received;
    my $days = _jdn($y, $m, $d) + COMPLAINT_DAYS;
    return _from_jdn($days);
}

# Julian day number for a Gregorian date (integer arithmetic, no time zone).
sub _jdn {
    my ($y, $m, $d) = @_;
    my $a = int((14 - $m) / 12);
    my $yy = $y + 4800 - $a;
    my $mm = $m + 12 * $a - 3;
    return $d + int((153 * $mm + 2) / 5) + 365 * $yy + int($yy / 4) - int($yy / 100) + int($yy / 400) - 32045;
}

sub _from_jdn {
    my ($j) = @_;
    my $a = $j + 32044;
    my $b = int((4 * $a + 3) / 146097);
    my $c = $a - int(146097 * $b / 4);
    my $d = int((4 * $c + 3) / 1461);
    my $e = $c - int(1461 * $d / 4);
    my $m = int((5 * $e + 2) / 153);
    my $day = $e - int((153 * $m + 2) / 5) + 1;
    my $month = $m + 3 - 12 * int($m / 10);
    my $year = 100 * $b + $d - 4800 + int($m / 10);
    return sprintf('%04d-%02d-%02d', $year, $month, $day);
}

sub log_complaint {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    die "Customer id is required\n" unless ($a{customer_id} // '') =~ /^\d+$/;
    my $cust = $dbh->selectrow_array(q{SELECT customer_id FROM customers WHERE customer_id = ?}, undef, $a{customer_id});
    die "Customer not found\n" unless $cust;
    if (defined $a{policy_id} && length $a{policy_id}) {
        my $p = $dbh->selectrow_hashref(q{SELECT policy_id, customer_id FROM policies WHERE policy_id = ?}, undef, $a{policy_id});
        die "Policy not found\n" unless $p;
        die "That policy belongs to another customer\n" unless $p->{customer_id} == $cust;
    }
    my $summary = required_text('Complaint summary', $a{summary}, 500);
    iso_date('Received date', $a{received_on});
    my $due = _due_for($a{received_on});
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO complaints (customer_id, policy_id, summary, received_on, due_on, owner_user_id)
                   VALUES (?,?,?,?,?,?)},
                 undef, $cust, (length($a{policy_id} // '') ? $a{policy_id} : undef), $summary, $a{received_on}, $due,
                 $user->{user_id});
        my $id = $dbh->last_insert_id(undef, undef, 'complaints', 'complaint_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'complaint.log', 'complaint', $id);
        return { complaint_id => $id, due_on => $due };
    });
}

sub resolve {
    my ($dbh, $user, $complaint_id, $outcome, $resolved_on) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    die "Complaint id is required\n" unless ($complaint_id // '') =~ /^\d+$/;
    in_list('Outcome', $outcome, 'UPHELD', 'REJECTED');
    iso_date('Resolved date', $resolved_on);
    my $c = $dbh->selectrow_hashref(q{SELECT complaint_id, status, received_on FROM complaints WHERE complaint_id = ?},
                                    undef, $complaint_id);
    die "Complaint not found\n" unless $c;
    die "Complaint is already resolved\n" unless $c->{status} eq 'OPEN';
    die "Resolved date cannot be before the complaint was received\n" if $resolved_on lt $c->{received_on};
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE complaints SET status = ?, resolved_on = ? WHERE complaint_id = ? AND status = 'OPEN'},
                            undef, $outcome, $resolved_on, $complaint_id);
        die "Complaint changed concurrently\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, "complaint.$outcome", 'complaint', $complaint_id);
        return $outcome;
    });
}

# Complaints still open on $as_of, with whether each is past its deadline.
sub open_complaints {
    my ($dbh, $user, $as_of) = @_;
    PIMS::Security::authorize($user, 'report.read');
    iso_date('As-of date', $as_of);
    return $dbh->selectall_arrayref(
        q{SELECT c.complaint_id, cu.last_name, c.received_on, c.due_on,
                 CASE WHEN c.due_on < ? THEN 'OVERDUE' ELSE 'ON TIME' END AS deadline
          FROM complaints c JOIN customers cu ON cu.customer_id = c.customer_id
          WHERE c.status = 'OPEN' ORDER BY c.due_on, c.complaint_id},
        { Slice => {} }, $as_of);
}

# Share of resolved complaints closed by their due date.
sub on_time_rate {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my ($total, $on_time) = $dbh->selectrow_array(
        q{SELECT COUNT(*), SUM(CASE WHEN resolved_on <= due_on THEN 1 ELSE 0 END)
          FROM complaints WHERE status <> 'OPEN'});
    return { resolved => $total + 0, on_time => ($on_time // 0) + 0 };
}

1;
