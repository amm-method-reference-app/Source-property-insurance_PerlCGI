package PIMS::Audit;
# Records who did what, to which entity, and the outcome. Never records passwords.
use strict;
use warnings;

sub record {
    my ($dbh, $user_id, $action, $entity, $entity_id, $outcome) = @_;
    $outcome ||= 'OK';
    $dbh->do(q{INSERT INTO audit_log (user_id, action, entity, entity_id, outcome) VALUES (?,?,?,?,?)},
             undef, $user_id, $action, $entity, defined $entity_id ? "$entity_id" : undef, $outcome);
    return 1;
}

sub search {
    my ($dbh, $limit, %f) = @_;
    my @where = ('1=1');
    my @args;
    if ($f{entity}) { push @where, 'entity = ?'; push @args, $f{entity}; }
    if ($f{outcome}) { push @where, 'outcome = ?'; push @args, $f{outcome}; }
    my $sql = 'SELECT a.audit_id, a.logged_at, u.username, a.action, a.entity, a.entity_id, a.outcome '
            . 'FROM audit_log a LEFT JOIN users u ON u.user_id = a.user_id '
            . 'WHERE ' . join(' AND ', @where) . ' ORDER BY a.audit_id DESC LIMIT ?';
    push @args, int($limit);
    return $dbh->selectall_arrayref($sql, { Slice => {} }, @args);
}

1;
