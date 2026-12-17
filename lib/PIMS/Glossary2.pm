package PIMS::Glossary2;
# Plain-language status and code descriptions for screens. Each code the system stores (policy
# status, claim status, complaint outcome, invitation response) has one description here, so a
# screen never shows a raw code to a user and a new code cannot appear without a description. Unknown
# codes map to a visible placeholder, never to a blank, so a gap is noticed rather than hidden.
use strict;
use warnings;

our %LABELS = (
    policy_status => {
        QUOTED    => 'Quoted, not yet bound',
        REFERRED  => 'Referred to an underwriter',
        BOUND     => 'In force',
        CANCELLED => 'Cancelled',
        EXPIRED   => 'Expired',
        DECLINED  => 'Declined',
        LAPSED    => 'Lapsed for non-payment',
    },
    claim_status => {
        OPEN   => 'Open',
        CLOSED => 'Closed',
    },
    invitation_response => {
        ACCEPTED => 'Accepted the renewal',
        DECLINED => 'Declined the renewal',
        LAPSED   => 'No response by the deadline',
    },
    complaint_outcome => {
        UPHELD   => 'Complaint upheld',
        REJECTED => 'Complaint not upheld',
    },
);

sub label {
    my ($kind, $code) = @_;
    die "Unknown label kind '" . ($kind // '') . "'\n" unless exists $LABELS{ $kind // '' };
    return 'UNKNOWN CODE (' . ($code // 'blank') . ')' unless defined $code && exists $LABELS{$kind}{$code};
    return $LABELS{$kind}{$code};
}

# Every code of a kind, for a dropdown, in a stable order.
sub codes {
    my ($kind) = @_;
    die "Unknown label kind '" . ($kind // '') . "'\n" unless exists $LABELS{ $kind // '' };
    return [ sort keys %{ $LABELS{$kind} } ];
}

1;
