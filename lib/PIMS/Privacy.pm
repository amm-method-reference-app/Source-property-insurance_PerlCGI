package PIMS::Privacy;
# Data subject requests. Export gathers everything held about one customer as a single structure,
# for a subject access request. Anonymise removes the personal identifiers (name, contact details,
# property addresses and uploaded documents) while keeping the policy, invoice, claim and ledger
# figures, because the financial records must remain intact for audit and reinsurance. Anonymising
# is one-way: the customer row keeps its id, and a later export shows only the placeholder.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Validate qw(required_text);
use PIMS::Audit;
use PIMS::DB;

our $PLACEHOLDER = 'ANONYMISED';

sub export {
    my ($dbh, $user, $customer_id) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $c = $dbh->selectrow_hashref(
        q{SELECT customer_id, last_name, first_name, email, phone, created_at FROM customers WHERE customer_id = ?},
        undef, $customer_id);
    die "Customer not found\n" unless $c;
    my $data = {
        customer   => $c,
        properties => $dbh->selectall_arrayref(
            q{SELECT property_id, address, city, postcode FROM properties WHERE customer_id = ? ORDER BY property_id},
            { Slice => {} }, $customer_id),
        policies   => $dbh->selectall_arrayref(
            q{SELECT policy_id, policy_no, status, premium_cents, start_date, end_date FROM policies
              WHERE customer_id = ? ORDER BY policy_id}, { Slice => {} }, $customer_id),
        documents  => $dbh->selectall_arrayref(
            q{SELECT document_id, title, uploaded_at FROM documents WHERE entity = 'CUSTOMER' AND entity_id = ?
              ORDER BY document_id}, { Slice => {} }, $customer_id),
    };
    PIMS::Audit::record($dbh, $user->{user_id}, 'privacy.export', 'customer', $customer_id);
    return $data;
}

# Anonymises a customer. Refused while any policy is still BOUND or any invoice is OPEN, so no live
# contract or unpaid balance is left without an identifiable customer.
sub anonymise {
    my ($dbh, $user, $customer_id, $reason) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    my $why = required_text('Reason for anonymisation', $reason, 200);
    my $c = $dbh->selectrow_hashref(
        q{SELECT customer_id, last_name FROM customers WHERE customer_id = ?}, undef, $customer_id);
    die "Customer not found\n" unless $c;
    die "Already anonymised\n" if $c->{last_name} eq $PLACEHOLDER;
    my ($live) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM policies WHERE customer_id = ? AND status IN ('BOUND','QUOTED','REFERRED')},
        undef, $customer_id);
    die "Customer has $live live policy(ies); cancel or expire them first\n" if $live;
    my ($open) = $dbh->selectrow_array(
        q{SELECT COUNT(*) FROM invoices i JOIN policies p ON p.policy_id = i.policy_id
          WHERE p.customer_id = ? AND i.status = 'OPEN'}, undef, $customer_id);
    die "Customer has $open open invoice(s)\n" if $open;

    return PIMS::DB::transact($dbh, sub {
        # Unique name key: the placeholder carries the id so the row stays unique.
        $dbh->do(q{UPDATE customers SET last_name = ?, first_name = ?, email = NULL, phone = NULL WHERE customer_id = ?},
                 undef, $PLACEHOLDER, "ID$customer_id", $customer_id);
        $dbh->do(q{UPDATE properties SET address = ?, city = ? WHERE customer_id = ?},
                 undef, $PLACEHOLDER, $PLACEHOLDER, $customer_id);
        my $docs = $dbh->do(q{DELETE FROM documents WHERE entity = 'CUSTOMER' AND entity_id = ?}, undef, $customer_id);
        PIMS::Audit::record($dbh, $user->{user_id}, 'privacy.anonymise', 'customer', $customer_id);
        return { customer_id => $customer_id, documents_removed => $docs + 0, reason => $why };
    });
}

# True when a customer row still holds personal identifiers.
sub is_anonymised {
    my ($dbh, $user, $customer_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my ($ln) = $dbh->selectrow_array(q{SELECT last_name FROM customers WHERE customer_id = ?}, undef, $customer_id);
    die "Customer not found\n" unless defined $ln;
    return $ln eq $PLACEHOLDER ? 1 : 0;
}

1;
