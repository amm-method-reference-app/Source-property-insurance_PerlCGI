package PIMS::Import;
# Customer import from CSV. Each row is validated and then created through the same
# PIMS::Customer::create_customer rules used on screen. Imports run in two steps: a dry run that
# reports every row's outcome without writing anything, then a confirmed run that creates only the
# rows that passed. A row that fails never blocks the rows around it, and duplicates are reported
# rather than merged.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Customer;
use PIMS::DB;
use PIMS::Audit;

our $MAX_ROWS = 500;
our @HEADER = qw(last_name first_name email phone);

# Parses CSV text into rows of fields. Handles quoted fields with commas and doubled quotes.
# Returns an arrayref of arrayrefs. Dies on an unterminated quote.
sub parse_csv {
    my ($text) = @_;
    die "Import file is empty\n" unless defined $text && $text =~ /\S/;
    $text =~ s/\r\n?/\n/g;
    my (@rows, @fields, $field, $inq);
    $field = '';
    my @chars = split //, $text;
    for (my $i = 0; $i < @chars; $i++) {
        my $c = $chars[$i];
        if ($inq) {
            if ($c eq '"') {
                if (($chars[$i + 1] // '') eq '"') { $field .= '"'; $i++ }
                else { $inq = 0 }
            }
            else { $field .= $c }
        }
        elsif ($c eq '"') { $inq = 1 }
        elsif ($c eq ',') { push @fields, $field; $field = '' }
        elsif ($c eq "\n") {
            push @fields, $field;
            push @rows, [@fields] unless !grep { length } @fields;
            @fields = ();
            $field = '';
        }
        else { $field .= $c }
    }
    die "Unterminated quoted field in import\n" if $inq;
    if (@fields || length $field) { push @fields, $field; push @rows, [@fields] }
    return \@rows;
}

# Maps the header row to column positions. The header must contain last_name and first_name.
sub _columns {
    my ($header) = @_;
    my %pos;
    for my $i (0 .. $#$header) {
        my $name = lc $header->[$i];
        $name =~ s/^\s+|\s+$//g;
        $pos{$name} = $i;
    }
    for my $req (qw(last_name first_name)) {
        die "Import header must include '$req'\n" unless exists $pos{$req};
    }
    return \%pos;
}

# Dry run or confirmed run. Returns { rows => [ {line, status, message} ], created, rejected }.
sub run {
    my ($dbh, $user, $text, %opt) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $confirm = $opt{confirm} ? 1 : 0;
    my $rows = parse_csv($text);
    die "Import has no data rows\n" unless @$rows > 1;
    my $cols = _columns(shift @$rows);
    die "Import has more than $MAX_ROWS rows; split the file\n" if @$rows > $MAX_ROWS;

    my @report;
    my ($created, $rejected) = (0, 0);
    my %seen;   # names accepted earlier in this file, so a dry run matches the confirmed run
    for my $n (0 .. $#$rows) {
        my $r = $rows->[$n];
        my $line = $n + 2;
        my %v = map { $_ => (exists $cols->{$_} ? ($r->[ $cols->{$_} ] // '') : '') } @HEADER;
        my $res = eval {
            if ($confirm) {
                _check_row($dbh, \%v, \%seen);
                my $id = PIMS::Customer::create_customer($dbh, $user, %v);
                { status => 'CREATED', message => "customer $id" };
            }
            else {
                _check_row($dbh, \%v, \%seen);
                { status => 'WOULD CREATE', message => 'passes validation' };
            }
        };
        if (!$res) {
            my $err = $@ || 'unknown error';
            $err =~ s/\s+$//;
            $res = { status => 'REJECTED', message => $err };
            $rejected++;
        }
        $created++ if $res->{status} eq 'CREATED';
        push @report, { line => $line, status => $res->{status}, message => $res->{message} };
    }
    PIMS::Audit::record($dbh, $user->{user_id}, $confirm ? 'import.confirm' : 'import.dryrun', 'customer', undef)
        if $confirm;
    return { rows => \@report, created => $created, rejected => $rejected, confirmed => $confirm };
}

# Validation without a write: mirrors create_customer's rules, including the duplicate check.
sub _check_row {
    my ($dbh, $v, $seen) = @_;
    my $last = _trim($v->{last_name});
    my $first = _trim($v->{first_name});
    die "Last name is required\n" unless length $last;
    die "First name is required\n" unless length $first;
    die "Email looks invalid\n" if length($v->{email} // '') && $v->{email} !~ /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
    my $key = lc("$last\x1f$first");
    die "Duplicate of a row earlier in this file\n" if $seen->{$key};
    my $dup = $dbh->selectrow_array(
        q{SELECT customer_id FROM customers WHERE lower(last_name) = lower(?) AND lower(first_name) = lower(?)},
        undef, $last, $first);
    die "Possible duplicate of customer $dup\n" if $dup;
    $seen->{$key} = 1;
    return 1;
}

sub _trim {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/^\s+|\s+$//g;
    return $s;
}

1;
