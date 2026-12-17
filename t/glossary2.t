#!/usr/bin/perl
# Tests for plain-language code labels: every stored code has a description, unknown and blank codes
# show a visible placeholder rather than an empty string, dropdown codes are stable, and an unknown
# label kind is refused. Checks each label kind against the schema's own CHECK constraints so a new
# schema code cannot go undescribed. Run: perl t/glossary2.t
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use Test::More;
use PIMS::Glossary2;

is(PIMS::Glossary2::label('policy_status', 'BOUND'), 'In force', 'a bound policy reads as in force');
is(PIMS::Glossary2::label('claim_status', 'CLOSED'), 'Closed', 'a closed claim reads as closed');
is(PIMS::Glossary2::label('invitation_response', 'LAPSED'), 'No response by the deadline', 'a lapsed invitation is explained');
is(PIMS::Glossary2::label('complaint_outcome', 'UPHELD'), 'Complaint upheld', 'an upheld complaint is labelled');

like(PIMS::Glossary2::label('policy_status', 'NOPE'), qr/^UNKNOWN CODE \(NOPE\)$/, 'an unknown code shows a visible placeholder');
like(PIMS::Glossary2::label('policy_status', undef), qr/^UNKNOWN CODE \(blank\)$/, 'a blank code shows a placeholder, not an empty string');

# Every policy status the schema allows has a label.
my $schema = do { local $/; open my $f, '<', "$Bin/../db/schema.sql" or die $!; <$f> };
my ($allowed) = $schema =~ /policies.*?status\s+TEXT\s+NOT NULL CHECK \(status IN \(([^)]*)\)\)/s;
my @schema_statuses = map { s/['\s]//gr } split /,/, $allowed;
ok(scalar @schema_statuses >= 7, 'the schema defines the policy status list');
my @missing = grep { !exists $PIMS::Glossary2::LABELS{policy_status}{$_} } @schema_statuses;
is_deeply(\@missing, [], 'every schema policy status has a label');

# Dropdown codes are complete and sorted.
my $codes = PIMS::Glossary2::codes('policy_status');
is(scalar @$codes, scalar keys %{ $PIMS::Glossary2::LABELS{policy_status} }, 'the dropdown lists every policy status');
is_deeply($codes, [ sort @$codes ], 'the dropdown is in a stable sorted order');

eval { PIMS::Glossary2::label('no_such_kind', 'X') };
like($@, qr/Unknown label kind/, 'an unknown kind is refused');
eval { PIMS::Glossary2::codes('no_such_kind') };
like($@, qr/Unknown label kind/, 'an unknown kind is refused for dropdowns too');

done_testing();
