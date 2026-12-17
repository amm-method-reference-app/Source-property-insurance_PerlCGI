package PIMS::Consent;
# Marketing consent. Each customer's consent is kept per channel as a history of grant and withdraw
# records. The current state for a channel is the most recent record; a customer with no record has
# not consented. Marketing is sent only where consent is currently granted, and every record is kept
# so the history of what was agreed, and when, can be shown.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(iso_date in_list);
use PIMS::Audit;

our @CHANNELS = qw(EMAIL POST PHONE);

sub record {
    my ($dbh, $user, $customer_id, $channel, $granted, $on) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    in_list('Channel', $channel, @CHANNELS);
    die "Granted must be 1 (yes) or 0 (no)\n" unless defined $granted && ($granted eq '0' || $granted eq '1');
    my $date = iso_date('Date', $on);
    my $c = $dbh->selectrow_array(q{SELECT customer_id FROM customers WHERE customer_id = ?}, undef, $customer_id);
    die "Customer not found\n" unless defined $c;
    $dbh->do(q{INSERT INTO consents (customer_id, channel, granted, recorded_on, recorded_by) VALUES (?,?,?,?,?)},
             undef, $customer_id, $channel, $granted + 0, $date, $user->{user_id});
    my $id = $dbh->last_insert_id(undef, undef, 'consents', 'consent_id');
    PIMS::Audit::record($dbh, $user->{user_id}, $granted ? 'consent.grant' : 'consent.withdraw', 'customer', $customer_id);
    return $id;
}

# Current state for one channel: 1 if the latest record grants, otherwise 0 (never recorded counts as 0).
sub granted {
    my ($dbh, $user, $customer_id, $channel) = @_;
    PIMS::Security::authorize($user, 'report.read');
    in_list('Channel', $channel, @CHANNELS);
    my ($g) = $dbh->selectrow_array(
        q{SELECT granted FROM consents WHERE customer_id = ? AND channel = ? ORDER BY consent_id DESC LIMIT 1},
        undef, $customer_id, $channel);
    return defined $g && $g ? 1 : 0;
}

# Every channel with its current state for a customer.
sub status {
    my ($dbh, $user, $customer_id) = @_;
    return { map { $_ => granted($dbh, $user, $customer_id, $_) } @CHANNELS };
}

# Full history for a customer, oldest first.
sub history {
    my ($dbh, $user, $customer_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT consent_id, channel, granted, recorded_on FROM consents WHERE customer_id = ? ORDER BY consent_id},
        { Slice => {} }, $customer_id);
}

# Refuses a marketing send unless consent is granted on the channel. Returns 1 when allowed.
sub require_for_marketing {
    my ($dbh, $user, $customer_id, $channel) = @_;
    die "No marketing consent on channel $channel\n" unless granted($dbh, $user, $customer_id, $channel);
    return 1;
}

# Customers who may be sent marketing on a channel now: granted on that channel.
sub reachable {
    my ($dbh, $user, $channel) = @_;
    PIMS::Security::authorize($user, 'report.read');
    in_list('Channel', $channel, @CHANNELS);
    my $ids = $dbh->selectall_arrayref(
        q{SELECT c.customer_id FROM customers c WHERE (
            SELECT k.granted FROM consents k WHERE k.customer_id = c.customer_id AND k.channel = ?
            ORDER BY k.consent_id DESC LIMIT 1) = 1 ORDER BY c.customer_id}, undef, $channel);
    return [ map { $_->[0] } @$ids ];
}

1;
