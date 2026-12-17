#!/usr/bin/perl
# CGI front controller. Every request is authenticated by a session cookie and every
# action is authorised again inside the business modules (the trusted boundary).
use strict;
use warnings;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use CGI qw(:standard);
use CGI::Carp qw(fatalsToBrowser);
use DBI;
use PIMS::Config;
use PIMS::Security;
use PIMS::Customer;
use PIMS::Policy;
use PIMS::Claim;
use PIMS::Billing;
use PIMS::Report;
use PIMS::Jobs;
use PIMS::Underwriting;
use PIMS::Docs;
use PIMS::Lifecycle;
use PIMS::Extras;
use PIMS::Admin;
use PIMS::History;
use PIMS::Reserves;
use PIMS::Fraud;
use PIMS::Correspondence;
use PIMS::Collections;
use PIMS::Payouts;
use PIMS::Backup;
use PIMS::Subrogation;
use PIMS::Statements;
use PIMS::Inbox;
use PIMS::Complaints;
use PIMS::Reconciliation;
use PIMS::Ratings;
use PIMS::Sessions;
use PIMS::Integrity;
use PIMS::Glossary;
use PIMS::Diary;
use PIMS::Worksheet;
use PIMS::Matching;
use PIMS::AuditExport;
use PIMS::ApprovalQueue;
use PIMS::Renewals;
use PIMS::Bordereau;
use PIMS::Ledger;
use PIMS::Producers;
use PIMS::Accumulation;
use PIMS::Tax;
use PIMS::Schedule;
use PIMS::NoClaims;
use PIMS::Privacy;
use PIMS::Import;
use PIMS::ClaimSLA;
use PIMS::Segments;
use PIMS::Wording;
use PIMS::Adjuster;
use PIMS::Calendar;
use PIMS::Survey;
use PIMS::ShortRate;
use PIMS::Consent;
use PIMS::Invitation;
use PIMS::Checklist;

# Single-scalar form parameter accessor. Avoids list-context param() warnings and argument misalignment.
sub pv { my $v = scalar CGI::param($_[0]); return $v }
use PIMS::Audit;
use PIMS::Money;

my $cfg = PIMS::Config->load("$Bin/../config/pims.conf");
my $db_file = $cfg->get('db_path');
# Never create a database on a web request: the file must already exist (created by bin/init_db.pl).
if (!-f $db_file) {
    print header(-type => 'text/html', -charset => 'UTF-8', -status => '503 Service Unavailable');
    print "<h1>Database not available</h1><p>Run bin/init_db.pl to create the demo database.</p>";
    exit 0;
}
my $dbh = DBI->connect("dbi:SQLite:dbname=$db_file", '', '', { RaiseError => 1, PrintError => 0 });
if (!$dbh) {
    print header(-type => 'text/html', -charset => 'UTF-8', -status => '503 Service Unavailable');
    print "<h1>Database connection failed</h1><p>Check the database file and permissions.</p>";
    exit 0;
}
$dbh->do('PRAGMA foreign_keys = ON');

my $sid  = cookie('pims_session');
my $user = PIMS::Security::current_user($dbh, $sid);
my $action = pv('action') // 'home';
my $msg = '';

sub esc { CGI::escapeHTML($_[0] // '') }

my $set_cookie;   # set on successful login (new session) or logout (expired cookie)

sub page {
    my ($title, $body) = @_;
    my $nav = '';
    if ($user) {
        $nav = join ' | ', map { qq{<a href="pims.cgi?action=$_->[0]">$_->[1]</a>} } (
            [home => 'Home'], [customers => 'Customers'], [policies => 'Policies'], [claims => 'Claims'],
            [billing => 'Billing'], [referrals => 'Referrals'], [cede => 'Reinsurance'],
            [documents => 'Documents'], [tasks => 'Tasks'], [reports => 'Reports'],
            [lifecycle => 'Lifecycle'], [refunds => 'Refunds'], [commissions => 'Commissions'],
            [plans => 'Instalments'], [recoveries => 'Recoveries'], [fraud => 'Fraud'],
            [moratoriums => 'Moratoriums'], [reserves => 'Reserves'], [fraud_cases => 'Fraud cases'],
            [subrogation => 'Subrogation'], [inbox => 'Inbox'], [complaints => 'Complaints'],
            [reconciliation => 'Reconciliation'], [diary => 'Diary'], [approvals => 'Approvals'],
            [renewals => 'Renewals'], [worksheet => 'Worksheet'], [duplicates => 'Duplicates'],
            [bordereau => 'Bordereau'], [ageing => 'Claims ageing'],
            [ledger => 'Ledger'], [producers => 'Producers'], [accumulation => 'Accumulation'], [import => 'Import'], [noclaims => 'No-claims'], [privacy => 'Privacy'],
            [sla => 'Claim SLA'], [segments => 'Segments'], [wording => 'Wordings'],
            [adjuster => 'Adjuster'], [calendar => 'Calendar'], [survey => 'Surveys'], [shortrate => 'Short-rate'],
            [consent => 'Consent'], [invitations => 'Renewal invitations'], [checklist => 'UW checklist'],
            [letters => 'Letters'], [collections => 'Collections'], [payouts => 'Payouts'],
            ($user->{role} eq 'ADMIN' ? ([jobs => 'Jobs'], [joblog => 'Job log'], [users => 'Users'], [audit => 'Audit'], [backups => 'Backups']) : ()),
            [logout => 'Log out']);
        $nav = qq{<p class="nav">Signed in as } . esc($user->{username}) . " ($user->{role})<br>$nav</p>";
    }
    my %h = (-type => 'text/html', -charset => 'UTF-8');
    $h{-cookie} = $set_cookie if $set_cookie;
    # Fill the CSRF placeholder with this session's token (from the server-side session row).
    my $token = PIMS::Security::csrf_token_for($dbh, $sid) // '';
    $body =~ s/CSRF_PLACEHOLDER/$token/g;
    return header(%h) . <<"HTML";
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>PIMS demo - $title</title>
<style>body{font-family:Arial,sans-serif;background:#eee;margin:0}header{background:#2b5a8a;color:#fff;padding:10px 20px}
main{max-width:1000px;margin:16px auto;background:#fff;padding:16px 24px;border-radius:4px}
table{border-collapse:collapse;width:100%}td,th{border:1px solid #ccc;padding:4px 6px;text-align:left}
.msg{background:#fff3cd;padding:6px}.err{background:#f8d7da;padding:6px}.nav a{color:#2b5a8a}</style></head>
<body><header><b>Property Insurance Management - SYNTHETIC DEMO ONLY</b></header><main>
$nav
<h2>$title</h2>
$body
</main></body></html>
HTML
}

sub form_login {
    return <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">
<input type="hidden" name="action" value="login">
<label>Username <input name="username" required></label><br>
<label>Password <input type="password" name="password" required></label><br>
<button type="submit">Log in</button>
</form>
HTML
}

sub table_of {
    my ($headers, $rows, $keys) = @_;
    my $html = '<table><tr>' . join('', map { "<th>" . esc($_) . "</th>" } @$headers) . "</tr>";
    for my $r (@$rows) {
        $html .= '<tr>' . join('', map { '<td>' . esc($r->{$_}) . '</td>' } @$keys) . '</tr>';
    }
    return $html . '</table>';
}

# ---- Login / logout ----
if ($action eq 'login' && request_method() eq 'POST') {
    my $r = PIMS::Security::login($dbh, $cfg, pv('username') // '', pv('password') // '');
    if ($r->{ok}) {
        $set_cookie = cookie(-name => 'pims_session', -value => $r->{session}, -path => '/', -httponly => 1);
        $user = PIMS::Security::current_user($dbh, $r->{session});
        $msg = 'Signed in.';
        $action = 'home';
    } else {
        $msg = $r->{reason};
        $action = 'login';
    }
}
if ($action eq 'logout') {
    PIMS::Security::logout($dbh, $sid);
    $set_cookie = cookie(-name => 'pims_session', -value => '', -expires => '-1d', -path => '/');
    print page('Logged out', '<p class="msg">You have been logged out.</p>' . form_login());
    $dbh->disconnect;
    exit;
}

if ($user && $user->{must_change_password_flag}) {
    $action = 'change_password' unless $action eq 'change_password' || $action eq 'logout';
}

if (!$user) {
    my $note = $msg ? qq{<p class="err">} . esc($msg) . '</p>' : '';
    print page('Sign in', $note . form_login());
    $dbh->disconnect;
    exit;
}

# ---- Authenticated actions. Each call is authorised in the business layer. ----
my $body = '';
# Every POST must carry this session's CSRF token; a forged cross-site POST is refused.
if (request_method() eq 'POST' && $user && !PIMS::Security::csrf_ok($dbh, $sid, param('csrf'))) {
    print page('Refused', '<p class="err">Your form expired or was not submitted from this site. Reload the page and try again.</p>');
    $dbh->disconnect;
    exit 0;
}
my $ok = eval {
    if ($action eq 'home') {
        my ($c) = $dbh->selectrow_array('SELECT COUNT(*) FROM customers');
        my $d = PIMS::Payouts::dashboard($dbh, $user, _today());
        my @cards = (
            ['Customers', $c], ['Bound policies', $d->{bound_policies}], ['Referred policies', $d->{referred}],
            ['Lapsed policies', $d->{lapsed}], ['Open claims', $d->{open_claims}], ['Fraud holds', $d->{fraud_holds}],
            ['Open reserves', PIMS::Money::format_cents($d->{open_reserves_cents})],
            ['Overdue invoices', $d->{overdue_invoices}], ['Pending refunds', $d->{open_refunds}],
            ['Unread notices', $d->{unread_notices}],
        );
        $body = qq{<p class="msg">} . esc($msg) . '</p><table>'
              . join('', map { '<tr><td>' . esc($_->[0]) . '</td><td><b>' . esc($_->[1]) . '</b></td></tr>' } @cards)
              . '</table>';
    }
    elsif ($action eq 'customers') {
        PIMS::Security::authorize($user, 'report.read');
        my $term = pv('q') // '';
        my $rows = PIMS::Customer::search_customers($dbh, $user, $term, $cfg->get('search_limit'));
        $body = qq{<form><input type="hidden" name="action" value="customers"><input name="q" value="} . esc($term)
              . qq{"><button>Search</button></form>};
        $body .= '<table><tr><th>ID</th><th>Surname</th><th>Forename</th><th>Email</th></tr>'
              . join('', map { qq{<tr><td><a href="pims.cgi?action=customer&id=$_->{customer_id}">$_->{customer_id}</a></td>}
                              . '<td>' . esc($_->{last_name}) . '</td><td>' . esc($_->{first_name})
                              . '</td><td>' . esc($_->{email}) . '</td></tr>' } @$rows) . '</table>';
    }
    elsif ($action eq 'new_customer') {
        if (request_method() eq 'POST') {
            my $id = PIMS::Customer::create_customer($dbh, $user, last_name => pv('last_name'),
                first_name => pv('first_name'), email => pv('email'), phone => pv('phone'));
            $msg = "Customer $id created.";
            $action = 'customers';
            $body = qq{<p class="msg">} . esc($msg) . '</p>';
        } else {
            $body = <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="new_customer">
Surname <input name="last_name" required><br>Forename <input name="first_name" required><br>
Email <input name="email"><br>Phone <input name="phone"><br><button>Create customer</button></form>
HTML
        }
    }
    elsif ($action eq 'policies') {
        my $rows = PIMS::Policy::search_policies($dbh, $user, status => pv('status') // '', limit => $cfg->get('search_limit'));
        $body = '<table><tr><th>Policy</th><th>Surname</th><th>Forename</th><th>Status</th><th>Premium</th><th>EndDate</th></tr>'
              . join('', map { qq{<tr><td><a href="pims.cgi?action=policy_detail&policy_id=$_->{policy_id}">} . esc($_->{policy_no})
                              . '</a></td><td>' . esc($_->{last_name}) . '</td><td>' . esc($_->{first_name})
                              . '</td><td>' . esc($_->{status}) . '</td><td>'
                              . esc(PIMS::Money::format_cents($_->{premium_cents})) . '</td><td>' . esc($_->{end_date})
                              . '</td></tr>' } @$rows) . '</table>';
    }
    elsif ($action eq 'quote') {
        if (request_method() eq 'POST') {
            my $q = PIMS::Policy::quote($dbh, $user, property_id => pv('property_id'),
                sum_insured => pv('sum_insured'), deductible => pv('deductible'),
                start_date => pv('start_date'), end_date => pv('end_date'), cfg => $cfg);
            $body = qq{<p class="msg">Quote $q->{policy_no}: status $q->{status}, premium } .
                    PIMS::Money::format_cents($q->{premium_cents}) . '</p>';
        } else {
            $body = <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="quote">
Property ID <input name="property_id" required><br>Sum insured <input name="sum_insured" required><br>
Deductible <input name="deductible" value="250"><br>
Start <input name="start_date" value="2026-01-01"> End <input name="end_date" value="2027-01-01"><br>
<button>Quote</button></form>
HTML
        }
    }
    elsif ($action eq 'claims') {
        if (request_method() eq 'POST' && pv('policy_id')) {
            my $c = PIMS::Claim::open_claim($dbh, $user, policy_id => pv('policy_id'),
                loss_date => pv('loss_date'), description => pv('description'));
            $body = qq{<p class="msg">Claim $c->{claim_no} opened.</p>};
        }
        if (defined pv('q')) {
            my $rows = PIMS::Claim::search_claims($dbh, $user, pv('q'), $cfg->get('search_limit'));
            $body .= '<table><tr><th>Claim</th><th>Policy</th><th>Surname</th><th>Loss</th><th>Status</th><th>Reserve</th><th>Paid</th></tr>'
                  . join('', map { qq{<tr><td><a href="pims.cgi?action=claim_detail&claim_id=$_->{claim_id}">} . esc($_->{claim_no})
                                  . '</a></td><td>' . esc($_->{policy_no}) . '</td><td>' . esc($_->{last_name})
                                  . '</td><td>' . esc($_->{loss_date}) . '</td><td>' . esc($_->{status})
                                  . '</td><td>' . esc(PIMS::Money::format_cents($_->{reserve_cents}))
                                  . '</td><td>' . esc(PIMS::Money::format_cents($_->{paid_cents})) . '</td></tr>' } @$rows)
                  . '</table>';
        }
        $body .= <<'HTML';
<form method="get" action="pims.cgi"><input type="hidden" name="action" value="claims">
Search claim no, policy no or surname <input name="q" required minlength="2"><button>Search</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="claims">
Policy ID <input name="policy_id" required><br>Loss date <input name="loss_date" value="2026-03-01"><br>
Description <input name="description" required><br><button>Open claim</button></form>
HTML
    }
    elsif ($action eq 'billing') {
        my $rows = $dbh->selectall_arrayref(
            q{SELECT i.invoice_id, p.policy_no, i.due_date, i.status, i.amount_cents FROM invoices i
              JOIN policies p ON p.policy_id = i.policy_id ORDER BY i.invoice_id LIMIT ?},
            { Slice => {} }, $cfg->get('search_limit'));
        PIMS::Security::authorize($user, 'report.read');
        my @shown = map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}) } } @$rows;
        $body = table_of([qw(Invoice Policy Due Status Amount)], \@shown,
                         [qw(invoice_id policy_no due_date status amount_cents)]);
    }
    elsif ($action eq 'reports') {
        my $which = pv('report') // '';
        if ($which) {
            my %gen = (policies => \&PIMS::Report::policy_report, claims => \&PIMS::Report::claims_report,
                       billing => \&PIMS::Report::billing_report);
            die "Unknown report\n" unless $gen{$which};
            my $csv = $gen{$which}->($dbh, $user, status => pv('status') // '');
            print header(-type => 'text/csv', -charset => 'UTF-8',
                         -attachment => "$which.csv");
            print $csv;
            exit;
        }
        $body = '<ul><li><a href="pims.cgi?action=reports&report=policies">Policy register (CSV)</a></li>'
              . '<li><a href="pims.cgi?action=reports&report=claims">Claims register (CSV)</a></li>'
              . '<li><a href="pims.cgi?action=reports&report=billing">Billing register (CSV)</a></li></ul>';
    }
    elsif ($action eq 'jobs') {
        PIMS::Security::authorize($user, 'job.run');
        if (request_method() eq 'POST') {
            my $job = pv('job') // '';
            my %run = (
                expire   => sub { PIMS::Jobs::expire_policies($dbh, _today()) },
                overdue  => sub { PIMS::Jobs::flag_overdue_invoices($dbh, _today()) },
                fraud    => sub { PIMS::Jobs::fraud_review($dbh) },
                lapse    => sub { PIMS::Jobs::lapse_nonpayment($dbh, _today(), $cfg->get('grace_days') // 30) },
                payout   => sub { PIMS::Jobs::commission_payout($dbh, _today()) },
            );
            die "Unknown job\n" unless $run{$job};
            my $r = $run{$job}->();
            $body = qq{<p class="msg">} . esc("$r->{job}: $r->{status}") . '</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="jobs">
<button name="job" value="expire">Expire policies</button>
<button name="job" value="overdue">Flag overdue invoices</button>
<button name="job" value="fraud">Fraud review</button>
<button name="job" value="lapse">Lapse for non-payment</button>
<button name="job" value="payout">Commission payout (today)</button></form>
HTML
    }
    elsif ($action eq 'referrals') {
        if (request_method() eq 'POST' && pv('referral_id')) {
            my $to = PIMS::Underwriting::decide($dbh, $user, pv('referral_id'), pv('decision') // '');
            $body = qq{<p class="msg">Referral decided. Policy is now } . esc($to) . '</p>';
        }
        my $rows = PIMS::Underwriting::referral_queue($dbh, $user);
        my @shown = map { +{ %$_, premium_cents => PIMS::Money::format_cents($_->{premium_cents}) } } @$rows;
        $body .= table_of([qw(Referral Policy Premium Reason)], \@shown,
                          [qw(referral_id policy_no premium_cents reason)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="referrals">
Referral ID <input name="referral_id" required>
<select name="decision"><option>APPROVED</option><option>DECLINED</option></select>
<button>Record decision</button></form>
HTML
    }
    elsif ($action eq 'cede') {
        if (request_method() eq 'POST') {
            my $ceded = PIMS::Underwriting::cede($dbh, $user, pv('policy_id'), pv('treaty_id'));
            $body = qq{<p class="msg">Ceded } . PIMS::Money::format_cents($ceded) . '.</p>';
        }
        my $treaties = $dbh->selectall_arrayref(
            q{SELECT treaty_id, reinsurer, share_bp, retention_cents FROM treaties WHERE active = 1 ORDER BY treaty_id},
            { Slice => {} });
        my @t = map { +{ %$_, retention_cents => PIMS::Money::format_cents($_->{retention_cents}) } } @$treaties;
        $body .= table_of([qw(Treaty Reinsurer ShareBP Retention)], \@t,
                          [qw(treaty_id reinsurer share_bp retention_cents)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="cede">
Policy ID <input name="policy_id" required> Treaty ID <input name="treaty_id" required>
<button>Cede</button></form>
HTML
    }
    elsif ($action eq 'documents') {
        my $entity = uc(pv('entity') // 'CUSTOMER');
        my $eid = pv('entity_id') // '';
        if (request_method() eq 'POST' && length $eid) {
            my $id = PIMS::Docs::add_document($dbh, $user, entity => $entity, entity_id => $eid,
                title => pv('title'), content => pv('content'));
            $body = qq{<p class="msg">Document $id saved.</p>};
        }
        if (length $eid) {
            my $docs = PIMS::Docs::documents_for($dbh, $user, $entity, $eid);
            $body .= table_of([qw(Document Title Uploaded)], $docs, [qw(document_id title uploaded_at)]);
        }
        $body .= <<'HTML';
<form method="get" action="pims.cgi"><input type="hidden" name="action" value="documents">
Entity <select name="entity"><option>CUSTOMER</option><option>POLICY</option><option>CLAIM</option></select>
ID <input name="entity_id" required> <button>Show</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="documents">
Entity <select name="entity"><option>CUSTOMER</option><option>POLICY</option><option>CLAIM</option></select>
ID <input name="entity_id" required><br>Title <input name="title" required><br>
Content <textarea name="content" required></textarea><br><button>Add document</button></form>
HTML
    }
    elsif ($action eq 'tasks') {
        if (request_method() eq 'POST') {
            my $id = PIMS::Docs::add_task($dbh, $user, pv('title'), pv('role'), pv('due'));
            $body = qq{<p class="msg">Task $id added.</p>};
        }
        my $tasks = PIMS::Docs::tasks_for_role($dbh, $user);
        $body .= table_of([qw(Task Due Status)], $tasks, [qw(title due_date status)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="tasks">
Title <input name="title" required> Role <select name="role"><option>UNDERWRITER</option><option>CLAIMS</option><option>BILLING</option><option>VIEWER</option><option>ADMIN</option></select>
Due <input name="due" value="2027-01-31"> <button>Add task</button></form>
HTML
    }
    elsif ($action eq 'lifecycle') {
        my $pid = pv('policy_id') // '';
        my $op = pv('op') // '';
        if (request_method() eq 'POST' && length $pid && $op) {
            my $r;
            if    ($op eq 'endorse') { $r = PIMS::Lifecycle::endorse($dbh, $user, $pid, sum_insured => pv('sum_insured')) }
            elsif ($op eq 'renew')   { $r = PIMS::Lifecycle::renew($dbh, $user, $pid, pv('new_start')) }
            elsif ($op eq 'cancel')  { $r = PIMS::Lifecycle::cancel_pro_rata($dbh, $user, $pid, pv('cancel_date'), $cfg) }
            else { die "Unknown lifecycle operation\n" }
            $body = qq{<p class="msg">} . esc(join ', ', map { "$_=" . ($r->{$_} // '') } sort keys %$r) . '</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="lifecycle">
Policy ID <input name="policy_id" required>
<select name="op"><option value="endorse">Endorse sum insured</option><option value="renew">Renew</option><option value="cancel">Cancel pro-rata</option></select><br>
New sum insured <input name="sum_insured"> New renewal start <input name="new_start" value="2027-01-01">
Cancellation date <input name="cancel_date" value="2026-07-01"><br><button>Run</button></form>
HTML
    }
    elsif ($action eq 'refunds') {
        if (request_method() eq 'POST' && pv('refund_id')) {
            PIMS::Lifecycle::approve_refund($dbh, $user, pv('refund_id'), $cfg);
            $body = '<p class="msg">Refund approved.</p>';
        }
        my $rows = $dbh->selectall_arrayref(
            q{SELECT refund_id, policy_id, amount_cents, reason, status FROM refunds ORDER BY refund_id DESC LIMIT ?},
            { Slice => {} }, $cfg->get('search_limit'));
        my @shown = map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}) } } @$rows;
        $body .= table_of([qw(Refund Policy Amount Reason Status)], \@shown,
                          [qw(refund_id policy_id amount_cents reason status)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="refunds">
Refund ID <input name="refund_id" required><button>Approve refund</button></form>
HTML
    }
    elsif ($action eq 'commissions') {
        if (request_method() eq 'POST') {
            my $amt = PIMS::Extras::set_commission($dbh, $user, pv('policy_id'), pv('broker'), pv('rate_bp'));
            $body = qq{<p class="msg">Commission set to } . PIMS::Money::format_cents($amt) . '.</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="commissions">
Policy ID <input name="policy_id" required> Broker <input name="broker" required>
Rate (basis points, 1% = 100) <input name="rate_bp" value="1500" required><button>Save commission</button></form>
HTML
    }
    elsif ($action eq 'plans') {
        if (request_method() eq 'POST') {
            my $ids = PIMS::Extras::create_instalment_plan($dbh, $user, pv('policy_id'), pv('total'),
                pv('instalments'), pv('first_due'));
            $body = qq{<p class="msg">Created } . scalar(@$ids) . ' instalments.</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="plans">
Policy ID <input name="policy_id" required> Total <input name="total" required>
Instalments <input name="instalments" value="4" required> First due <input name="first_due" value="2027-01-01">
<button>Create plan</button></form>
HTML
    }
    elsif ($action eq 'recoveries') {
        if (request_method() eq 'POST') {
            my $total = PIMS::Extras::record_recovery($dbh, $user, pv('claim_id'), pv('source') // '', pv('amount'));
            $body = qq{<p class="msg">Recovered to date: } . PIMS::Money::format_cents($total) . '</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="recoveries">
Claim ID <input name="claim_id" required>
<select name="source"><option>SUBROGATION</option><option>SALVAGE</option></select>
Amount <input name="amount" required><button>Record recovery</button></form>
HTML
    }
    elsif ($action eq 'fraud') {
        if (request_method() eq 'POST') {
            if (pv('clear')) {
                PIMS::Extras::clear_fraud_flag($dbh, $user, pv('claim_id'), pv('reason'));
                $body = '<p class="msg">Fraud flag cleared with reason recorded.</p>';
            }
        }
        my $rows = $dbh->selectall_arrayref(
            q{SELECT claim_id, claim_no, status, paid_cents FROM claims WHERE fraud_flag = 1 ORDER BY claim_id LIMIT ?},
            { Slice => {} }, $cfg->get('search_limit'));
        my @shown = map { +{ %$_, paid_cents => PIMS::Money::format_cents($_->{paid_cents}) } } @$rows;
        $body .= table_of([qw(Claim Status Paid)], \@shown, [qw(claim_no status paid_cents)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="fraud">
Claim ID <input name="claim_id" required> Reason <input name="reason" required>
<button name="clear" value="1">Clear flag</button></form>
HTML
    }
    elsif ($action eq 'moratoriums') {
        if (request_method() eq 'POST') {
            PIMS::Extras::set_moratorium($dbh, $user, pv('prefix'), pv('reason'), pv('active') ? 1 : 0);
            $body = '<p class="msg">Moratorium saved.</p>';
        }
        my $rows = $dbh->selectall_arrayref(q{SELECT postcode_prefix, reason, active FROM moratoriums ORDER BY postcode_prefix},
                                            { Slice => {} });
        $body .= table_of([qw(Prefix Reason Active)], $rows, [qw(postcode_prefix reason active)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="moratoriums">
Postcode prefix <input name="prefix" required> Reason <input name="reason" required>
<label><input type="checkbox" name="active" value="1" checked> Active</label><button>Save</button></form>
HTML
    }
    elsif ($action eq 'users') {
        if (request_method() eq 'POST') {
            my $op = pv('op') // '';
            my $subop = pv('subop') // '';
            if    ($op eq 'create') { PIMS::Admin::create_user($dbh, $user, username => pv('username'),
                        full_name => pv('full_name'), role => pv('role'), password => pv('password')) }
            elsif ($subop eq 'role')   { PIMS::Admin::set_role($dbh, $user, pv('user_id'), pv('role')) }
            elsif ($subop eq 'toggle') { PIMS::Admin::set_active($dbh, $user, pv('user_id'), pv('active') ? 1 : 0) }
            elsif ($subop eq 'reset')  { PIMS::Admin::reset_password($dbh, $user, pv('user_id'), pv('password')) }
            $body = qq{<p class="msg">} . esc('Done: ' . ($op eq 'create' ? 'create' : $subop)) . '</p>';
        }
        my $rows = PIMS::Admin::list_users($dbh, $user);
        $body .= table_of([qw(ID Username Name Role Active ChangePw)], $rows,
                          [qw(user_id username full_name role active must_change_password)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="users"><input type="hidden" name="op" value="create">
Username <input name="username" required> Full name <input name="full_name" required>
Role <select name="role"><option>ADMIN</option><option>UNDERWRITER</option><option>CLAIMS</option><option>BILLING</option><option>VIEWER</option></select>
Temp password <input type="password" name="password" required><button>Create user</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="users">
User ID <input name="user_id" required>
<select name="subop"><option value="role">Set role</option><option value="toggle">Enable/disable</option><option value="reset">Reset password</option></select>
Role <select name="role"><option>VIEWER</option><option>BILLING</option><option>CLAIMS</option><option>UNDERWRITER</option><option>ADMIN</option></select>
Active <input type="checkbox" name="active" value="1"> Temp password <input type="password" name="password"><button>Apply</button></form>
HTML
    }
    elsif ($action eq 'joblog') {
        PIMS::Security::authorize($user, 'job.run');
        my $rows = PIMS::Admin::job_log($dbh, $user, $cfg->get('search_limit'));
        $body = table_of([qw(Run Job Started Finished Status Detail)], $rows,
                         [qw(job_run_id job_name started_at finished_at status detail)]);
    }
    elsif ($action eq 'change_password') {
        if (request_method() eq 'POST') {
            PIMS::Admin::change_password($dbh, $user, pv('current') // '', pv('new') // '');
            $msg = 'Password changed.';
            $action = 'home';
            $body = qq{<p class="msg">} . esc($msg) . '</p>';
        } else {
            $body = <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="change_password">
Current password <input type="password" name="current" required><br>
New password <input type="password" name="new" required><br>
<button>Change password</button></form>
HTML
        }
    }
    elsif ($action eq 'notifications') {
        my $role = $user->{role};
        my $rows = $dbh->selectall_arrayref(
            q{SELECT notification_id, created_at, message FROM notifications WHERE user_role = ? AND read_flag = 0
              ORDER BY notification_id DESC LIMIT ?}, { Slice => {} }, $role, $cfg->get('search_limit'));
        $body = table_of([qw(Id When Message)], $rows, [qw(notification_id created_at message)]);
    }
    elsif ($action eq 'history') {
        my $pid = pv('policy_id') // '';
        die "Policy id is required\n" unless $pid =~ /^\d+$/;
        my $rows = PIMS::History::policy_history($dbh, $user, $pid);
        $body = table_of([qw(When Action From To By)], $rows,
                         [qw(changed_at action from_status to_status username)]);
    }
    elsif ($action eq 'assign') {
        if (request_method() eq 'POST') {
            PIMS::History::assign_claim($dbh, $user, pv('claim_id'), pv('handler_id'), pv('note'));
            $body = '<p class="msg">Claim assigned.</p>';
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="action" value="assign">
<input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">
Claim ID <input name="claim_id" required> Handler user ID <input name="handler_id" required>
Reason <input name="note" required><button>Assign</button></form>
HTML
    }
    elsif ($action eq 'claim') {
        if (request_method() eq 'POST') {
            PIMS::History::add_claim_note($dbh, $user, pv('claim_id'), pv('note'));
            $body = '<p class="msg">Note added.</p>';
        }
        my $cid = pv('claim_id') // '';
        if ($cid =~ /^\d+$/) {
            my $acts = PIMS::History::claim_activity($dbh, $user, $cid);
            $body .= table_of([qw(When Note By)], $acts, [qw(created_at note username)]);
        }
        $body .= <<'HTML';
<form method="get" action="pims.cgi"><input type="hidden" name="action" value="claim">
Claim ID <input name="claim_id" required><button>Show</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="action" value="claim">
<input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">
Claim ID <input name="claim_id" required> Note <input name="note" required><button>Add note</button></form>
HTML
    }
    elsif ($action eq 'reports2') {
        my $which = pv('report') // '';
        my %gen = (
            reserves   => sub { PIMS::Report::reserve_register($dbh, $user) },
            ageing     => sub { PIMS::Report::receivables_ageing($dbh, $user, pv('as_of') || _today()) },
            commissions=> sub { PIMS::Report::commission_summary($dbh, $user) },
            moratoriums=> sub { PIMS::Report::moratorium_register($dbh, $user) },
            complaints => sub { PIMS::Report::complaints_report($dbh, $user) },
            reconciliation => sub { PIMS::Report::reconciliation_report($dbh, $user, pv('batch') // '') },
        );
        if ($which) {
            die "Unknown report\n" unless $gen{$which};
            my $csv = $gen{$which}->();
            print header(-type => 'text/csv', -charset => 'UTF-8', -attachment => "$which.csv");
            print $csv;
            $dbh->disconnect;
            exit;
        }
        $body = join '', map { qq{<p><a href="pims.cgi?action=reports2&report=$_">$_ (CSV)</a></p>} } sort keys %gen;
    }
    elsif ($action eq 'reserves') {
        my $claim_id = pv('claim_id') // '';
        if (request_method() eq 'POST') {
            if (pv('settle')) {
                my $s = PIMS::Reserves::settle($dbh, $user, $claim_id, pv('amount'), pv('settle_date'));
                $body = qq{<p class="msg">Claim settled for } . PIMS::Money::format_cents($s) . '.</p>';
            } else {
                my $r = PIMS::Reserves::change_reserve($dbh, $user, $claim_id, pv('amount'), pv('reason'));
                $body = qq{<p class="msg">Reserve set to } . PIMS::Money::format_cents($r) . '.</p>';
            }
        }
        if ($claim_id =~ /^\d+$/) {
            my $h = PIMS::Reserves::reserve_history($dbh, $user, $claim_id);
            my @shown = map { +{ %$_, old_cents => PIMS::Money::format_cents($_->{old_cents}),
                                  new_cents => PIMS::Money::format_cents($_->{new_cents}) } } @$h;
            $body .= table_of([qw(When From To Reason User)], \@shown,
                              [qw(changed_at old_cents new_cents reason username)]);
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="reserves">
Claim ID <input name="claim_id" required><br>Amount <input name="amount" required><br>
Reason <input name="reason"><br><button>Set reserve</button>
or <label><input type="checkbox" name="settle" value="1"> settle at this amount on</label>
<input name="settle_date" value="2026-06-30"><button>Record</button></form>
HTML
    }
    elsif ($action eq 'fraud_cases') {
        PIMS::Security::authorize($user, 'report.read');
        if (request_method() eq 'POST') {
            my $claim_id = pv('claim_id');
            if (pv('decide')) {
                PIMS::Fraud::decide($dbh, $user, $claim_id, pv('outcome'), pv('note'));
                $body = '<p class="msg">Fraud decision recorded.</p>';
            } else {
                PIMS::Fraud::open_review($dbh, $user, $claim_id, pv('note'));
                $body = '<p class="msg">Fraud review opened; payments on this claim are held.</p>';
            }
        }
        my $cases = PIMS::Fraud::open_cases($dbh, $user);
        $body .= table_of([qw(Review Claim Opened Note)], $cases, [qw(review_id claim_no opened_at note)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="fraud_cases">
Claim ID <input name="claim_id" required> Note <input name="note" required><button>Open review</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="fraud_cases">
<input type="hidden" name="decide" value="1">Claim ID <input name="claim_id" required>
Outcome <select name="outcome"><option>CLEARED</option><option>CONFIRMED</option></select>
Note <input name="note" required><button>Decide</button></form>
HTML
    }
    elsif ($action eq 'letters') {
        if (request_method() eq 'POST') {
            if (pv('template_code')) {
                my $id = PIMS::Correspondence::generate($dbh, $user, pv('customer_id'), pv('template_code'));
                $body = qq{<p class="msg">Letter $id generated.</p>};
            } else {
                my $code = PIMS::Correspondence::add_template($dbh, $user, pv('code'), pv('title'), pv('body'));
                $body = qq{<p class="msg">Template } . esc($code) . ' saved.</p>';
            }
        }
        if (request_method() ne 'POST' && (pv('customer_id') // '') =~ /^\d+$/) {
            $body .= table_of([qw(Letter Template Created)], PIMS::Correspondence::letters_for($dbh, $user, pv('customer_id')),
                              [qw(letter_id template_code created_at)]);
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="letters">
Customer ID <input name="customer_id" required> Template code <input name="template_code" required><button>Generate letter</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="letters">
Code <input name="code" required> Title <input name="title" required><br>Body (use {{first_name}}, {{last_name}}, {{policy_no}}, {{end_date}}, {{premium}})<br>
<textarea name="body" rows="4" cols="60" required></textarea><br><button>Save template</button></form>
HTML
    }
    elsif ($action eq 'collections') {
        PIMS::Security::authorize($user, 'billing.write');
        my $as_of = pv('as_of') // _today();
        if (request_method() eq 'POST' && pv('pay_policy')) {
            my $ok_r = PIMS::Collections::reinstate_if_paid($dbh, $user, pv('pay_policy'));
            $body = qq{<p class="msg">Policy now } . esc($ok_r) . '.</p>';
        }
        my $rows = PIMS::Collections::arrears_report($dbh, $user, $as_of);
        my @shown = map { +{ %$_, open_cents => PIMS::Money::format_cents($_->{open_cents}) } } @$rows;
        $body .= qq{<form><input type="hidden" name="action" value="collections">As of <input name="as_of" value="} . esc($as_of)
              . qq{"><button>Refresh</button></form>};
        $body .= table_of([qw(Policy Invoices Open Oldest_due Days_late)], \@shown,
                          [qw(policy_no open_invoices open_cents oldest_due days_late)]);
    }
    elsif ($action eq 'payouts') {
        my $dash = PIMS::Payouts::dashboard($dbh, $user, pv('as_of') // _today());
        if (request_method() eq 'POST') {
            my $r = PIMS::Payouts::run_commission_payout($dbh, $user, pv('run_date'));
            $body = qq{<p class="msg">Payout run: } . $r->{brokers} . ' broker(s), total '
                  . PIMS::Money::format_cents($r->{total_cents}) . '.</p>';
        }
        my $run_date = pv('run_date') // '';
        if ($run_date =~ /^\d{4}-\d{2}-\d{2}$/) {
            $body .= table_of([qw(Broker Policies Total)], PIMS::Payouts::payouts_for($dbh, $user, $run_date),
                              [qw(broker policy_count total_cents)]);
        }
        $body .= '<h3>Dashboard</h3>' . table_of([qw(Measure Count)],
            [ map { +{ measure => $_, count => $dash->{$_} } } sort keys %$dash ], [qw(measure count)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="payouts">
Run date <input name="run_date" value="2026-06-30" required><button>Run commission payout (once per date)</button></form>
HTML
    }
    elsif ($action eq 'backups') {
        PIMS::Security::authorize($user, 'admin.write');
        if (request_method() eq 'POST') {
            my $dir = "$Bin/../data/backups";
            my $r = PIMS::Backup::take_backup($dbh, $user, $db_file, $cfg->get('db_marker'), $dir);
            $body = qq{<p class="msg">Backup written and verified. SHA-256 } . esc($r->{sha256}) . '</p>';
        }
        my $rows = $dbh->selectall_arrayref(
            q{SELECT backup_id, file_path, sha256, size_bytes, table_count, created_at FROM backups ORDER BY backup_id DESC LIMIT ?},
            { Slice => {} }, $cfg->get('search_limit'));
        $body .= table_of([qw(ID File SHA256 Bytes Tables Created)], $rows,
                          [qw(backup_id file_path sha256 size_bytes table_count created_at)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="backups"><button>Take backup now</button></form>
HTML
    }
    elsif ($action eq 'claim_detail') {
        my $c = PIMS::History::claim_detail($dbh, $user, pv('claim_id') // '');
        die "Claim not found\n" unless $c;
        my $fraud = $c->{fraud_review} ? esc($c->{fraud_review}{status}) : 'none';
        $body = '<p>' . esc("$c->{claim_no} on $c->{policy_no} | ") . esc($c->{status})
              . ' &middot; fraud review: ' . $fraud . '</p>';
        $body .= '<p>Loss ' . esc($c->{loss_date}) . ': ' . esc($c->{description}) . '</p>';
        $body .= '<p>Reserve ' . PIMS::Money::format_cents($c->{reserve_cents}) . ', paid '
              . PIMS::Money::format_cents($c->{paid_cents}) . '</p>';
        $body .= '<h3>Reserve history</h3>' . table_of([qw(When From To Reason By)],
            [ map { +{ %$_, old_cents => PIMS::Money::format_cents($_->{old_cents}),
                       new_cents => PIMS::Money::format_cents($_->{new_cents}) } } @{ $c->{reserve_history} } ],
            [qw(changed_at old_cents new_cents reason username)]);
        $body .= '<h3>Activity</h3>' . table_of([qw(When Note By)], $c->{activity}, [qw(created_at note username)]);
    }
    elsif ($action eq 'policy_detail') {
        my $p = PIMS::History::policy_detail($dbh, $user, pv('policy_id') // '');
        die "Policy not found\n" unless $p;
        $body = '<p>' . esc("$p->{policy_no} | $p->{last_name}, $p->{first_name} | $p->{status}") . '</p>';
        $body .= '<p>Sum insured ' . PIMS::Money::format_cents($p->{sum_insured_cents}) . ', premium '
              . PIMS::Money::format_cents($p->{premium_cents}) . ', deductible '
              . PIMS::Money::format_cents($p->{deductible_cents}) . '</p>';
        $body .= '<p>Term ' . esc($p->{start_date}) . ' to ' . esc($p->{end_date})
              . ' |risk score ' . esc($p->{risk_score}) . '</p>';
        $body .= '<h3>Invoices</h3>' . table_of([qw(Invoice Amount Due Status)],
            [ map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}) } } @{ $p->{invoices} } ],
            [qw(invoice_id amount_cents due_date status)]);
        $body .= '<h3>Status history</h3>' . table_of([qw(When Action From To By)], $p->{history},
            [qw(changed_at action from_status to_status username)]);
    }
    elsif ($action eq 'subrogation') {
        if (request_method() eq 'POST') {
            my $to = PIMS::Subrogation::move($dbh, $user, pv('claim_id'), pv('to'), pv('note'));
            $body = qq{<p class="msg">Subrogation is now } . esc($to) . '.</p>';
        }
        $body .= table_of([qw(Claim Policy Paid Subrogation)], PIMS::Subrogation::work_list($dbh, $user),
                          [qw(claim_no policy_no paid_cents subro_status)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="subrogation">
Claim ID <input name="claim_id" required> Move to <select name="to"><option>OPEN</option><option>PURSUING</option><option>RECOVERED</option><option>WRITTEN_OFF</option></select><br>
Note <input name="note" required><button>Update</button></form>
HTML
    }
    elsif ($action eq 'statement') {
        my $as_of = pv('as_of') // _today();
        my $st = PIMS::Statements::statement($dbh, $user, pv('id') // '', $as_of);
        my @lines = map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}),
                              paid_cents => PIMS::Money::format_cents($_->{paid_cents}) } } @{ $st->{lines} };
        $body = '<p>' . esc("$st->{customer}{last_name}, $st->{customer}{first_name}") . ' as of ' . esc($as_of) . '</p>';
        $body .= table_of([qw(Invoice Policy Due Status Amount Paid)], \@lines,
                          [qw(invoice_id policy_no due_date status amount_cents paid_cents)]);
        $body .= '<p>Billed ' . PIMS::Money::format_cents($st->{billed_cents}) . ' |Paid '
              . PIMS::Money::format_cents($st->{paid_cents}) . ' |Due ' . PIMS::Money::format_cents($st->{due_cents}) . '</p>';
    }
    elsif ($action eq 'receipt') {
        my $r = PIMS::Statements::receipt($dbh, $user, pv('payment_id') // '');
        $body = '<table>' . join('', map { "<tr><th>$_->[0]</th><td>" . esc($_->[1]) . '</td></tr>' } (
            ['Receipt', $r->{payment_id}], ['Policy', $r->{policy_no}], ['Invoice', $r->{invoice_id}],
            ['Amount', $r->{amount_text}], ['Received', $r->{received_at}], ['Entered by', $r->{username} // ''])) . '</table>';
    }
    elsif ($action eq 'inbox') {
        if (request_method() eq 'POST') {
            if (pv('task_id')) { PIMS::Inbox::complete_task($dbh, $user, pv('task_id')); $body = '<p class="msg">Task done.</p>' }
            if (pv('notice_id')) { PIMS::Inbox::mark_read($dbh, $user, pv('notice_id')); $body = '<p class="msg">Notice read.</p>' }
        }
        $body .= '<h3>Open tasks</h3>' . table_of([qw(ID Task Due)], PIMS::Inbox::open_tasks_for($dbh, $user),
                                                   [qw(task_id title due_date)]);
        $body .= '<h3>Notices</h3>' . table_of([qw(ID Notice Run Read)], PIMS::Inbox::notices_for($dbh, $user, 0),
                                               [qw(notification_id message run_date read_flag)]);
    }
    elsif ($action eq 'complaints') {
        if (request_method() eq 'POST') {
            if (pv('resolve_id')) {
                PIMS::Complaints::resolve($dbh, $user, pv('resolve_id'), pv('outcome'), pv('resolved_on'));
                $body = '<p class="msg">Complaint resolved.</p>';
            } else {
                my $r = PIMS::Complaints::log_complaint($dbh, $user, customer_id => pv('customer_id'),
                    policy_id => pv('policy_id'), summary => pv('summary'), received_on => pv('received_on'));
                $body = qq{<p class="msg">Complaint $r->{complaint_id} logged, due } . esc($r->{due_on}) . '.</p>';
            }
        }
        my $as_of = pv('as_of') // _today();
        $body .= table_of([qw(Complaint Surname Received Due Deadline)],
                          PIMS::Complaints::open_complaints($dbh, $user, $as_of),
                          [qw(complaint_id last_name received_on due_on deadline)]);
        my $rate = PIMS::Complaints::on_time_rate($dbh, $user);
        $body .= '<p>Resolved: ' . $rate->{resolved} . ', closed on time: ' . $rate->{on_time} . '</p>';
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="complaints">
Customer ID <input name="customer_id" required> Policy ID <input name="policy_id"> Received <input name="received_on" value="2026-06-01" required><br>
Summary <input name="summary" required><button>Log complaint</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="complaints">
Complaint ID <input name="resolve_id" required> Outcome <select name="outcome"><option>UPHELD</option><option>REJECTED</option></select>
Resolved on <input name="resolved_on" value="2026-06-10" required><button>Resolve</button></form>
HTML
    }
    elsif ($action eq 'reconciliation') {
        $body = '';
        if (request_method() eq 'POST') {
            # One line per row: policy_no,amount,value_date
            my @lines = map { my ($p, $a, $d) = split /,/, $_; { policy_no => $p // '', amount => $a // '', value_date => $d // '' } }
                        grep { /\S/ } split /\r?\n/, (pv('lines') // '');
            my $r = PIMS::Reconciliation::import_batch($dbh, $user, pv('batch_ref'), \@lines);
            $body = qq{<p class="msg">Batch imported: $r->{lines} lines, matched $r->{MATCHED}, exceptions }
                  . ($r->{lines} - $r->{MATCHED}) . '.</p>';
        }
        if (defined pv('show')) {
            $body .= table_of([qw(Line Policy Amount Value_date Status)],
                              [ map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}) } }
                                @{ PIMS::Reconciliation::exceptions($dbh, $user, pv('show')) } ],
                              [qw(line_no policy_no amount_cents value_date match_status)]);
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="reconciliation">
Batch reference <input name="batch_ref" required><br>
Lines (policy_no,amount,value_date - one per line)<br><textarea name="lines" rows="6" cols="50" required></textarea><br>
<button>Import batch</button></form>
<form method="get" action="pims.cgi"><input type="hidden" name="action" value="reconciliation">Batch reference <input name="show" required><button>Show exceptions</button></form>
HTML
    }
    elsif ($action eq 'search') {
        my $term = pv('q') // '';
        if (length $term) {
            my $h = PIMS::Glossary::search_all($dbh, $user, $term, 10);
            for my $type (qw(customers policies claims complaints)) {
                my @rows = @{ $h->{$type} };
                $body .= "<h3>" . ucfirst($type) . " (" . scalar(@rows) . ")</h3>";
                $body .= '<ul>' . join('', map { '<li>' . esc($_->{label}) . ' (#' . esc($_->{id}) . ')</li>' } @rows) . '</ul>';
            }
        }
        $body .= '<form method="get" action="pims.cgi"><input type="hidden" name="action" value="search">'
              . 'Search customers, policies, claims, complaints <input name="q" minlength="2" required><button>Search</button></form>';
    }
    elsif ($action eq 'diary') {
        if (request_method() eq 'POST') {
            if (pv('done_id')) {
                PIMS::Diary::complete_entry($dbh, $user, pv('done_id'));
                $body = '<p class="msg">Entry marked done.</p>';
            } else {
                my $id = PIMS::Diary::add_entry($dbh, $user, entity => pv('entity'), entity_id => pv('entity_id'),
                                                follow_up_on => pv('follow_up_on'), note => pv('note'));
                $body = qq{<p class="msg">Diary entry $id added.</p>};
            }
        }
        my $as_of = pv('as_of') // _today();
        $body .= '<h3>Due on or before ' . esc($as_of) . '</h3>'
              . table_of([qw(ID Entity Ref Due Note Owner)], PIMS::Diary::due_entries($dbh, $user, $as_of),
                         [qw(diary_id entity entity_id follow_up_on note username)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="diary">
Entity <select name="entity"><option>CUSTOMER</option><option>POLICY</option><option>CLAIM</option><option>COMPLAINT</option></select>
ID <input name="entity_id" required> Follow up <input name="follow_up_on" value="2026-07-01" required><br>
Note <input name="note" required><button>Add entry</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="diary">
Entry ID <input name="done_id" required><button>Mark done</button></form>
HTML
    }
    elsif ($action eq 'worksheet') {
        my $ws = (defined pv('property_id') && pv('property_id') ne '')
               ? PIMS::Worksheet::for_property($dbh, $user, pv('property_id'), pv('sum_insured'), pv('year') || undef)
               : undef;
        if ($ws) {
            $body = table_of([qw(Step Amount)], $ws->{steps}, [qw(step value)])
                  . '<p>Premium <b>' . esc($ws->{premium}) . '</b> (property age ' . esc($ws->{age}) . ' years)</p>';
        }
        $body .= <<'HTML';
<form method="get" action="pims.cgi"><input type="hidden" name="action" value="worksheet">
Property ID <input name="property_id" required> Sum insured <input name="sum_insured" required>
Year <input name="year" value="2026"><button>Show worksheet</button></form>
HTML
    }
    elsif ($action eq 'duplicates') {
        my $pairs = PIMS::Matching::candidate_pairs($dbh, $user, 100);
        $body = table_of([qw(Customer_A Customer_B Reason)], $pairs, [qw(a b reason)])
              . '<p>Review pairs with the customer screens. Nothing is merged automatically.</p>';
    }
    elsif ($action eq 'audit_csv') {
        PIMS::Security::authorize($user, 'audit.read');
        my $csv = PIMS::AuditExport::export_csv($dbh, $user, entity => pv('entity') // '', outcome => pv('outcome') // '',
                                                limit => pv('limit') // 1000);
        print header(-type => 'text/csv', -charset => 'UTF-8', -attachment => 'audit.csv');
        print $csv;
        $dbh->disconnect;
        exit;
    }
    elsif ($action eq 'approvals') {
        if (request_method() eq 'POST') {
            if (pv('decide_id')) {
                my $o = PIMS::ApprovalQueue::decide($dbh, $user, pv('decide_id'), pv('outcome'), pv('note'), $cfg);
                $body = '<p class="msg">Request ' . esc($o) . '.</p>';
            } else {
                my $id = PIMS::ApprovalQueue::request($dbh, $user, pv('claim_id'), pv('amount'), pv('reason'), $cfg);
                $body = qq{<p class="msg">Payment request $id raised for approval.</p>};
            }
        }
        if ($user->{role} eq 'ADMIN') {
            $body .= table_of([qw(Request Claim Amount Reason Requested_by Requested_at)],
                              [ map { +{ %$_, amount_cents => PIMS::Money::format_cents($_->{amount_cents}) } }
                                @{ PIMS::ApprovalQueue::pending($dbh, $user) } ],
                              [qw(request_id claim_no amount_cents reason username requested_at)]);
        }
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="approvals">
Claim ID <input name="claim_id" required> Amount <input name="amount" required> Reason <input name="reason" required><button>Request payment</button></form>
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="approvals">
Request ID <input name="decide_id" required> Outcome <select name="outcome"><option>APPROVED</option><option>REJECTED</option></select>
Note <input name="note" required><button>Decide</button></form>
HTML
    }
    elsif ($action eq 'renewals') {
        if (request_method() eq 'POST') {
            my $n = PIMS::Renewals::price_due($dbh, $user, pv('today'), pv('days') // 60);
            $body = qq{<p class="msg">$n policies priced.</p>};
        }
        my $on = pv('on') // _today();
        $body .= table_of([qw(Policy Premium Risk Priced)], PIMS::Renewals::quotes_for($dbh, $user, $on),
                          [qw(policy_no premium_cents risk_band priced_on)]);
        $body .= <<'HTML';
<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="renewals">
Pricing date <input name="today" value="2026-06-20" required> Days ahead <input name="days" value="60"><button>Price renewals</button></form>
HTML
    }
    elsif ($action eq 'bordereau') {
        PIMS::Security::authorize($user, 'report.read');
        if (pv('csv')) {
            print header(-type => 'text/csv', -charset => 'UTF-8', -attachment => 'bordereau.csv');
            print PIMS::Bordereau::bordereau_csv($dbh, $user, pv('treaty') // '');
            $dbh->disconnect;
            exit;
        }
        $body = '<table><tr><th>Reinsurer</th><th>Ceded</th></tr>'
              . join('', map { '<tr><td>' . esc($_->{reinsurer}) . '</td><td>'
                              . esc(PIMS::Money::format_cents($_->{ceded_cents})) . '</td></tr>' }
                     @{ PIMS::Bordereau::totals_by_reinsurer($dbh, $user) })
              . '</table>';
        $body .= '<p><a href="pims.cgi?action=bordereau&csv=1">Download the full bordereau (CSV)</a></p>';
    }
    elsif ($action eq 'ageing') {
        my $rows = PIMS::Bordereau::claims_ageing($dbh, $user, pv('as_of') // _today());
        my @shown = map { +{ %$_, outstanding_cents => PIMS::Money::format_cents($_->{outstanding_cents}) } } @$rows;
        $body = table_of([qw(Age Claims Outstanding)], \@shown, [qw(label count outstanding_cents)]);
    }
    elsif ($action eq 'integrity') {
        PIMS::Security::authorize($user, 'audit.read');
        my $r = PIMS::Integrity::run_all($dbh, $user);
        $body = $r->{ok} ? '<p class="msg">All ' . $r->{checks} . ' checks passed.</p>'
                         : '<p class="err">Problems found.</p>';
        $body .= table_of([qw(Check Count Sample_ids)],
            [ map { +{ check => $_->{check}, count => $_->{count}, sample => join(', ', @{ $_->{sample_ids} }) } } @{ $r->{problems} } ],
            [qw(check count sample)]);
    }
    elsif ($action eq 'ledger') {
        PIMS::Security::authorize($user, 'report.read');
        my $as_of = pv('as_of') // _today();
        my $tb = PIMS::Ledger::trial_balance($dbh, $user, $as_of);
        my @rows = map { +{ %$_, debit => PIMS::Money::format_cents($_->{debit}),
                            credit => PIMS::Money::format_cents($_->{credit}),
                            net => PIMS::Money::format_cents($_->{net}) } } @{ $tb->{rows} };
        $body = '<p class="' . ($tb->{balanced} ? 'msg">Trial balance agrees.' : 'err">Trial balance does NOT agree.') . '</p>';
        $body .= table_of([qw(Account Debit Credit Net)], \@rows, [qw(account debit credit net)]);
        $body .= qq{<form method="get"><input type="hidden" name="action" value="ledger">As of <input name="as_of" value="} . esc($as_of) . '" required><button>Show</button></form>';
        my $journals = PIMS::Ledger::journals_between($dbh, $user, '2000-01-01', $as_of);
        my @jr = map { +{ %$_, total => PIMS::Money::format_cents($_->{total_cents}) } } @$journals;
        $body .= '<h3>Journals</h3>' . table_of([qw(Ref Date Description Total)], \@jr, [qw(journal_ref posted_on description total)]);
    }
    elsif ($action eq 'import') {
        PIMS::Security::authorize($user, 'customer.write');
        if (request_method() eq 'POST' && pv('import_text')) {
            my $r = PIMS::Import::run($dbh, $user, pv('import_text'), confirm => pv('confirm') ? 1 : 0);
            $body = '<p class="' . ($r->{confirmed} ? 'msg">Created ' . $r->{created} : 'msg">Dry run: ' . $r->{rejected} . ' row(s) rejected of ' . scalar(@{ $r->{rows} })) . '.</p>';
            $body .= table_of([qw(Line Status Message)], $r->{rows}, [qw(line status message)]);
        }
        $body .= '<h3>Import customers from CSV</h3><p>Header: last_name,first_name,email,phone. Run a dry run first; a confirmed run creates only the rows that pass.</p>'
               . '<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="import">'
               . '<textarea name="import_text" rows="8" cols="70" required></textarea><br>'
               . '<label><input type="checkbox" name="confirm" value="1"> Confirm (create the valid rows)</label> <button>Run</button></form>';
    }
    elsif ($action eq 'consent') {
        PIMS::Security::authorize($user, 'report.read');
        if (request_method() eq 'POST' && pv('consent_customer')) {
            PIMS::Consent::record($dbh, $user, pv('consent_customer'), pv('consent_channel'), pv('consent_granted'), pv('consent_on') // _today());
            $body = '<p class="msg">Consent recorded.</p>';
        }
        if (pv('customer_id')) {
            my $st = PIMS::Consent::status($dbh, $user, pv('customer_id'));
            $body .= table_of([qw(Channel Granted)], [ map { +{ channel => $_, granted => $st->{$_} ? 'Yes' : 'No' } } @PIMS::Consent::CHANNELS ],
                              [qw(channel granted)]);
            $body .= table_of([qw(Id Channel Granted Recorded)], PIMS::Consent::history($dbh, $user, pv('customer_id')),
                              [qw(consent_id channel granted recorded_on)]);
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="consent">Customer ID <input name="customer_id" required><button>Show</button></form>';
        if (PIMS::Security::role_allows($user->{role}, 'customer.write')) {
            $body .= '<h3>Record consent</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="consent">'
                   . 'Customer ID <input name="consent_customer" required> Channel <select name="consent_channel"><option>EMAIL</option><option>POST</option><option>PHONE</option></select>'
                   . ' Granted <select name="consent_granted"><option value="1">Yes</option><option value="0">No</option></select> Date <input name="consent_on" value="' . esc(_today()) . '"><button>Record</button></form>';
        }
    }
    elsif ($action eq 'invitations') {
        PIMS::Security::authorize($user, 'report.read');
        if (request_method() eq 'POST' && pv('inv_policy')) {
            my $r = PIMS::Invitation::send($dbh, $user, pv('inv_policy'), pv('inv_sent') // _today(), $cfg->get('holidays') // '');
            $body = '<p class="msg">Invitation sent; respond by ' . esc($r->{respond_by}) . '.</p>';
        }
        if (pv('respond_id')) {
            PIMS::Invitation::respond($dbh, $user, pv('respond_id'), pv('respond_as'), pv('respond_on') // _today());
            $body .= '<p class="msg">Response recorded.</p>';
        }
        if (pv('lapse') && PIMS::Security::role_allows($user->{role}, 'admin.write')) {
            my $n = PIMS::Invitation::lapse_overdue($dbh, $user, pv('lapse_as') // _today());
            $body .= '<p class="msg">Lapsed ' . esc($n) . ' invitation(s).</p>';
        }
        if (pv('policy_id')) {
            $body .= table_of([qw(Id Sent Respond_by Response)], PIMS::Invitation::for_policy($dbh, $user, pv('policy_id')),
                              [qw(invitation_id sent_on respond_by response)]);
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="invitations">Policy ID <input name="policy_id" required><button>Show</button></form>';
        if (PIMS::Security::role_allows($user->{role}, 'policy.write')) {
            $body .= '<h3>Send an invitation</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="invitations">'
                   . 'Policy ID <input name="inv_policy" required> Sent on <input name="inv_sent" value="' . esc(_today()) . '"><button>Send</button></form>';
        }
    }
    elsif ($action eq 'checklist') {
        PIMS::Security::authorize($user, 'report.read');
        if (request_method() eq 'POST' && pv('open_policy')) {
            PIMS::Checklist::open_for($dbh, $user, pv('open_policy'));
            $body = '<p class="msg">Checklist opened.</p>';
        }
        if (request_method() eq 'POST' && pv('mark_policy')) {
            PIMS::Checklist::mark($dbh, $user, pv('mark_policy'), pv('mark_item'), pv('mark_done'));
            $body = '<p class="msg">Checklist updated.</p>';
        }
        if (pv('policy_id')) {
            my $p = PIMS::Checklist::progress($dbh, $user, pv('policy_id'));
            $body .= '<p>' . esc($p->{done}) . ' of ' . esc($p->{total}) . ' items done.</p>'
                   . '<p>Outstanding: ' . esc(join(', ', @{ $p->{missing} }) || 'none') . '</p>';
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="checklist">Policy ID <input name="policy_id" required><button>Show</button></form>';
        if (PIMS::Security::role_allows($user->{role}, 'policy.write')) {
            $body .= '<h3>Open a checklist</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="checklist">'
                   . 'Policy ID <input name="open_policy" required><button>Open</button></form>';
            $body .= '<h3>Mark an item</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="checklist">'
                   . 'Policy ID <input name="mark_policy" required> Item <select name="mark_item">'
                   . join('', map { "<option>$_</option>" } @PIMS::Checklist::ITEMS)
                   . '</select> Done <select name="mark_done"><option value="1">Yes</option><option value="0">No</option></select><button>Save</button></form>';
        }
    }
    elsif ($action eq 'adjuster') {
        PIMS::Security::authorize($user, 'claim.write');
        if (pv('loss')) {
            my $r = PIMS::Adjuster::adjust(PIMS::Money::parse_cents(pv('loss')), PIMS::Money::parse_cents(pv('sum')),
                                           PIMS::Money::parse_cents(pv('replacement')), PIMS::Money::parse_cents(pv('deductible')));
            my @rows = map { +{ step => $_->[0], amount => PIMS::Money::format_cents($_->[1]) } }
                ([ 'Assessed loss', $r->{loss_cents} ], [ 'After average clause', $r->{after_average_cents} ],
                 [ 'Capped at sum insured', $r->{capped_cents} ], [ 'Deductible taken', $r->{deductible_taken_cents} ],
                 [ 'Payable', $r->{payable_cents} ]);
            $body = '<p class="' . ($r->{average_applied} ? 'err">Average clause applied (underinsured).' : 'msg">Fully insured.') . '</p>'
                  . table_of([qw(Step Amount)], \@rows, [qw(step amount)]);
        }
        $body .= '<h3>Loss adjustment</h3><form method="get"><input type="hidden" name="action" value="adjuster">'
               . 'Assessed loss <input name="loss" required> Sum insured <input name="sum" required> Replacement value <input name="replacement" required>'
               . ' Deductible <input name="deductible" value="500.00" required><button>Adjust</button></form>';
    }
    elsif ($action eq 'calendar') {
        my $on = pv('on') // _today();
        my $hol = $cfg->get('holidays') // '';
        my $next = PIMS::Calendar::next_working_day($on, $hol);
        my $plus = PIMS::Calendar::add_working_days($on, pv('days') // 5, $hol);
        $body = '<table><tr><th>Date</th><td>' . esc($on) . '</td></tr><tr><th>Next working day</th><td>' . esc($next)
              . '</td></tr><tr><th>Working days later</th><td>' . esc($plus) . '</td></tr></table>'
              . '<form method="get"><input type="hidden" name="action" value="calendar">On <input name="on" value="' . esc($on)
              . '"> Working days <input name="days" value="' . esc(pv('days') // 5) . '"><button>Calculate</button></form>';
    }
    elsif ($action eq 'survey') {
        PIMS::Security::authorize($user, 'report.read');
        if (request_method() eq 'POST' && pv('book_property')) {
            my $id = PIMS::Survey::book($dbh, $user, pv('book_property'), pv('survey_on'), pv('surveyor'), $cfg->get('holidays') // '');
            $body = '<p class="msg">Survey booked (id ' . esc($id) . ').</p>';
        }
        if (pv('day')) {
            my $rows = PIMS::Survey::day_sheet($dbh, $user, pv('day'));
            $body .= table_of([qw(Surveyor Address Postcode)], $rows, [qw(surveyor address postcode)]);
        }
        if (PIMS::Security::role_allows($user->{role}, 'policy.write')) {
            $body .= '<h3>Book a survey</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="survey">'
                   . 'Property ID <input name="book_property" required> Date <input name="survey_on" required> Surveyor <input name="surveyor" required><button>Book</button></form>';
        }
        $body .= '<h3>Day sheet</h3><form method="get"><input type="hidden" name="action" value="survey">Day <input name="day" value="' . esc(_today()) . '"><button>Show</button></form>';
    }
    elsif ($action eq 'shortrate') {
        if (pv('premium')) {
            my $r = PIMS::ShortRate::refund(PIMS::Money::parse_cents(pv('premium')), pv('start'), pv('end'), pv('cancel'));
            $body = '<table><tr><th>Elapsed</th><td>' . esc(sprintf('%.2f%%', $r->{elapsed_bp} / 100))
                  . '</td></tr><tr><th>Retained</th><td>' . esc(PIMS::Money::format_cents($r->{retained_cents}))
                  . '</td></tr><tr><th>Refund</th><td><b>' . esc(PIMS::Money::format_cents($r->{refund_cents})) . '</b></td></tr></table>';
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="shortrate">Premium <input name="premium" required>'
               . ' Start <input name="start" required> End <input name="end" required> Cancel on <input name="cancel" required><button>Calculate</button></form>';
    }
    elsif ($action eq 'sla') {
        my $as_of = pv('as_of') // _today();
        my $s = PIMS::ClaimSLA::summary($dbh, $user, $as_of);
        $body = '<table><tr><th>Open or breached claims</th><td>' . esc($s->{total})
              . '</td></tr><tr><th>First-response breaches</th><td>' . esc($s->{response_breaches})
              . '</td></tr><tr><th>Settlement breaches</th><td>' . esc($s->{settle_breaches})
              . '</td></tr><tr><th>Oldest breach</th><td>' . esc($s->{worst_claim} // 'none')
              . '</td></tr></table>';
        my $rows = PIMS::ClaimSLA::breaches($dbh, $user, $as_of);
        $body .= table_of([qw(Claim Loss Age Response_over Settle_over)], $rows,
                          [qw(claim_no loss_date age_days days_over_response days_over_settle)]);
        $body .= qq{<form method="get"><input type="hidden" name="action" value="sla">As of <input name="as_of" value="} . esc($as_of) . '"><button>Check</button></form>';
    }
    elsif ($action eq 'segments') {
        my $rows = PIMS::Segments::summary($dbh, $user);
        my @shown = map { +{ %$_, premium => PIMS::Money::format_cents($_->{premium_cents}) } } @$rows;
        $body = table_of([qw(Segment Customers Bound_premium)], \@shown, [qw(segment customers premium)]);
    }
    elsif ($action eq 'wording') {
        PIMS::Security::authorize($user, 'report.read');
        my $product = pv('product') // 'HOME_BUILDINGS';
        my $on = pv('on') // _today();
        my $w = PIMS::Wording::in_force($dbh, $user, $product, $on);
        $body = $w ? '<p class="msg">In force on ' . esc($on) . ': version ' . esc($w->{version}) . ' — ' . esc($w->{title}) . '</p>'
                   : '<p class="err">No wording in force on ' . esc($on) . '.</p>';
        $body .= table_of([qw(Version Effective Title)], PIMS::Wording::history($dbh, $user, $product),
                          [qw(version effective_on title)]);
        $body .= qq{<form method="get"><input type="hidden" name="action" value="wording">Product <input name="product" value="} . esc($product)
               . '"> On <input name="on" value="' . esc($on) . '"><button>Look up</button></form>';
    }
    elsif ($action eq 'noclaims') {
        if (pv('policy_id')) {
            my $s = PIMS::NoClaims::for_policy($dbh, $user, pv('policy_id'), pv('as_of') // _today());
            $body = '<table><tr><th>Base premium</th><td>' . esc(PIMS::Money::format_cents($s->{base_cents}))
                  . '</td></tr><tr><th>Claim-free years</th><td>' . esc($s->{years})
                  . '</td></tr><tr><th>Discount</th><td>' . esc(PIMS::Money::format_cents($s->{discount_cents}))
                  . '</td></tr><tr><th>Premium after discount</th><td><b>' . esc(PIMS::Money::format_cents($s->{premium_cents}))
                  . '</b></td></tr></table>';
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="noclaims">Policy ID <input name="policy_id" required>'
               . ' As of <input name="as_of" value="' . esc(_today()) . '"><button>Calculate</button></form>';
    }
    elsif ($action eq 'privacy') {
        PIMS::Security::authorize($user, 'customer.write');
        if (pv('export_id')) {
            my $x = PIMS::Privacy::export($dbh, $user, pv('export_id'));
            $body = '<pre>' . esc(join("\n", 'Customer: ' . join(' ', @{$x->{customer}}{qw(first_name last_name)}),
                    'Email: ' . ($x->{customer}{email} // ''), 'Properties: ' . scalar @{$x->{properties}},
                    'Policies: ' . scalar @{$x->{policies}}, 'Documents: ' . scalar @{$x->{documents}})) . '</pre>';
        }
        if (pv('anon_id') && PIMS::Security::role_allows($user->{role}, 'admin.write')) {
            my $r = PIMS::Privacy::anonymise($dbh, $user, pv('anon_id'), pv('reason'));
            $body .= '<p class="msg">Customer anonymised; documents removed: ' . esc($r->{documents_removed}) . '.</p>';
        }
        $body .= '<h3>Subject access export</h3><form method="get"><input type="hidden" name="action" value="privacy">Customer ID <input name="export_id" required><button>Export</button></form>';
        if (PIMS::Security::role_allows($user->{role}, 'admin.write')) {
            $body .= '<h3>Anonymise a customer</h3><form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER"><input type="hidden" name="action" value="privacy">'
                   . 'Customer ID <input name="anon_id" required> Reason <input name="reason" required><button>Anonymise</button></form>';
        }
    }
    elsif ($action eq 'schedule') {
        if (pv('policy_id')) {
            $body = '<pre>' . esc(PIMS::Schedule::build($dbh, $user, pv('policy_id'))) . '</pre>';
            my $v = PIMS::Schedule::verify($dbh, $user, pv('policy_id'));
            $body .= '<p class="' . ($v->{ok} ? 'msg">Schedule matches the stored figures.' : 'err">Schedule does not match.') . '</p>';
        }
        $body .= '<form method="get"><input type="hidden" name="action" value="schedule">Policy ID <input name="policy_id" required><button>Show schedule</button></form>';
    }
    elsif ($action eq 'accumulation') {
        my $limit = $cfg->get('cat_area_limit_cents');
        my $rows = PIMS::Accumulation::by_area($dbh, $user, $limit);
        my @shown = map { +{ %$_, total => PIMS::Money::format_cents($_->{sum_insured_cents}),
                             limit => PIMS::Money::format_cents($_->{limit_cents}),
                             flag => $_->{over_limit} ? 'OVER LIMIT' : 'ok' } } @$rows;
        $body = table_of([qw(Area Policies Sum_insured Limit Status)], \@shown,
                         [qw(area policies total limit flag)]);
        if (PIMS::Security::role_allows($user->{role}, 'policy.write') && pv('check_postcode')) {
            my $h = PIMS::Accumulation::headroom($dbh, $user, pv('check_postcode'),
                                                 PIMS::Money::parse_cents(pv('check_sum')), $limit);
            $body .= '<p class="' . ($h->{allowed} ? 'msg">Within limit' : 'err">Over limit') . ' for area '
                   . esc($h->{area}) . ': current ' . esc(PIMS::Money::format_cents($h->{current_cents}))
                   . ', after ' . esc(PIMS::Money::format_cents($h->{after_cents})) . '</p>';
        }
        if (PIMS::Security::role_allows($user->{role}, 'policy.write')) {
            $body .= '<h3>Check headroom before binding</h3><form method="get"><input type="hidden" name="action" value="accumulation">'
                   . 'Postcode <input name="check_postcode" required> Sum insured <input name="check_sum" required><button>Check</button></form>';
        }
    }
    elsif ($action eq 'producers') {
        PIMS::Security::authorize($user, 'report.read');
        if (pv('add_code')) {
            PIMS::Producers::add_producer($dbh, $user, pv('add_code'), pv('add_name'), pv('add_bp'));
            $body = '<p class="msg">Producer added.</p>';
        }
        elsif (pv('assign_policy')) {
            PIMS::Producers::assign($dbh, $user, pv('assign_policy'), pv('assign_producer'));
            $body = '<p class="msg">Producer assigned.</p>';
        }
        elsif (pv('post_policy')) {
            my $c = PIMS::Producers::post_commission($dbh, $user, pv('post_policy'), pv('post_date') // _today());
            $body = '<p class="msg">Commission posted: ' . esc(PIMS::Money::format_cents($c)) . '</p>';
        }
        my $rows = PIMS::Producers::list_producers($dbh, $user);
        my @shown = map { +{ %$_, active_label => $_->{active} ? 'Yes' : 'No',
                             rate => sprintf('%.2f%%', $_->{commission_bp} / 100) } } @$rows;
        $body .= table_of([qw(Code Agency Rate Active Policies)], \@shown,
                          [qw(producer_code agency_name rate active_label policies)]);
        if (PIMS::Security::role_allows($user->{role}, 'admin.write')) {
            $body .= '<h3>Add producer</h3><form method="post" action="pims.cgi">'
                   . '<input type="hidden" name="action" value="producers"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">'
                   . 'Code <input name="add_code" required> Agency <input name="add_name" required> Basis points <input name="add_bp" value="1000" required>'
                   . '<button>Add</button></form>';
        }
        if (PIMS::Security::role_allows($user->{role}, 'policy.write')) {
            $body .= '<h3>Assign a producer to a bound policy</h3><form method="post" action="pims.cgi">'
                   . '<input type="hidden" name="action" value="producers"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">'
                   . 'Policy ID <input name="assign_policy" required> Producer ID <input name="assign_producer" required><button>Assign</button></form>';
        }
        if (PIMS::Security::role_allows($user->{role}, 'billing.write')) {
            $body .= '<h3>Post commission</h3><form method="post" action="pims.cgi">'
                   . '<input type="hidden" name="action" value="producers"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">'
                   . 'Policy ID <input name="post_policy" required> Date <input name="post_date" value="' . esc(_today()) . '" required><button>Post</button></form>';
        }
    }
    elsif ($action eq 'config') {
        my $v = PIMS::Glossary::config_view($cfg, $user);
        $body = table_of([qw(Setting Value)], [ map { +{ k => $_, v => $v->{$_} } } sort keys %$v ], [qw(k v)]);
    }
    elsif ($action eq 'customer_edit') {
        PIMS::Customer::update_customer($dbh, $user, pv('id'), last_name => pv('last_name'),
            first_name => pv('first_name'), email => pv('email'), phone => pv('phone'));
        $body = '<p class="msg">Customer saved.</p>';
        my $c = PIMS::Customer::get_customer($dbh, $user, pv('id'));
        $body .= '<p>' . esc("$c->{last_name}, $c->{first_name}") . '</p>';
    }
    elsif ($action eq 'customer') {
        my $c = PIMS::Customer::get_customer($dbh, $user, pv('id') // '');
        die "Customer not found\n" unless $c;
        $body = '<p>' . esc("$c->{last_name}, $c->{first_name}") . ' &middot; ' . esc($c->{email} // '') . '</p>';
        $body .= '<h3>Properties and risk</h3>';
        my @props = map {
                my $risk = PIMS::Customer::property_risk($dbh, $user, $_->{property_id});
                +{ %$_, band => $risk->{band}, score => $risk->{score} } } @{ $c->{properties} };
        $body .= table_of([qw(ID Address Postcode Construction Year Score Band)], \@props,
                          [qw(property_id address postcode construction year_built score band)]);
        $body .= '<h3>Policies</h3>' . table_of([qw(Policy Status Premium)],
            [ map { +{ %$_, premium_cents => PIMS::Money::format_cents($_->{premium_cents}) } } @{ $c->{policies} } ],
            [qw(policy_no status premium_cents)]);
        $body .= '<h3>Letters</h3>' . table_of([qw(Letter Template Created)],
            PIMS::Correspondence::letters_for($dbh, $user, $c->{customer_id}), [qw(letter_id template_code created_at)]);
        $body .= '<h3>Edit customer</h3>'
              . qq{<form method="post" action="pims.cgi"><input type="hidden" name="csrf" value="CSRF_PLACEHOLDER">}
              . qq{<input type="hidden" name="action" value="customer_edit"><input type="hidden" name="id" value="$c->{customer_id}">}
              . 'Surname <input name="last_name" value="' . esc($c->{last_name}) . '" required> '
              . 'Forename <input name="first_name" value="' . esc($c->{first_name}) . '" required><br>'
              . 'Email <input name="email" value="' . esc($c->{email} // '') . '"> '
              . 'Phone <input name="phone" value="' . esc($c->{phone} // '') . '"><br><button>Save changes</button></form>';
        $body .= '<h3>Documents</h3>' . table_of([qw(Document Entity Added)],
            PIMS::Docs::documents_for($dbh, $user, 'CUSTOMER', $c->{customer_id}), [qw(document_id title uploaded_at)]);
    }
    elsif ($action eq 'audit') {
        PIMS::Security::authorize($user, 'audit.read');
        my $rows = PIMS::Audit::search($dbh, $cfg->get('search_limit'));
        $body = table_of([qw(When User Action Entity Entity_ID Outcome)], $rows,
                         [qw(logged_at username action entity entity_id outcome)]);
    }
    else {
        die "Unknown action\n";
    }
    1;
};
if (!$ok) {
    my $err = $@ || 'Error';
    $err =~ s/\s+$//;
    $body = qq{<p class="err">} . esc($err) . '</p>';
}

# Sign-in flow printed its header already; all other responses print here.
print page(ucfirst($action), $body);
$dbh->disconnect;

sub _today {
    my @t = localtime;
    return sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
}
