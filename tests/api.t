#!/usr/bin/perl
# Problems, drafts, submissions, the leaderboard, the archive and accounts, driven through
# Golf::handle with a pinned clock. Google login is faked by stubbing Golf::post_form.
use strict;
use warnings;
use utf8;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(encode_base64);
use Test::More;
use Time::Local qw(timegm);

binmode(Test::More->builder->$_, ':encoding(UTF-8)') for qw(output failure_output todo_output);
require "$FindBin::Bin/../api/golf.pl";

my $json = JSON::PP->new->utf8->canonical->allow_nonref;
my $dir = tempdir(CLEANUP => 1);
mkdir "$dir/problems";

sub utc { my ($y, $m, $d, $h, $mi) = @_; return timegm(0, $mi || 0, $h, $d, $m - 1, $y) }
# Epoch Monday is 2026-12-07 (Toronto): week 0 = Dec 7-11, week 1 = Dec 14-18, week 2 = Dec 21-25.
my %CLOCK = (
  before_epoch => utc(2026, 12, 6, 12),
  week0_open => utc(2026, 12, 8, 15),
  week1_open => utc(2026, 12, 15, 15),
  week1_revealed => utc(2026, 12, 18, 21, 1),   # Fri 16:01 EST
  week2_open => utc(2026, 12, 22, 15),
);

my $cfg = do {
  open(my $fh, '<', "$FindBin::Bin/../config.example.json") or die $!;
  local $/;
  my $c = $json->decode(<$fh>);
  +{ %$c, data_dir => "$dir/data", problems_dir => "$dir/problems", test_mode => 1, now_override => $CLOCK{week1_open} };
};
sub at { $cfg->{now_override} = ref $_[0] ? $CLOCK{ ${ $_[0] } } : $_[0] }

sub write_problem {
  my ($week, $title) = @_;
  my $d = sprintf('%s/%03d', "$dir/problems", $week);
  mkdir $d;
  open(my $md, '>:utf8', "$d/problem.md") or die $!;
  print $md "---\ntitle: $title\ntags: [strings, test]\n---\n\nStatement for **$title**.\n";
  close $md;
  open(my $cs, '>:utf8', "$d/cases.json") or die $!;
  print $cs $json->encode({ cases => [ { input => ['a'], output => 'a' }, { input => ['b'], output => 'b' } ] });
  close $cs;
}
write_problem(0, 'Week Zero');
write_problem(1, 'Week One');

# --- fake Google ---------------------------------------------------------------------
my ($stub_status, $stub_content);
{
  no warnings qw(redefine once);
  *Golf::post_form = sub { return ($stub_status, $stub_content) };
}
sub b64url { my $s = encode_base64($_[0], ''); $s =~ tr{+/}{-_}; $s =~ s/=+$//; return $s }
sub login_as {
  my ($sub, $email, $name) = @_;
  my $claims = { iss => 'https://accounts.google.com', aud => $cfg->{client_id}, exp => $cfg->{now_override} + 3600,
    sub => $sub, email => $email, email_verified => JSON::PP::true, hd => 'usebutter.com', name => $name };
  ($stub_status, $stub_content) = (200, $json->encode({ id_token => b64url('{}') . '.' . b64url($json->encode($claims)) . '.sig' }));
  my $login = Golf::handle($cfg, { method => 'GET', path => '/login', query => {}, cookies => {} });
  my ($state) = grep { /^Set-Cookie: golf_state=/ } @{ $login->{headers} };
  $state =~ /golf_state=([^;]+)/;
  my $resp = Golf::handle($cfg, { method => 'GET', path => '/callback', query => { state => $1, code => 'c' }, cookies => { golf_state => $1 } });
  my ($cookie) = grep { /^Set-Cookie: golf_session=/ } @{ $resp->{headers} };
  die "login failed for $email: $resp->{body}" unless $cookie;
  $cookie =~ /golf_session=([0-9a-f]+)/;
  return $1;
}

# --- request helpers ---------------------------------------------------------------------
sub request {
  my ($method, $path, %o) = @_;
  return Golf::handle($cfg, {
    method => $method, path => $path, query => $o{query} || {}, cookies => $o{as} ? { golf_session => $o{as} } : {},
    content_type => exists $o{type} ? $o{type} : (defined $o{json} ? 'application/json' : undef),
    body => defined $o{json} ? $json->encode($o{json}) : $o{raw},
  });
}
sub get { my ($path, $query, $as) = @_; return request('GET', $path, query => $query, as => $as) }
sub post { my ($path, $data, $as) = @_; return request('POST', $path, json => $data, as => $as) }
sub body { return $json->decode($_[0]{body}) }
sub names { return [ map { $_->{name} } @{ body($_[0])->{entries} } ] }
sub header { my ($r, $n) = @_; return (grep { /^\Q$n\E: /i } @{ $r->{headers} })[0] }

my $ada = login_as('u-ada', 'ada@usebutter.com', 'Ada Lovelace');
my $grace = login_as('u-grace', 'grace@usebutter.com', 'Grace Hopper');
my $linus = login_as('u-linus', 'linus@usebutter.com', 'Linus T');

# --- current -----------------------------------------------------------------------------
{
  my $c = body(get('/current'));
  is_deeply([@$c{qw(week title state max_code_bytes)}], [1, 'Week One', 'open', 2048], 'current: this week, open');
  is_deeply($c->{tags}, ['strings', 'test'], 'current: tags from the frontmatter');
  is($c->{opens_at}, Golf::week_event_epoch($cfg, 1, 'open'), 'current: opens_at');
  is($c->{closes_at}, Golf::week_event_epoch($cfg, 1, 'reveal'), 'current: closes_at is the reveal time');

  at(\'before_epoch');
  is_deeply(body(get('/current')), { week => undef, title => undef, state => 'none' }, 'current: before week 0 there is nothing');
  at(\'week1_revealed');
  is(body(get('/current'))->{state}, 'revealed', 'current: after the reveal');
  at(\'week2_open');
  is_deeply(body(get('/current')), { week => 2, title => undef, state => 'none' }, 'current: a week with no problem is "none"');
  at(\'week1_open');
}

# --- problem -----------------------------------------------------------------------------
{
  is(get('/problem', { week => 1 })->{status}, 401, 'problem needs a session');
  my $p = body(get('/problem', { week => 1 }, $ada));
  is($p->{title}, 'Week One', 'problem: title');
  like($p->{statement}, qr/\AStatement for \*\*Week One\*\*\./s, 'problem: statement without the frontmatter');
  is(scalar @{ $p->{cases} }, 2, 'problem: cases');
  is_deeply([@$p{qw(week state max_code_bytes)}], [1, 'open', 2048], 'problem: week, state, limit');
  is(body(get('/problem', { week => 0 }, $ada))->{state}, 'revealed', 'problem: past weeks stay readable');
  is(get('/problem', { week => 2 }, $ada)->{status}, 404, 'problem: a week that has not opened is 404');
  is(get('/problem', { week => 99 }, $ada)->{status}, 404, 'problem: a far-future week is 404');
  is(get('/problem', { week => 'x' }, $ada)->{status}, 400, 'problem: a bad week is 400');
  is(get('/problem', {}, $ada)->{status}, 400, 'problem: a missing week is 400');
  is(get('/problem', { week => '../1' }, $ada)->{status}, 400, 'problem: path tricks are 400');
  at(\'week2_open');
  is(get('/problem', { week => 2 }, $ada)->{status}, 404, 'problem: an open week without a problem is 404');
  at(\'week1_open');
}

# --- entry, drafts -----------------------------------------------------------------------
{
  is(get('/entry', { week => 1 })->{status}, 401, 'entry needs a session');
  is_deeply(body(get('/entry', { week => 1 }, $ada)), { week => 1, state => 'open', draft => undef, best => undef }, 'entry: nothing yet');

  is(post('/draft', { week => 1, code => 'not done' })->{status}, 401, 'draft needs a session');
  is(post('/draft', { week => 1, code => 'x=>' }, $ada)->{status}, 200, 'draft: saved');
  my $e = body(get('/entry', { week => 1 }, $ada));
  is($e->{draft}{code}, 'x=>', 'entry: the draft comes back');
  is($e->{draft}{saved_at}, $CLOCK{week1_open}, 'entry: with its time');
  is(body(get('/entry', { week => 1 }, $grace))->{draft}, undef, "entry: one user's draft is not another's");

  post('/draft', { week => 1, code => "  keeps whitespace  \n" }, $ada);
  is(body(get('/entry', { week => 1 }, $ada))->{draft}{code}, "  keeps whitespace  \n", 'draft: stored as typed');
  post('/draft', { week => 1, code => '' }, $ada);
  is(body(get('/entry', { week => 1 }, $ada))->{draft}{code}, '', 'draft: can be emptied');

  is(post('/draft', { week => 1, code => 'a' x 2048 }, $ada)->{status}, 200, 'draft: exactly at the limit');
  is(post('/draft', { week => 1, code => 'a' x 2049 }, $ada)->{status}, 413, 'draft: one byte over');
  is(post('/draft', { week => 1, code => 'é' x 1025 }, $ada)->{status}, 413, 'draft: limit counts UTF-8 bytes, not characters');
  is(post('/draft', { week => 1, code => 'é' x 1024 }, $ada)->{status}, 200, 'draft: 1024 two-byte characters fit');
  is(post('/draft', { week => 1, code => 'a' x 2048 . ' ' x 5000 }, $ada)->{status}, 413, 'draft: raw size counts, including whitespace');
  is(request('POST', '/draft', as => $ada, type => 'application/json', raw => ('x' x (6 * 2048 + 1025)))->{status}, 413, 'draft: huge body refused');
  is(post('/draft', { week => 1, code => ['x'] }, $ada)->{status}, 400, 'draft: code must be a string');
  is(post('/draft', { week => 1 }, $ada)->{status}, 400, 'draft: code is required');
  is(post('/draft', { code => 'x' }, $ada)->{status}, 400, 'draft: week is required');
  is(post('/draft', { week => 0, code => 'x' }, $ada)->{status}, 403, 'draft: a revealed week is closed');
  is(post('/draft', { week => 2, code => 'x' }, $ada)->{status}, 404, 'draft: a future week is 404');
  is(request('POST', '/draft', as => $ada, type => 'application/json', raw => 'not json')->{status}, 400, 'draft: bad JSON');
  is(request('POST', '/draft', as => $ada, type => 'application/json', raw => '["x"]')->{status}, 400, 'draft: JSON must be an object');
  is(request('POST', '/draft', as => $ada, type => 'text/plain', raw => $json->encode({ week => 1, code => 'x' }))->{status}, 400, 'draft: text/plain is refused (CSRF guard)');
  is(request('POST', '/draft', as => $ada, type => 'application/x-www-form-urlencoded', raw => 'week=1&code=x')->{status}, 400, 'draft: form posts are refused (CSRF guard)');
  is(request('POST', '/draft', as => $ada, type => 'application/json; charset=utf-8', raw => $json->encode({ week => 1, code => 'ok' }))->{status}, 200, 'draft: a charset parameter is fine');
  is(get('/draft', { week => 1 }, $ada)->{status}, 405, 'draft is POST only');
  at(\'week2_open');
  is(post('/draft', { week => 2, code => 'x' }, $ada)->{status}, 404, 'draft: an open week without a problem is 404');
  at(\'week1_open');
}

# --- submit: scoring rules (week 0, while it is open) ---------------------------------------
my $bob = login_as('u-bob', 'bob@usebutter.com', 'Bob');
my $mal = login_as('u-mal', 'mal@usebutter.com', 'Mallory');
{
  at(\'week0_open');
  is(post('/submit', { week => 0, code => 's=>1' })->{status}, 401, 'submit needs a session');
  is(post('/submit', { week => 0, code => "  \n\t " }, $bob)->{status}, 400, 'submit: blank code');
  is(post('/submit', { week => 0, code => "\x{FEFF}\x{A0}\x{2028}" }, $bob)->{status}, 400, 'submit: only JS whitespace counts as blank');
  is(post('/submit', { week => 0, code => 'a' x 2049 }, $bob)->{status}, 413, 'submit: over the limit');
  is(post('/submit', { week => 0, code => ['s=>1'] }, $bob)->{status}, 400, 'submit: code must be a string');
  is(post('/submit', { week => 1, code => 's=>1' }, $bob)->{status}, 404, 'submit: week 1 has not opened yet');
  is(get('/submit', { week => 0 }, $bob)->{status}, 405, 'submit is POST only');
  is(body(get('/leaderboard', { week => 0 }))->{total}, 0, 'rejected submissions leave the leaderboard empty');

  my $r = body(post('/submit', { week => 0, code => "  s=>s+'abc'  \n" }, $bob));
  is_deeply([@$r{qw(improved bytes best_bytes rank total)}], [JSON::PP::true, 10, 10, 1, 1], 'scored on the trimmed code');
  my $e = body(get('/entry', { week => 0 }, $bob));
  is($e->{best}{code}, "s=>s+'abc'", 'best is stored trimmed');
  is($e->{draft}{code}, "s=>s+'abc'", 'a submission also becomes the draft');
  is_deeply([@{ $e->{best} }{qw(bytes rank total submitted_at)}], [10, 1, 1, $CLOCK{week0_open}], 'best carries bytes, rank, total and time');

  my $bytes = sub { body(post('/submit', { week => 0, code => $_[1] }, $_[0]))->{bytes} };
  is($bytes->($grace, "\x{FEFF}s=>1\x{FEFF}"), 4, 'a BOM is trimmed, as JS trim() does');
  is($bytes->($linus, "\x{85}s=>1"), 6, 'U+0085 is not JS whitespace, so it counts (2 bytes)');
  is($bytes->($ada, "s=>'é'"), 7, 'multi-byte characters count their UTF-8 bytes');
  is_deeply(names(get('/leaderboard', { week => 0 })), ['Grace Hopper', 'Linus T', 'Ada Lovelace', 'Bob'], 'week 0 is ordered by bytes');

  # Several tabs submitting for one person at once must not lose the shortest.
  my @pids;
  for my $n (30, 25, 20, 15, 9, 12, 40, 11) {
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if (!$pid) { post('/submit', { week => 0, code => 'x' x $n }, $mal); exit 0 }
    push @pids, $pid;
  }
  waitpid($_, 0) for @pids;
  is(body(get('/entry', { week => 0 }, $mal))->{best}{bytes}, 9, 'racing submissions keep the shortest');
  my @raced = map { $_->{bytes} } @{ Golf::read_json(Golf::best_path($cfg, 0, Golf::user_id('u-mal')))->{revisions} };
  is_deeply(\@raced, [sort { $b <=> $a } @raced], 'racing submissions leave revisions that only get shorter');
  is($raced[-1], 9, '...ending at the best');
  ok(Golf::read_json(Golf::best_path($cfg, 0, Golf::user_id('u-mal'))), 'and leave a readable file');
  is(scalar(grep { /\.tmp\./ } Golf::list_dir(Golf::week_dir($cfg, 0))), 0, 'with no temp files left behind');
}

# --- submit and leaderboard: a week of play (week 1) ----------------------------------------------
my $T = $CLOCK{week1_open};
{
  at($T);
  my $r = body(post('/submit', { week => 1, code => "s=>s+'abc'" }, $ada));
  is_deeply([@$r{qw(improved best_bytes rank total)}], [JSON::PP::true, 10, 1, 1], 'ada: first submission');

  at($T + 60);
  $r = body(post('/submit', { week => 1, code => "s=>s+'a'" }, $grace));
  is_deeply([@$r{qw(improved best_bytes rank total)}], [JSON::PP::true, 8, 1, 2], 'grace: 8 bytes takes first place');

  at($T + 120);
  $r = body(post('/submit', { week => 1, code => "s=>s+'b'" }, $linus));
  is_deeply([@$r{qw(improved best_bytes rank total)}], [JSON::PP::true, 8, 2, 3], 'linus: equal bytes, later, ranks below grace');

  at($T + 180);
  $r = body(post('/submit', { week => 1, code => "s=>s+'c'" }, $ada));
  is_deeply([@$r{qw(improved best_bytes rank total)}], [JSON::PP::true, 8, 3, 3], 'ada: improves to 8, but is last of the 8s');

  at($T + 240);
  $r = body(post('/submit', { week => 1, code => "s=>s+'long!!!'" }, $ada));
  is_deeply([@$r{qw(improved bytes best_bytes rank)}], [JSON::PP::false, 14, 8, 3], 'ada: a longer one does not replace her best');
  my $e = body(get('/entry', { week => 1 }, $ada));
  is($e->{best}{code}, "s=>s+'c'", 'her best is untouched');
  ok(!exists $e->{best}{revisions}, 'entry does not carry revisions');
  is($e->{draft}{code}, "s=>s+'long!!!'", 'but her draft is the latest submission');

  at($T + 300);
  $r = body(post('/submit', { week => 1, code => "s=>s+'d'" }, $grace));
  is($r->{improved}, JSON::PP::false, 'grace: equal length, different code, is not an improvement');
  $e = body(get('/entry', { week => 1 }, $grace));
  is_deeply([@{ $e->{best} }{qw(code submitted_at)}], ["s=>s+'a'", $T + 60], 'so her best keeps its code and its earlier time');

  # leaderboard
  my $pub = body(get('/leaderboard', { week => 1 }));
  is_deeply([map { $_->{name} } @{ $pub->{entries} }], ['Grace Hopper', 'Linus T', 'Ada Lovelace'], 'leaderboard order: bytes, then time');
  is_deeply([map { $_->{rank} } @{ $pub->{entries} }], [1, 2, 3], 'ranks');
  is_deeply([map { $_->{bytes} } @{ $pub->{entries} }], [8, 8, 8], 'bytes');
  is_deeply([map { $_->{submitted_at} } @{ $pub->{entries} }], [$T + 60, $T + 120, $T + 180], 'submitted_at');
  is_deeply([@$pub{qw(week state total mine)}], [1, 'open', 3, undef], 'public: week, state, total, no mine');
  ok(!grep({ exists $_->{code} || exists $_->{mine} } @{ $pub->{entries} }), 'public: no code, no mine');
  unlike(get('/leaderboard', { week => 1 })->{body}, qr/u-ada|u-grace|usebutter|[0-9a-f]{40}/, 'public: no emails, account ids or hashes in the response');

  my $mine = body(get('/leaderboard', { week => 1 }, $ada));
  is_deeply([map { exists $_->{code} ? $_->{name} : () } @{ $mine->{entries} }], ['Ada Lovelace'], 'signed in during the week: only your own code');
  is($mine->{entries}[2]{code}, "s=>s+'c'", 'and it is your best');
  ok($mine->{entries}[2]{mine}, 'your row is marked');
  ok(!grep({ exists $_->{revisions} } @{ $pub->{entries} }, @{ $mine->{entries} }), 'no revisions before the reveal');
  is($mine->{mine}{rank}, 3, 'mine is also returned on its own');

  my $limited = body(get('/leaderboard', { week => 1, limit => 2 }, $ada));
  is_deeply([map { $_->{name} } @{ $limited->{entries} }], ['Grace Hopper', 'Linus T'], 'limit=2 keeps the top two');
  is($limited->{total}, 3, '...and still reports the total');
  is($limited->{mine}{rank}, 3, '...and your own row even when it is cut off');
  is(scalar @{ body(get('/leaderboard', { week => 1, limit => 'abc' }))->{entries} }, 3, 'a bad limit falls back to the default');
  is(scalar @{ body(get('/leaderboard', { week => 1, limit => 0 }))->{entries} }, 3, 'limit 0 falls back to the default');
  is(body(get('/leaderboard', {}))->{week}, 1, 'no week means the current week');
  is(get('/leaderboard', { week => 2 })->{status}, 404, 'a future week is 404');
  is(get('/leaderboard', { week => 'x' })->{status}, 400, 'a bad week is 400');
  is_deeply([map { $_->{code} } @{ body(get('/leaderboard', { week => 0 }, $ada))->{entries} }],
    ['s=>1', "\x{85}s=>1", "s=>'é'", 'x' x 9, "s=>s+'abc'"], 'a revealed week shows every code to a signed-in user');
  ok(!grep({ exists $_->{code} } @{ body(get('/leaderboard', { week => 0 }))->{entries} }), '...but never to the public');
  is(get('/leaderboard', { week => 1 }, 'f' x 64)->{status}, 200, 'an unknown session is just treated as public');

  # archive before the reveal: only week 0
  my $arch = body(get('/archive'));
  is_deeply([map { $_->{week} } @{ $arch->{weeks} }], [0], 'archive: only finished weeks');
  is_deeply($arch->{weeks}[0]{winner}, { name => 'Grace Hopper', bytes => 4 }, 'archive: the winner');
  is($arch->{weeks}[0]{title}, 'Week Zero', 'archive: title');
  is($arch->{weeks}[0]{entries}, 5, 'archive: number of entries');
}

# --- the reveal ---------------------------------------------------------------------------------
{
  at(\'week1_revealed');
  my $pub = body(get('/leaderboard', { week => 1 }));
  is($pub->{state}, 'revealed', 'after Friday 16:00 the week is revealed');
  ok(!grep({ exists $_->{code} } @{ $pub->{entries} }), 'the public still never sees code');
  my $in = body(get('/leaderboard', { week => 1 }, $linus));
  is_deeply([map { $_->{code} } @{ $in->{entries} }], ["s=>s+'a'", "s=>s+'b'", "s=>s+'c'"], 'signed-in users see every best solution');
  ok(!grep({ exists $_->{revisions} } @{ $pub->{entries} }), 'the public never sees revisions');
  is_deeply($in->{entries}[2]{revisions}, [
    { code => "s=>s+'abc'", bytes => 10, submitted_at => $T },
    { code => "s=>s+'c'", bytes => 8, submitted_at => $T + 180 },
  ], "signed-in users see ada's improvements in order, without the longer one");
  is_deeply([map { $_->{code} } @{ $in->{entries}[0]{revisions} }], ["s=>s+'a'"], 'an equal-length submission is not a revision');
  is(post('/submit', { week => 1, code => 's=>1' }, $ada)->{status}, 403, 'submissions are closed');
  is(post('/draft', { week => 1, code => 's=>1' }, $ada)->{status}, 403, 'drafts are closed');
  is(body(get('/entry', { week => 1 }, $ada))->{best}{code}, "s=>s+'c'", 'you can still read your own entry');
  is(body(get('/problem', { week => 1 }, $ada))->{state}, 'revealed', 'problem says revealed');
  is_deeply([map { $_->{week} } @{ body(get('/archive'))->{weeks} }], [1, 0], 'archive lists week 1 now, newest first');
  is_deeply(body(get('/archive'))->{weeks}[0]{winner}, { name => 'Grace Hopper', bytes => 8 }, 'with its winner');
  at(\'week1_open');
}

# --- bests saved before revisions were kept ----------------------------------------------------------
{
  my $path = Golf::best_path($cfg, 1, Golf::user_id('u-linus'));
  my $original = Golf::read_json($path);
  my $old = { code => "s=>s+'b'", bytes => 8, submitted_at => $T + 120 };
  my $linus_row = sub { (grep { $_->{name} eq 'Linus T' } @{ body(get('/leaderboard', { week => 1 }, $ada))->{entries} })[0] };
  Golf::write_json_atomic($path, $old);
  at(\'week1_revealed');
  is_deeply($linus_row->()->{revisions}, [$old], 'an old file shows its best as the only revision');
  at($T + 400);
  post('/submit', { week => 1, code => 's=>s+1' }, $linus);
  at(\'week1_revealed');
  is_deeply($linus_row->()->{revisions}, [$old, { code => 's=>s+1', bytes => 6, submitted_at => $T + 400 }], 'and improving on it keeps it as the first revision');
  Golf::write_json_atomic($path, $original);
  at(\'week1_open');
}

# --- accounts: handles ----------------------------------------------------------------------------
{
  is(get('/account')->{status}, 401, 'account needs a session');
  is(post('/account', { handle => 'x' })->{status}, 401, 'setting a handle needs a session');
  my $a = body(get('/account', {}, $ada));
  is_deeply($a, { email => 'ada@usebutter.com', google_name => 'Ada Lovelace', handle => undef, display_name => 'Ada Lovelace' }, 'account: defaults to the Google name');
  my $me = body(get('/me', {}, $ada));
  is_deeply([@$me{qw(display_name handle)}], ['Ada Lovelace', undef], 'me: the same display name');

  my $set = sub { post('/account', { handle => $_[1] }, $_[0]) };
  is($set->($grace, 'Grace H')->{status}, 200, 'set a handle');
  is(body(get('/account', {}, $grace))->{display_name}, 'Grace H', 'account shows it');
  is_deeply(names(get('/leaderboard', { week => 1 })), ['Grace H', 'Linus T', 'Ada Lovelace'], 'the leaderboard shows it');
  is(body(get('/leaderboard', { week => 0 }))->{entries}[0]{name}, 'Grace H', '...for past weeks too');
  is($set->($grace, '  Grace H  ')->{status}, 200, 'trimmed, and setting it again is fine');
  is(body(get('/account', {}, $grace))->{handle}, 'Grace H', '...stored trimmed');

  is($set->($linus, 'grace h')->{status}, 409, 'taken, ignoring case');
  is($set->($linus, 'GRACE H')->{status}, 409, 'taken, ignoring case (upper)');
  is($set->($linus, 'ada lovelace')->{status}, 409, "someone else's Google name is taken too");
  is($set->($ada, 'ADA LOVELACE')->{status}, 200, 'but your own name is fine');
  is($set->($ada, 'École')->{status}, 200, 'unicode handles work');
  is($set->($linus, 'école')->{status}, 409, 'taken, ignoring Unicode case');
  is($set->($linus, 'ÉCOLE')->{status}, 409, 'taken, ignoring Unicode case (upper)');
  is($set->($linus, 'x' x 30)->{status}, 200, '30 characters is allowed');
  is($set->($linus, 'x' x 31)->{status}, 400, '31 is not');
  is($set->($linus, "a\x{07}b")->{status}, 400, 'control characters are rejected');
  is($set->($linus, "a\x{200D}b")->{status}, 400, 'invisible format characters are rejected');
  is($set->($linus, "a\x{2028}b")->{status}, 400, 'line separators are rejected');
  is(post('/account', {}, $linus)->{status}, 400, 'handle is required');
  is(post('/account', { handle => ['x'] }, $linus)->{status}, 400, 'handle must be a string');
  is(request('POST', '/account', as => $linus, type => 'text/plain', raw => '{"handle":"zed"}')->{status}, 400, 'JSON only (CSRF guard)');
  is(body(get('/account', {}, $linus))->{handle}, 'x' x 30, 'failed attempts changed nothing');
  is($set->($linus, '')->{status}, 200, 'an empty handle clears it');
  is(body(get('/account', {}, $linus))->{display_name}, 'Linus T', '...back to the Google name');
  is($set->($linus, "  \x{FEFF} ")->{status}, 200, 'a blank handle clears it too');
  is($set->($grace, '')->{status}, 200, 'grace clears hers');
  is($set->($linus, 'Grace Hopper')->{status}, 409, "and now her Google name is what is taken");
}

# --- accounts: login refreshes, session pruning -----------------------------------------------------
{
  my $ada2 = login_as('u-ada', 'ada.new@usebutter.com', 'Ada L.');
  my $a = body(get('/account', {}, $ada2));
  is_deeply([@$a{qw(email google_name handle display_name)}], ['ada.new@usebutter.com', 'Ada L.', 'École', 'École'], 'login refreshes email and Google name and keeps the handle');
  is(body(get('/account', {}, $ada))->{email}, 'ada.new@usebutter.com', 'an older session of hers sees the same account');
  is(body(get('/entry', { week => 1 }, $ada2))->{best}{code}, "s=>s+'c'", 'and her entries, since they follow the account id, not the email');

  my $stale = '0' x 64;
  Golf::write_json_atomic("$cfg->{data_dir}/sessions/$stale.json", { sub => 'u-gone', email => 'x@usebutter.com', name => 'X', created => 1, expires => $cfg->{now_override} - 1 });
  login_as('u-linus', 'linus@usebutter.com', 'Linus T');
  ok(!-e "$cfg->{data_dir}/sessions/$stale.json", 'logging in prunes expired sessions');
  is(body(get('/me', {}, $ada2))->{email}, 'ada.new@usebutter.com', '...and leaves live ones alone');
}

# --- accounts: delete my data ------------------------------------------------------------------------
{
  # mallory has a week 0 best from the race test; give her a week 1 entry, a draft, and a second session
  post('/submit', { week => 1, code => 'x' x 20 }, $mal);
  post('/draft', { week => 1, code => 'work in progress' }, $mal);
  my $mal2 = login_as('u-mal', 'mal@usebutter.com', 'Mallory');
  my $uid = Golf::user_id('u-mal');
  my @files = map { Golf::week_dir($cfg, $_) . "/$uid" } (0, 1);
  ok(-e "$_.json", "before: $_.json exists") for @files;
  ok(-e Golf::account_path($cfg, $uid), 'before: account exists');
  is(body(get('/leaderboard', { week => 1 }))->{total}, 4, 'before: four people on the week 1 board');

  is(post('/account/delete', {}, $mal)->{status}, 400, 'delete: no confirmation');
  is(post('/account/delete', { confirm_email => '' }, $mal)->{status}, 400, 'delete: empty confirmation');
  is(post('/account/delete', { confirm_email => 'grace@usebutter.com' }, $mal)->{status}, 400, "delete: someone else's email");
  is(post('/account/delete', { confirm_email => ['mal@usebutter.com'] }, $mal)->{status}, 400, 'delete: confirmation must be a string');
  is(post('/account/delete', { confirm_email => 'mal@usebutter.com' })->{status}, 401, 'delete: needs a session');
  is(request('POST', '/account/delete', as => $mal, type => 'text/plain', raw => '{"confirm_email":"mal@usebutter.com"}')->{status}, 400, 'delete: JSON only (CSRF guard)');
  is(get('/account/delete', {}, $mal)->{status}, 405, 'delete: POST only');
  ok(-e "$_.json" && -e Golf::account_path($cfg, $uid), 'after refused attempts everything is still there') for $files[0];
  is(body(get('/leaderboard', { week => 1 }))->{total}, 4, 'and the board is unchanged');

  my $other_files = join ',', map { -e Golf::best_path($cfg, 1, Golf::user_id($_)) ? 1 : 0 } qw(u-ada u-grace u-linus);
  my $resp = post('/account/delete', { confirm_email => '  MAL@usebutter.com ' }, $mal);
  is($resp->{status}, 200, 'delete: right email, any case, trimmed');
  is(body($resp)->{deleted}, JSON::PP::true, 'delete: says so');
  like(header($resp, 'Set-Cookie'), qr/golf_session=; .*Max-Age=0/, 'delete: clears the cookie');
  ok(!-e "$_.json" && !-e "$_.draft.json" && !-e "$_.lock", "after: nothing left at $_") for @files;
  ok(!-e Golf::account_path($cfg, $uid), 'after: the account is gone');
  is(get('/me', {}, $mal)->{body}, 'null', 'after: the first session is gone');
  is(get('/me', {}, $mal2)->{body}, 'null', 'after: so is the second');
  is(body(get('/leaderboard', { week => 1 }))->{total}, 3, 'after: off the leaderboard');
  ok(!grep({ $_ eq 'Mallory' } @{ names(get('/leaderboard', { week => 0 })) }), 'after: and off past weeks');
  is(join(',', map { -e Golf::best_path($cfg, 1, Golf::user_id($_)) ? 1 : 0 } qw(u-ada u-grace u-linus)), $other_files, 'after: other people are untouched');
  is(body(get('/entry', { week => 1 }, $ada))->{best}{bytes}, 8, "after: other people's entries still load");

  my $back = login_as('u-mal', 'mal@usebutter.com', 'Mallory');
  is_deeply(body(get('/entry', { week => 1 }, $back)), { week => 1, state => 'open', draft => undef, best => undef }, 'signing in again starts empty');
  is(body(get('/account', {}, $back))->{handle}, undef, '...with no handle');
}

# --- orphaned entries ----------------------------------------------------------------------------------
{
  my $ghost = Golf::user_id('u-ghost');
  Golf::write_json_atomic(Golf::best_path($cfg, 0, $ghost), { code => 's', bytes => 1, submitted_at => $CLOCK{week0_open} });
  my $board = body(get('/leaderboard', { week => 0 }));
  is($board->{total}, 4, 'an entry whose account is gone (a half-finished delete) is not listed');
  is($board->{entries}[0]{name}, 'Grace Hopper', '...and cannot take first place with a lower score');
  is(body(get('/archive'))->{weeks}[0]{entries}, 4, '...or be counted in the archive');
  is(body(get('/archive'))->{weeks}[0]{winner}{bytes}, 4, '...or win it');
}

# --- the CGI as a process: a real POST body on STDIN ---------------------------------------------------
{
  at(\'week1_open');
  open(my $cf, '>', "$dir/config.json") or die $!;
  print $cf $json->encode($cfg);
  close $cf;
  my $payload = $json->encode({ week => 1, code => "s=>'é'" });
  open(my $pf, '>:raw', "$dir/payload.json") or die $!;
  print $pf $payload;
  close $pf;
  my $run = sub {
    my ($len, $type) = @_;
    local %ENV = (%ENV, GOLF_CONFIG => "$dir/config.json", REQUEST_METHOD => 'POST', PATH_INFO => '/draft', QUERY_STRING => '',
      HTTP_COOKIE => "golf_session=$linus", CONTENT_TYPE => $type, CONTENT_LENGTH => $len);
    return scalar `perl $FindBin::Bin/../api/golf.pl < $dir/payload.json 2>/dev/null`;
  };
  like($run->(length $payload, 'application/json'), qr{\AStatus: 200 OK\r\n.*"saved":true}s, 'process: a POST body is read from STDIN');
  is(body(get('/entry', { week => 1 }, $linus))->{draft}{code}, "s=>'é'", '...and saved');
  like($run->(length $payload, 'text/plain'), qr{\AStatus: 400 }, 'process: wrong content type is refused');
  like($run->(10_000_000, 'application/json'), qr{\AStatus: 413 }, 'process: a huge Content-Length is refused without reading');
  like($run->(0, 'application/json'), qr{\AStatus: 400 }, 'process: no body is a 400');
}

# --- routing ------------------------------------------------------------------------------------------
is(get('/nope')->{status}, 404, 'unknown endpoint');
is(get('/account/nope')->{status}, 404, 'unknown account endpoint');
like(header(get('/account/delete'), 'Allow'), qr/\APOST\z|: POST\z/, '405 lists the allowed methods');
like(header(request('PUT', '/account'), 'Allow'), qr/GET, POST/, '405 lists both methods for /account');

done_testing;
