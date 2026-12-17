package PIMS::Segments;
# Customer segmentation for pricing and retention review. Each customer is placed in exactly one
# segment from their bound premium and claims history. The rules are defined once, in order, so the
# first matching rule wins and every customer lands somewhere. Segments are reporting groups only:
# they never change a premium or a decision on their own.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Money;

# Rules are checked in order; the first whose conditions all hold names the segment.
our @RULES = (
    { name => 'HIGH_CLAIMS',   test => sub { $_[0]{claims} >= 3 } },
    { name => 'PREMIUM_HIGH',  test => sub { $_[0]{premium_cents} >= 300000 } },
    { name => 'CLAIMS_ONCE',   test => sub { $_[0]{claims} >= 1 } },
    { name => 'STANDARD',      test => sub { $_[0]{policies} >= 1 } },
    { name => 'NO_POLICY',     test => sub { 1 } },
);

sub segment_for {
    my ($facts) = @_;
    for my $r (@RULES) {
        return $r->{name} if $r->{test}->($facts);
    }
    return 'NO_POLICY';
}

# Facts per customer: bound policy count, bound premium total, and claim count across their
# policies. Only BOUND policies count toward the premium and the policy count.
sub customer_facts {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $rows = $dbh->selectall_arrayref(
        q{SELECT c.customer_id,
                 (SELECT COUNT(*) FROM policies p WHERE p.customer_id = c.customer_id AND p.status = 'BOUND') AS policies,
                 (SELECT COALESCE(SUM(p.premium_cents),0) FROM policies p
                   WHERE p.customer_id = c.customer_id AND p.status = 'BOUND') AS premium_cents,
                 (SELECT COUNT(*) FROM claims cl JOIN policies p ON p.policy_id = cl.policy_id
                   WHERE p.customer_id = c.customer_id) AS claims
          FROM customers c ORDER BY c.customer_id}, { Slice => {} });
    return $rows;
}

# Count of customers in each segment, in rule order, with the premium carried by each.
sub summary {
    my ($dbh, $user) = @_;
    my $facts = customer_facts($dbh, $user);
    my %count;
    my %premium;
    for my $f (@$facts) {
        my $s = segment_for($f);
        $count{$s}++;
        $premium{$s} += $f->{premium_cents};
    }
    my @out = map {
        { segment => $_->{name}, customers => $count{ $_->{name} } // 0,
          premium_cents => $premium{ $_->{name} } // 0 }
    } @RULES;
    return \@out;
}

# Which segment one customer falls into, with their facts, for a single customer view.
sub for_customer {
    my ($dbh, $user, $customer_id) = @_;
    my ($f) = grep { $_->{customer_id} == $customer_id } @{ customer_facts($dbh, $user) };
    die "Customer not found\n" unless $f;
    return { %$f, segment => segment_for($f) };
}

1;
