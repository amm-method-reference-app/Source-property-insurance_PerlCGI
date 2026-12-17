package PIMS::Checklist;
# Underwriting checklist. Before a quoted policy is bound, five standard checks must be complete:
# survey report, photographs, identity check, flood check and prior losses. Each item is marked done
# by a named user, and the checklist is complete only when all five are done. complete() is the
# gate: a policy cannot be bound while any item is outstanding.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(in_list);
use PIMS::Audit;
use PIMS::DB;

our @ITEMS = qw(SURVEY_REPORT PHOTOS ID_CHECK FLOOD_CHECK PRIOR_LOSSES);

# Creates the five checklist rows for a policy (idempotent: existing rows are kept).
sub open_for {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    my $pol = $dbh->selectrow_array(q{SELECT policy_id FROM policies WHERE policy_id = ?}, undef, $policy_id);
    die "Policy not found\n" unless defined $pol;
    my $added = 0;
    for my $code (@ITEMS) {
        my $n = $dbh->do(q{INSERT OR IGNORE INTO checklist_items (policy_id, item_code, done) VALUES (?,?,0)},
                         undef, $policy_id, $code);
        $added += $n;
    }
    return $added;
}

sub mark {
    my ($dbh, $user, $policy_id, $code, $done) = @_;
    PIMS::Security::authorize($user, 'policy.write');
    in_list('Checklist item', $code, @ITEMS);
    die "Done must be 1 or 0\n" unless defined $done && ($done eq '0' || $done eq '1');
    my $n = $dbh->do(q{UPDATE checklist_items SET done = ?, done_by = ? WHERE policy_id = ? AND item_code = ?},
                     undef, $done + 0, $done ? $user->{user_id} : undef, $policy_id, $code);
    die "Open the checklist for this policy first\n" unless $n == 1;
    PIMS::Audit::record($dbh, $user->{user_id}, $done ? 'checklist.done' : 'checklist.reopen', 'policy', $policy_id);
    return 1;
}

# Outstanding items for a policy, in standard order. An empty list means complete (or not opened).
sub outstanding {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my %done = map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref(
        q{SELECT item_code, done FROM checklist_items WHERE policy_id = ?}, undef, $policy_id) };
    return [ grep { !$done{$_} } @ITEMS ];
}

# Gate used before binding. Dies, naming the missing items, unless every item is done.
sub require_complete {
    my ($dbh, $user, $policy_id) = @_;
    my $open_rows = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM checklist_items WHERE policy_id = ?}, undef, $policy_id);
    die "The underwriting checklist has not been opened for this policy\n" unless $open_rows;
    my $missing = outstanding($dbh, $user, $policy_id);
    die "Checklist incomplete: " . join(', ', @$missing) . "\n" if @$missing;
    return 1;
}

# Progress for the screen: done count out of the total.
sub progress {
    my ($dbh, $user, $policy_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $missing = outstanding($dbh, $user, $policy_id);
    return { done => scalar(@ITEMS) - scalar(@$missing), total => scalar @ITEMS, missing => $missing };
}

1;
