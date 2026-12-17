package PIMS::Docs;
# Documents and tasks. Document content is stored as text; titles and entity links are validated.
# Filenames from users are never used as filesystem paths.
use strict;
use warnings;
use PIMS::Security;
use PIMS::Audit;
use PIMS::DB;

my %ENTITY_TABLE = (
    CUSTOMER => ['customers', 'customer_id'],
    POLICY   => ['policies', 'policy_id'],
    CLAIM    => ['claims', 'claim_id'],
);

sub add_document {
    my ($dbh, $user, %a) = @_;
    PIMS::Security::authorize($user, 'customer.write');
    my $entity = $a{entity} // '';
    my $meta = $ENTITY_TABLE{$entity} or die "Unknown document entity\n";
    my ($table, $key) = @$meta;
    my $eid = $a{entity_id} // '';
    die "Entity id must be a number\n" unless $eid =~ /^\d+$/;
    my ($exists) = $dbh->selectrow_array("SELECT $key FROM $table WHERE $key = ?", undef, $eid);
    die "Linked $entity not found\n" unless $exists;
    my $title = _trim($a{title});
    die "Title is required\n" unless length $title;
    die "Title is too long (max 120)\n" if length $title > 120;
    my $content = $a{content} // '';
    die "Content is required\n" unless length $content;
    die "Content is too large (max 64 KB)\n" if length $content > 65536;

    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO documents (entity, entity_id, title, content, uploaded_by) VALUES (?,?,?,?,?)},
                 undef, $entity, $eid, $title, $content, $user->{user_id});
        my $id = $dbh->last_insert_id(undef, undef, 'documents', 'document_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'document.add', lc $entity, $eid);
        return $id;
    });
}

sub documents_for {
    my ($dbh, $user, $entity, $eid) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT document_id, title, uploaded_at FROM documents WHERE entity = ? AND entity_id = ? ORDER BY document_id},
        { Slice => {} }, $entity, $eid);
}

sub add_task {
    my ($dbh, $user, $title, $role, $due) = @_;
    PIMS::Security::authorize($user, 'admin.write');
    $title = _trim($title);
    die "Task title is required\n" unless length $title;
    die "Unknown role\n" unless $role =~ /^(ADMIN|UNDERWRITER|CLAIMS|BILLING|VIEWER)$/;
    die "Due date must be YYYY-MM-DD\n" unless ($due // '') =~ /^\d{4}-\d{2}-\d{2}$/;
    return PIMS::DB::transact($dbh, sub {
        $dbh->do(q{INSERT INTO tasks (title, assigned_role, due_date) VALUES (?,?,?)}, undef, $title, $role, $due);
        my $id = $dbh->last_insert_id(undef, undef, 'tasks', 'task_id');
        PIMS::Audit::record($dbh, $user->{user_id}, 'task.add', 'task', $id);
        return $id;
    });
}

sub tasks_for_role {
    my ($dbh, $user) = @_;
    PIMS::Security::authorize($user, 'report.read');
    return $dbh->selectall_arrayref(
        q{SELECT task_id, title, due_date, status FROM tasks WHERE assigned_role IN (?, 'VIEWER') AND status = 'OPEN'
          ORDER BY due_date}, { Slice => {} }, $user->{role});
}

sub _trim {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/^\s+|\s+$//g;
    return $s;
}

1;
