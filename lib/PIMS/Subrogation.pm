package PIMS::Subrogation;
# Subrogation: pursuing a third party for a loss the company has paid. A claim moves through
# NONE -> OPEN -> PURSUING -> RECOVERED, or to WRITTEN_OFF. Each step is recorded in the claim's
# activity and the audit log. Money recovered is recorded through PIMS::Extras::record_recovery,
# which caps recoveries at the amount paid.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::History;
use PIMS::Validate qw(required_text in_list);
use PIMS::DB;

my %NEXT = (
    NONE      => { OPEN => 1 },
    OPEN      => { PURSUING => 1, WRITTEN_OFF => 1 },
    PURSUING  => { RECOVERED => 1, WRITTEN_OFF => 1 },
    RECOVERED => {},
    WRITTEN_OFF => {},
);

sub _claim {
    my ($dbh, $claim_id) = @_;
    my $c = $dbh->selectrow_hashref(
        q{SELECT claim_id, claim_no, status, paid_cents, subro_status FROM claims WHERE claim_id = ?}, undef, $claim_id);
    die "Claim not found\n" unless $c;
    return $c;
}

sub can_move {
    my ($from, $to) = @_;
    return $NEXT{$from} && $NEXT{$from}{$to} ? 1 : 0;
}

# Moves a claim's subrogation status. Opening subrogation needs a paid claim.
sub move {
    my ($dbh, $user, $claim_id, $to, $note) = @_;
    PIMS::Security::authorize($user, 'claim.write');
    in_list('Subrogation status', $to, qw(OPEN PURSUING RECOVERED WRITTEN_OFF));
    my $why = required_text('Subrogation note', $note, 300);
    my $c = _claim($dbh, $claim_id);
    die "Subrogation cannot move from $c->{subro_status} to $to\n" unless can_move($c->{subro_status}, $to);
    die "Subrogation needs a claim with a payment made\n" if $to eq 'OPEN' && $c->{paid_cents} <= 0;
    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE claims SET subro_status = ? WHERE claim_id = ? AND subro_status = ?},
                            undef, $to, $claim_id, $c->{subro_status});
        die "Subrogation changed concurrently; reload and retry\n" unless $rows == 1;
        PIMS::History::add_claim_note($dbh, $user, $claim_id, "Subrogation $c->{subro_status} -> $to: $why");
        PIMS::Audit::record($dbh, $user->{user_id}, "subrogation.$to", 'claim', $claim_id);
        return $to;
    });
}

# Claims with subrogation still open, for the subrogation work list.
sub work_list {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT c.claim_id, c.claim_no, p.policy_no, c.paid_cents, c.subro_status
          FROM claims c JOIN policies p ON p.policy_id = c.policy_id
          WHERE c.subro_status IN ('OPEN','PURSUING') ORDER BY c.claim_id}, { Slice => {} });
}

1;
