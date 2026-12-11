#!/usr/bin/perl
# The GitHub push webhook, against real throwaway git repositories (a bare "origin" and a checkout
# playing the part of the site). Nothing here touches the network.
use strict;
use warnings;
use FindBin;
use Digest::SHA qw(hmac_sha256_hex);
use File::Temp qw(tempdir);
use JSON::PP ();
use Test::More;
use Time::HiRes qw(sleep time);

require "$FindBin::Bin/../api/golf.pl";

my $json = JSON::PP->new->utf8->canonical->allow_nonref;
my $t = tempdir(CLEANUP => 1);

# git, isolated from the real user's configuration
$ENV{HOME} = $t;
$ENV{GIT_CONFIG_NOSYSTEM} = 1;
$ENV{GIT_CONFIG_GLOBAL} = '/dev/null';
@ENV{qw(GIT_AUTHOR_NAME GIT_COMMITTER_NAME)} = ('Test') x 2;
@ENV{qw(GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL)} = ('test@example.com') x 2;
sub git { system('git', @_) == 0 or die "git @_ failed\n" }
sub git_out { open(my $fh, '-|', 'git', @_) or die; my $out = do { local $/; <$fh> }; close $fh; return $out =~ s/\s+\z//r }
sub write_file { my ($path, $text) = @_; open(my $fh, '>', $path) or die "$path: $!"; print $fh $text; close $fh }
sub read_file { open(my $fh, '<', $_[0]) or return undef; local $/; return <$fh> }

my ($origin, $seed, $site) = ("$t/origin.git", "$t/seed", "$t/site");
git('init', '--quiet', '--bare', $origin);
git('-C', $origin, 'symbolic-ref', 'HEAD', 'refs/heads/main');
git('clone', '--quiet', $origin, $seed);
git('-C', $seed, 'checkout', '--quiet', '-b', 'main');
mkdir "$seed/api";
write_file("$seed/.gitignore", "config.json\ndata/*\n");
write_file("$seed/api/golf.pl", "#!/usr/bin/perl\nprint 1;\n");
write_file("$seed/index.html", "version 1\n");
chmod 0755, "$seed/api/golf.pl";
sub release {   # commit everything in seed and push it to origin's main; -> the commit id
  my ($message) = @_;
  git('-C', $seed, 'add', '-A');
  git('-C', $seed, 'commit', '--quiet', '-m', $message);
  git('-C', $seed, 'push', '--quiet', 'origin', 'HEAD:main');
  return git_out('-C', $seed, 'rev-parse', 'HEAD');
}
my $v1 = release('v1');
git('clone', '--quiet', $origin, $site);
my $site_head = sub { git_out('-C', $site, 'rev-parse', 'HEAD') };

# What the droplet has that git must never touch
mkdir "$site/data";
write_file("$site/config.json", '{"secret":"keep me"}');
write_file("$site/data/precious.json", '{"a":1}');

my $cfg = { webhook_secret => 'sekrit', deploy_branch => 'main', git => 'git', git_timeout => 20,
  deploy_dir => $site, data_dir => "$site/data", test_mode => 1, now_override => 1_800_000_000 };

sub hook {
  my (%o) = @_;
  my $body = defined $o{body} ? $o{body} : $json->encode($o{payload} || { ref => 'refs/heads/main', after => 'a' x 40 });
  my %headers = ('x-github-event' => (exists $o{event} ? $o{event} : 'push'));
  $headers{'x-hub-signature-256'} = exists $o{sig} ? $o{sig} : 'sha256=' . hmac_sha256_hex($body, defined $o{secret} ? $o{secret} : 'sekrit');
  delete @headers{ grep { !defined $headers{$_} } keys %headers };
  return Golf::handle($o{cfg} || $cfg, { method => $o{method} || 'POST', path => '/webhook', query => {}, cookies => {},
    headers => \%headers, body => $body });
}
sub body { return $json->decode($_[0]{body}) }
sub log_text { return read_file("$site/data/deploy.log") || '' }

# --- v2 is waiting on origin; none of these may deploy it ---------------------------------------------
write_file("$seed/index.html", "version 2\n");
write_file("$seed/new.txt", "added in v2\n");
write_file("$seed/tools.sh", "#!/bin/sh\n");
chmod 0755, "$seed/tools.sh";
my $v2 = release('v2');
isnt($v1, $v2, 'origin has a newer commit than the site');

is(hook(cfg => { %$cfg, webhook_secret => '' })->{status}, 404, 'no webhook_secret configured: 404');
is(hook(cfg => { %$cfg, webhook_secret => undef })->{status}, 404, 'webhook_secret unset: 404');
is(hook(method => 'GET')->{status}, 405, 'GET is 405');

my $payload = $json->encode({ ref => 'refs/heads/main', after => $v2 });
my $good = 'sha256=' . hmac_sha256_hex($payload, 'sekrit');
for my $case (
  [ 'no signature header' => undef ],
  [ 'empty signature' => '' ],
  [ 'wrong secret' => 'sha256=' . hmac_sha256_hex($payload, 'not-the-secret') ],
  [ 'signature of a different body' => 'sha256=' . hmac_sha256_hex('{"other":1}', 'sekrit') ],
  [ 'missing sha256= prefix' => hmac_sha256_hex($payload, 'sekrit') ],
  [ 'truncated signature' => substr($good, 0, -1) ],
  [ 'signature with extra characters' => $good . '0' ],
  [ 'SHA-1 style signature' => 'sha1=' . Digest::SHA::hmac_sha1_hex($payload, 'sekrit') ],
  [ 'uppercase hex' => 'sha256=' . uc hmac_sha256_hex($payload, 'sekrit') ],
) {
  my $resp = hook(body => $payload, sig => $case->[1]);
  is($resp->{status}, 400, "rejected: $case->[0]");
}
is($site_head->(), $v1, 'none of the rejected requests deployed anything');
ok(!-e "$site/data/deploy.log", '...or even started a deploy');

# the old SHA-1 header alone is not accepted either
is(Golf::handle($cfg, { method => 'POST', path => '/webhook', query => {}, cookies => {}, body => $payload,
  headers => { 'x-github-event' => 'push', 'x-hub-signature' => 'sha1=' . Digest::SHA::hmac_sha1_hex($payload, 'sekrit') } })->{status}, 400,
  'rejected: only the legacy X-Hub-Signature header');

# --- valid signature, but not a deploy -----------------------------------------------------------------
my $ping = hook(event => 'ping', body => '{"zen":"Keep it logically awesome."}');
is($ping->{status}, 200, 'ping is accepted');
like($ping->{body}, qr/pong/, '...with a pong');
is(body(hook(event => 'pull_request'))->{ignored}, 'event', 'other events are ignored');
is(body(hook(event => 'issues'))->{ignored}, 'event', '...whatever they are');
is(body(hook(event => undef))->{ignored}, 'event', '...including a missing event header');
is(body(hook(payload => { ref => 'refs/heads/dev', after => $v2 }))->{ignored}, 'branch', 'a push to another branch is ignored');
is(body(hook(payload => { ref => 'refs/tags/v1', after => $v2 }))->{ignored}, 'branch', 'a tag push is ignored');
is(body(hook(payload => { ref => 'refs/heads/main-old', after => $v2 }))->{ignored}, 'branch', 'a branch that only starts with main is ignored');
is(body(hook(payload => { ref => 'refs/heads/main', deleted => JSON::PP::true, after => '0' x 40 }))->{ignored}, 'branch', 'deleting main is ignored');
is(hook(payload => 'not an object')->{status}, 400, 'a push whose payload is not an object is a 400');
is(hook(body => 'payload=%7B%7D')->{status}, 400, 'a form-encoded payload is a 400');
is($site_head->(), $v1, 'still nothing deployed');
ok(!-e "$site/data/deploy.log", '...and still no deploy attempted');

# --- size ------------------------------------------------------------------------------------------------
{
  open(my $empty, '<', \'');
  my $resp = Golf::handle($cfg, { method => 'POST', path => '/webhook', query => {}, cookies => {}, content_length => 11 * 1024 * 1024,
    body_fh => $empty, headers => { 'x-github-event' => 'push', 'x-hub-signature-256' => 'sha256=00' } });
  is($resp->{status}, 413, 'a body over 10 MB is refused before it is read');
  is(hook(body => 'x' x (10 * 1024 * 1024 + 1))->{status}, 413, '...and so is one handed over whole');
}

# --- the deploy -----------------------------------------------------------------------------------------
write_file("$site/index.html", "someone edited this on the server\n");   # a local change that must not block a deploy
write_file("$site/untracked-note.txt", "not in git\n");
my $resp = hook(payload => { ref => 'refs/heads/main', after => $v2 });
is($resp->{status}, 200, 'a signed push to main deploys');
my $short = substr($v2, 0, 7);
like(body($resp)->{deployed}, qr/\A[0-9a-f]{7,}\z/, '...and reports the new commit');
is($site_head->(), $v2, 'the site is now at the new commit');
is(read_file("$site/index.html"), "version 2\n", 'tracked files match origin (the local edit is gone)');
is(read_file("$site/new.txt"), "added in v2\n", 'new files arrive');
ok(-x "$site/api/golf.pl", 'the executable bit survives');
ok(-x "$site/tools.sh", 'a new executable file is executable');
is(read_file("$site/config.json"), '{"secret":"keep me"}', 'the untracked config.json is untouched');
is(read_file("$site/data/precious.json"), '{"a":1}', 'the ignored data/ is untouched');
ok(-e "$site/untracked-note.txt", 'other untracked files are left alone');
like(log_text(), qr/deploying push \Q@{[substr($v2, 0, 10)]}\E to main/, 'the log says what was deployed');
like(log_text(), qr/^deployed [0-9a-f]{7,}$/m, '...and the result');
unlike($resp->{body}, qr/Updating|fatal|refs\/remotes/, 'git output never reaches the HTTP response');

my $again = hook();
is($again->{status}, 200, 'deploying the same commit again is fine');
is($site_head->(), $v2, '...and changes nothing');

# an after-the-fact edit of the payload's `after` cannot steer the checkout: it only follows origin/main
my $v3;
{
  write_file("$seed/index.html", "version 3\n");
  $v3 = release('v3');
  is(hook(payload => { ref => 'refs/heads/main', after => ('f' x 40) })->{status}, 200, 'a bogus "after" in the payload is just a label');
  is($site_head->(), $v3, '...the site goes to whatever origin/main is');
  is(hook(payload => { ref => 'refs/heads/main' })->{status}, 200, 'a push with no "after" still deploys');
}

# --- git is told the checkout is safe, whoever owns it -----------------------------------------------------
{
  my $spy = "$t/git-spy";
  write_file($spy, "#!/bin/sh\nprintf '%s\\n' \"\$*\" >> $t/git-calls\nexec git \"\$@\"\n");
  chmod 0755, $spy;
  write_file("$seed/index.html", "version 3b\n");
  release('v3b');
  is(hook(cfg => { %$cfg, git => $spy })->{status}, 200, 'a deploy through a wrapper around git works');
  my @calls = split /\n/, (read_file("$t/git-calls") || '');
  ok(@calls >= 3, 'the wrapper saw fetch, reset and rev-parse');
  is(scalar(grep { /\A-c safe\.directory=\Q$site\E -C \Q$site\E / } @calls), scalar(@calls),
    'every git call carries -c safe.directory=<deploy_dir>, so a repo owned by another user is not refused');
}

# --- failures ---------------------------------------------------------------------------------------------
{
  my ($head_then, $index_then) = ($site_head->(), read_file("$site/index.html"));
  git('-C', $site, 'remote', 'set-url', 'origin', "$t/does-not-exist.git");
  write_file("$seed/index.html", "version 4\n");
  release('v4');
  my $before = -s "$site/data/deploy.log";
  my $bad = hook();
  is($bad->{status}, 500, 'a failing fetch is a 500');
  is(body($bad)->{error}, 'deploy failed', '...with a generic message');
  unlike($bad->{body}, qr/does-not-exist|fatal|repository/i, '...that does not leak what git said');
  like(log_text(), qr/does-not-exist|fatal|not appear to be a git repository/i, 'the details are in deploy.log');
  is($site_head->(), $head_then, 'the site is left where it was');
  is(read_file("$site/index.html"), $index_then, '...with its files intact');
  git('-C', $site, 'remote', 'set-url', 'origin', $origin);
  is(hook()->{status}, 200, 'and the next push after the problem is fixed deploys');
  is(read_file("$site/index.html"), "version 4\n", '...v4');
}
{
  my $notgit = "$t/plain";
  mkdir $notgit;
  write_file("$notgit/precious.txt", "do not delete\n");
  my $resp = hook(cfg => { %$cfg, deploy_dir => $notgit });
  is($resp->{status}, 500, 'a deploy_dir that is not a git checkout is a 500');
  is(read_file("$notgit/precious.txt"), "do not delete\n", '...and nothing in it is touched');
  like(log_text(), qr/\Q$notgit\E is not a git checkout/, '...and the log says why');
}
{
  my $head_before = $site_head->();
  for my $branch ('main; rm -rf /', '../x', '-flag', '', 'a b', "main\n--upload-pack=x") {
    my $resp = do { local $SIG{__WARN__} = sub {}; hook(cfg => { %$cfg, deploy_branch => $branch }, payload => { ref => "refs/heads/$branch", after => 'a' x 40 }) };
    is($resp->{status}, 500, 'a hostile deploy_branch in the config is refused: ' . ($branch =~ s/\n/\\n/gr));
  }
  is($site_head->(), $head_before, '...and the site is untouched');
}
{
  my $sleepy = "$t/sleepy-git";
  write_file($sleepy, "#!/bin/sh\nsleep 20\n");
  chmod 0755, $sleepy;
  my $start = time;
  my $slow = hook(cfg => { %$cfg, git => $sleepy, git_timeout => 1 });
  my $took = time - $start;
  is($slow->{status}, 500, 'a git that hangs is a 500');
  ok($took < 8, "...after the timeout, not 20 seconds (took ${\sprintf '%.1f', $took}s)");
  like(log_text(), qr/timed out after 1s/, '...and the log says it timed out');
  my $missing = hook(cfg => { %$cfg, git => "$t/no-such-git" });
  is($missing->{status}, 500, 'a missing git binary is a 500');
  like(log_text(), qr/cannot run \Q$t\E\/no-such-git/, '...and the log says so');
}

# --- one deploy at a time -----------------------------------------------------------------------------------
{
  write_file("$seed/index.html", "version 5\n");
  release('v5');
  my $lock = "$site/data/deploy.lock";
  my $done = "$t/child-done";
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (!$pid) {
    sleep 0.6;                              # let the parent take the lock first
    my $r = hook();
    write_file($done, join(' ', time, $r->{status}));
    exit 0;
  }
  my $released;
  Golf::with_lock($lock, sub { sleep 2; $released = time });
  waitpid($pid, 0);
  my ($finished, $status) = split ' ', read_file($done);
  is($status, 200, 'a deploy that had to wait still succeeds');
  ok($finished >= $released - 0.05, 'and it did not start until the first one let go of the lock');
  is(read_file("$site/index.html"), "version 5\n", '...v5');
}

# --- the CGI as a process: headers and the body on STDIN ----------------------------------------------------
{
  write_file("$seed/index.html", "version 6\n");
  my $v6 = release('v6');
  write_file("$t/config.json", $json->encode($cfg));
  my $body = $json->encode({ ref => 'refs/heads/main', after => $v6 });
  write_file("$t/payload.json", $body);
  my $run = sub {
    my ($event, $sig) = @_;
    local %ENV = (%ENV, GOLF_CONFIG => "$t/config.json", REQUEST_METHOD => 'POST', PATH_INFO => '/webhook', QUERY_STRING => '',
      CONTENT_TYPE => 'application/json', CONTENT_LENGTH => length $body, HTTP_X_GITHUB_EVENT => $event, HTTP_X_HUB_SIGNATURE_256 => $sig);
    return scalar `perl $FindBin::Bin/../api/golf.pl < $t/payload.json 2>/dev/null`;
  };
  my $sig = 'sha256=' . hmac_sha256_hex($body, 'sekrit');
  like($run->('push', 'sha256=' . ('0' x 64)), qr{\AStatus: 400 }, 'process: a wrong signature is a 400');
  is(read_file("$site/index.html"), "version 5\n", 'process: ...and nothing deployed');
  like($run->('ping', $sig), qr{\AStatus: 200 OK\r\n.*pong}s, 'process: ping');
  like($run->('push', $sig), qr{\AStatus: 200 OK\r\n.*"deployed":"[0-9a-f]+"}s, 'process: a signed push deploys, reading its body from STDIN');
  is(read_file("$site/index.html"), "version 6\n", 'process: ...v6');
  is(git_out('-C', $site, 'rev-parse', 'HEAD'), $v6, 'process: the site is at the pushed commit');
}

done_testing;
