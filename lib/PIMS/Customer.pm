package PIMS::Customer;
# Customers and their insured properties.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Money;
use PIMS::DB;
use PIMS::Policy;

use constant CONSTRUCTIONS => { MASONRY => 1, FRAME => 1, STEEL => 1 };

sub create_customer {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $last = _trim($a{last_name});
    my $first = _trim($a{first_name});
    die "Last name is required\n" unless length $last;
    die "First name is required\n" unless length $first;
    die "Email looks invalid\n" if length($a{email} // '') && $a{email} !~ /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

    my $dup = $dbh->selectrow_array(
        q{SELECT customer_id FROM customers WHERE lower(last_name) = lower(?) AND lower(first_name) = lower(?)},
        undef, $last, $first);
    die "Possible duplicate customer (id $dup). Search before creating.\n" if $dup;

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO customers (last_name, first_name, email, phone) VALUES (?,?,?,?)},
                 undef, $last, $first, $a{email}, $a{phone});
        my $id = $dbh->last_insert_id(undef, undef, 'customers', 'customer_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'customer.create', 'customer', $id);
        return $id;
    });
}

# Edits a customer's name, email and phone. A changed name may not match another customer.
sub update_customer {
    my ($dbh, $user, $customer_id, %a) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    die "Customer id is required\n" unless ($customer_id // '') =~ /^\d+$/;
    my $cur = $dbh->selectrow_hashref(q{SELECT customer_id, last_name, first_name FROM customers WHERE customer_id = ?},
                                      undef, $customer_id);
    die "Customer not found\n" unless $cur;
    my $last = _trim($a{last_name});
    my $first = _trim($a{first_name});
    die "Last name is required\n" unless length $last;
    die "First name is required\n" unless length $first;
    die "Surname is at most 60 characters\n" if length $last > 60;
    die "Forename is at most 60 characters\n" if length $first > 60;
    die "Email looks invalid\n" if length($a{email} // '') && $a{email} !~ /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
    die "Phone may only contain digits, spaces, + - ( )\n" if length($a{phone} // '') && $a{phone} !~ /^[0-9 +()\-]{4,20}$/;

    my $dup = $dbh->selectrow_array(
        q{SELECT customer_id FROM customers WHERE lower(last_name) = lower(?) AND lower(first_name) = lower(?)
          AND customer_id <> ?},
        undef, $last, $first, $customer_id);
    die "Another customer already has this name (id $dup)\n" if $dup;

    return PIMS::DB::transact($dbh, sub {
        my $rows = $dbh->do(q{UPDATE customers SET last_name = ?, first_name = ?, email = ?, phone = ? WHERE customer_id = ?},
                            undef, $last, $first, $a{email} // undef, $a{phone} // undef, $customer_id);
        die "Customer not found\n" unless $rows == 1;
        PIMS::Audit::record($dbh, $user->{user_id}, 'customer.update', 'customer', $customer_id);
        return $customer_id;
    });
}

sub add_property {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $cust = $dbh->selectrow_array(q{SELECT customer_id FROM customers WHERE customer_id = ?}, undef, $a{customer_id});
    die "Customer not found\n" unless $cust;
    die "Address is required\n" unless length _trim($a{address});
    die "Unknown construction type\n" unless CONSTRUCTIONS->{ $a{construction} // '' };
    die "Year built must be between 1800 and 2100\n"
        unless ($a{year_built} // 0) =~ /^\d+$/ && $a{year_built} >= 1800 && $a{year_built} <= 2100;
    my $value = PIMS::Money::parse_cents($a{replacement_value});
    die "Replacement value must be positive\n" unless $value > 0;

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO properties (customer_id, address, city, postcode, construction, year_built, replacement_value_cents)
                   VALUES (?,?,?,?,?,?,?)},
                 undef, $cust, _trim($a{address}), _trim($a{city}), _trim($a{postcode}),
                 $a{construction}, $a{year_built}, $value);
        my $id = $dbh->last_insert_id(undef, undef, 'properties', 'property_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'property.create', 'property', $id);
        return $id;
    });
}

sub search_customers {
    my ($dbh, $user, $term, $limit) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $like = '%' . _trim($term) . '%';
    return $dbh->selectall_arrayref(
        q{SELECT customer_id, last_name, first_name, email FROM customers
          WHERE last_name LIKE ? OR first_name LIKE ? OR email LIKE ?
          ORDER BY last_name, first_name LIMIT ?},
        { Slice => {} }, $like, $like, $like, int($limit));
}

sub get_customer {
    my ($dbh, $user, $id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $c = $dbh->selectrow_hashref(q{SELECT * FROM customers WHERE customer_id = ?}, undef, $id);
    return undef unless $c;
    $c->{properties} = $dbh->selectall_arrayref(
        q{SELECT * FROM properties WHERE customer_id = ? ORDER BY property_id}, { Slice => {} }, $id);
    $c->{policies} = $dbh->selectall_arrayref(
        q{SELECT policy_id, policy_no, status, premium_cents FROM policies WHERE customer_id = ? ORDER BY policy_id},
        { Slice => {} }, $id);
    return $c;
}

# Risk view for one property: the score, band and the reasons behind each point.
sub property_risk {
    my ($dbh, $user, $property_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $p = $dbh->selectrow_hashref(q{SELECT * FROM properties WHERE property_id = ?}, undef, $property_id);
    return undef unless $p;
    my $r = PIMS::Policy::_risk_for($dbh, $p);
    return { property_id => $property_id, score => $r->{score}, band => $r->{band}, reasons => $r->{reasons} };
}

sub _trim {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/^\s+|\s+$//g;
    return $s;
}

1;
