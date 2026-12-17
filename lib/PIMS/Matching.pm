package PIMS::Matching;
# Duplicate-customer finder. Customers are compared on a normalised surname, forename and postcode
# of their properties, and on email. The finder reports candidate pairs for a person to review; it
# never merges records. Merging is left to an administrator, because a wrong merge loses history.
use strict;
use warnings;
use PIMS::Security;
use PIMS::DB;

# Lower-case letters only, so "O'Brien", "obrien" and "O Brien" compare equal.
sub normalise_name {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s = lc $s;
    $s =~ s/[^a-z]//g;
    return $s;
}

# Customers who share a normalised surname and forename, or an email address.
sub candidate_pairs {
    my ($dbh, $user, $limit) = @_;
    PIMS::Security::authorize($user, 'report.read');
    my $lim = int($limit // 100);
    die "Limit must be between 1 and 500\n" if $lim < 1 || $lim > 500;
    my $rows = $dbh->selectall_arrayref(
        q{SELECT customer_id, last_name, first_name, email FROM customers ORDER BY customer_id}, { Slice => {} });
    my (%by_name, %by_email);
    for my $r (@$rows) {
        push @{ $by_name{ normalise_name($r->{last_name}) . '|' . normalise_name($r->{first_name}) } }, $r;
        my $e = lc($r->{email} // '');
        push @{ $by_email{$e} }, $r if length $e;
    }
    my (@pairs, %seen);
    for my $group (values %by_name, values %by_email) {
        next unless @$group > 1;
        for my $i (0 .. $#$group) {
            for my $j ($i + 1 .. $#$group) {
                my ($a, $b) = sort { $a <=> $b } ($group->[$i]{customer_id}, $group->[$j]{customer_id});
                next if $seen{"$a:$b"}++;
                my $reason = (normalise_name($group->[$i]{last_name}) eq normalise_name($group->[$j]{last_name})
                              && normalise_name($group->[$i]{first_name}) eq normalise_name($group->[$j]{first_name}))
                           ? 'same name' : 'same email';
                push @pairs, { a => $a, b => $b, reason => $reason };
                last if @pairs >= $lim;
            }
            last if @pairs >= $lim;
        }
        last if @pairs >= $lim;
    }
    return [ sort { $a->{a} <=> $b->{a} || $a->{b} <=> $b->{b} } @pairs ];
}

1;
