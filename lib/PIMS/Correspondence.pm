package PIMS::Correspondence;
# Letter templates and generated letters. Templates use {{placeholder}} tokens filled from
# the customer record. Unknown tokens are refused rather than printed as raw text.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::Validate qw(required_text);
use PIMS::Money;
use PIMS::DB;

my %TOKENS = map { $_ => 1 } qw(first_name last_name policy_no end_date premium);

sub add_template {
    my ($dbh, $user, $code, $title, $body) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    die "Template code must be upper case letters, digits or underscores, starting with a letter\n"
        unless defined $code && $code =~ /^[A-Z][A-Z0-9_]{1,31}$/;
    my $t = required_text('Template title', $title, 120);
    my $b = required_text('Template body', $body, 4000);
    _check_tokens($b);
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO templates (code, title, body) VALUES (?,?,?)}, undef, $code, $t, $b);
        PIMS::Audit::record($dbh, $user->{user_id}, 'template.add', 'template', $code);
        return $code;
    });
}

sub _check_tokens {
    my ($body) = @_;
    while ($body =~ /\{\{\s*(\w+)\s*\}\}/g) {
        die "Unknown placeholder {{$1}}\n" unless $TOKENS{$1};
    }
    return 1;
}

sub render {
    my ($body, %vals) = @_;
    _check_tokens($body);
    $body =~ s/\{\{\s*(\w+)\s*\}\}/defined $vals{$1} ? $vals{$1} : ''/ge;
    return $body;
}

# Generates a letter for a customer from a template, using the customer's first bound policy.
sub generate {
    my ($dbh, $user, $customer_id, $code) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $t = $dbh->selectrow_hashref(q{SELECT code, body FROM templates WHERE code = ?}, undef, $code);
    die "Template not found\n" unless $t;
    my $c = $dbh->selectrow_hashref(q{SELECT first_name, last_name FROM customers WHERE customer_id = ?},
                                    undef, $customer_id);
    die "Customer not found\n" unless $c;
    my $p = $dbh->selectrow_hashref(
        q{SELECT p.policy_no, p.end_date, p.premium_cents FROM policies p
          WHERE p.customer_id = ? ORDER BY p.policy_id DESC LIMIT 1}, undef, $customer_id) // {};
    my $text = render($t->{body},
        first_name => $c->{first_name}, last_name => $c->{last_name},
        policy_no => $p->{policy_no}, end_date => $p->{end_date},
        premium => defined $p->{premium_cents} ? PIMS::Money::format_cents($p->{premium_cents}) : '');
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO letters (customer_id, template_code, body, created_by) VALUES (?,?,?,?)},
                 undef, $customer_id, $code, $text, $user->{user_id});
        my $id = $dbh->last_insert_id(undef, undef, 'letters', 'letter_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'letter.generate', 'customer', $customer_id);
        return $id;
    });
}

sub letters_for {
    my ($dbh, $user, $customer_id) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT letter_id, template_code, created_at FROM letters WHERE customer_id = ? ORDER BY letter_id},
        { Slice => {} }, $customer_id);
}

1;
