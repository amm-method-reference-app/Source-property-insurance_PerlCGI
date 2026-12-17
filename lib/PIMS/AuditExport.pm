package PIMS::AuditExport;
# Audit log export to CSV, for a compliance review. The export uses the same filters as the audit
# screen and is bounded, so a request cannot pull the whole table by accident.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Report;

my $MAX_ROWS = 5000;

sub export_csv {
    my ($dbh, $user, %f) = @_;
    PIMS::Security::authorize($user, 'audit.read');
    my $limit = defined $f{limit} && length $f{limit} ? int($f{limit}) : 1000;
    die "Export limit must be between 1 and $MAX_ROWS\n" if $limit < 1 || $limit > $MAX_ROWS;
    if (defined $f{entity} && length $f{entity}) {
        die "Entity may use letters and underscores only\n" unless $f{entity} =~ /^[a-z_]{2,20}$/;
    }
    if (defined $f{outcome} && length $f{outcome}) {
        die "Outcome must be OK, DENIED or FAILED\n" unless $f{outcome} =~ /^(OK|DENIED|FAILED)$/;
    }
    my $rows = PIMS::Audit::search($dbh, $limit, entity => $f{entity}, outcome => $f{outcome});
    my $body = [ map { [ $_->{logged_at}, $_->{username} // '', $_->{action}, $_->{entity},
                         $_->{entity_id} // '', $_->{outcome} ] } @$rows ];
    return PIMS::Report::to_csv([qw(When User Action Entity EntityId Outcome)], $body);
}

1;
