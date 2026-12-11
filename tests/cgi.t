#!/usr/bin/perl
# Request/response helpers, sessions and the Google login flow. Google is replaced by
# a stub for Golf::post_form, so nothing here touches the network.
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP ();
use MIME::Base64 qw(encode_base64);
use Test::More;

require "$FindBin::Bin/../api/golf.pl";

my $NOW = 1_800_000_000;
my $json = JSON::PP->new->utf8->canonical->allow_nonref;
my $dir = tempdir(CLEANUP => 1);
mkdir "$dir/data";

sub base_config {
  open(my $fh, '<', "$FindBin::Bin/../config.example.json") or die $!;
  local $/;
  my $cfg = $json->decode(<$fh>);
  return { %$cfg, data_dir => "$dir/data", test_mode => 1, now_override => $NOW };
}
my $cfg = base_config();

sub request {
  my ($path, %o) = @_;
  return Golf::handle($cfg, {
    method => $o{method} || 'GET', path => $path,
    query => $o{query} || {}, cookies => $o{cookies} || {},
  });
}
sub header { my ($resp, $name) = @_; return (grep { /^\Q$name\E: /i } @{ $resp->{headers} })[0] }
sub cookie_value { my ($resp, $name) = @_; my ($h) = grep { /^Set-Cookie: \Q$name\E=/ } @{ $resp->{headers} }; return $h && $h =~ /\Q$name\E=([^;]*)/ ? $1 : undef }
sub b64url { my $s = encode_base64($_[0], ''); $s =~ tr{+/}{-_}; $s =~ s/=+$//; return $s }
sub id_token { return b64url('{"alg":"RS256"}') . '.' . b64url($json->encode($_[0])) . '.sig' }
sub good_claims {
  return { iss => 'https://accounts.google.com', aud => $cfg->{client_id}, exp => $NOW + 3600,
    sub => '110169484474386276334', email => 'ada@usebutter.com', email_verified => JSON::PP::true, hd => 'usebutter.com', name => 'Ada Lovelace', @_ };
}
# What Google's token endpoint "returns", and what we last sent it.
my ($stub_status, $stub_content, $last_post);
{
  no warnings qw(redefine once);
  *Golf::post_form = sub { $last_post = [@_]; return ($stub_status, $stub_content) };
}
sub stub_response { ($stub_content, $stub_status) = ($_[0], $_[1] || 200) }
sub stub_claims { stub_response($json->encode({ id_token => id_token($_[0]) })) }

# Runs login then callback; returns the callback response.
sub sign_in {
  my $login = request('/login');
  my $state = cookie_value($login, 'golf_state');
  return request('/callback', query => { state => $state, code => 'the-code' }, cookies => { golf_state => $state });
}
sub session_files { return scalar(my @f = glob("$dir/data/sessions/*.json")) }

# --- helpers ---------------------------------------------------------------------
is_deeply(Golf::parse_query('a=1&b=hello%20world&c=x+y&d&e=%C3%A9&a=2'),
  { a => 2, b => 'hello world', c => 'x y', d => '', e => "\xC3\xA9" }, 'parse_query');
is_deeply(Golf::parse_query(undef), {}, 'parse_query of nothing');
is_deeply(Golf::parse_cookies('a=1; b=two=2;  c=3; a=ignored; junk'), { a => 1, b => 'two=2', c => 3 }, 'parse_cookies');
is(Golf::url_encode('a b&c=d/é'), 'a%20b%26c%3Dd%2F%C3%A9', 'url_encode');
is(Golf::url_decode(Golf::url_encode("x y&z=\x{e9}\x{1}")), "x y&z=\x{e9}\x{1}", 'url encode/decode round trip');
ok(Golf::safe_eq('abc', 'abc'), 'safe_eq equal');
ok(!Golf::safe_eq('abc', 'abd'), 'safe_eq differs');
ok(!Golf::safe_eq('abc', 'abcd'), 'safe_eq length differs');

{
  my ($body, $err) = Golf::read_body(do { open(my $fh, '<', \'{"a":1}'); $fh }, 7, 100);
  is($body, '{"a":1}', 'read_body reads Content-Length bytes');
  ($body, $err) = Golf::read_body(do { open(my $fh, '<', \'0123456789'); $fh }, 10, 5);
  is($err, 'too large', 'read_body refuses a body over the limit');
  ($body, $err) = Golf::read_body(do { open(my $fh, '<', \'abc'); $fh }, 10, 100);
  is($err, 'short body', 'read_body notices a truncated body');
  ($body, $err) = Golf::read_body(do { open(my $fh, '<', \''); $fh }, undef, 100);
  is($err, 'missing body', 'read_body needs a Content-Length');
}

# --- atomic writes ---------------------------------------------------------------
{
  my $path = "$dir/race.json";
  my @pids;
  for my $n (1 .. 8) {
    my $pid = fork();
    die "fork: $!" unless defined $pid;
    if (!$pid) { Golf::write_json_atomic($path, { writer => $n, pad => 'x' x 5000 }) for 1 .. 50; exit 0 }
    push @pids, $pid;
  }
  waitpid($_, 0) for @pids;
  my $data = Golf::read_json($path);
  ok($data && $data->{writer} >= 1 && $data->{writer} <= 8 && length($data->{pad}) == 5000, 'racing writers leave one complete file');
  is_deeply([glob("$dir/race.json*")], ["$dir/race.json"], 'no temp files left behind');
}

# --- routing ---------------------------------------------------------------------
is(request('/nope')->{status}, 404, 'unknown endpoint is 404');
is(request('/me', method => 'POST')->{status}, 405, 'wrong method is 405');
like(header(request('/me', method => 'POST'), 'Allow'), qr/GET/, '405 says what is allowed');

# --- login redirect --------------------------------------------------------------
{
  my $resp = request('/login');
  is($resp->{status}, 302, '/login redirects');
  my $loc = header($resp, 'Location');
  like($loc, qr{^Location: \Q$cfg->{auth_url}\E\?}, 'to Google');
  like($loc, qr/client_id=DUMMY-CLIENT-ID\.apps\.googleusercontent\.com/, 'with the client id');
  like($loc, qr/redirect_uri=https%3A%2F%2Fdavepagurek\.com%2Fcodegolf%2Fapi%2Fcallback/, 'and the encoded redirect uri');
  like($loc, qr/response_type=code/, 'asking for a code');
  like($loc, qr/scope=openid%20email%20profile/, 'with the scopes');
  like($loc, qr/hd=usebutter\.com/, 'and the domain hint');
  {
    local $cfg->{allowed_emails} = ['friend@gmail.com'];
    unlike(header(request('/login'), 'Location'), qr/\bhd=/, 'no domain hint when some outside accounts are allowed, so the chooser offers them');
  }
  my $state = cookie_value($resp, 'golf_state');
  like($state, qr/^[0-9a-f]{32}$/, 'random state in a cookie');
  like($loc, qr/state=\Q$state\E/, 'the same state is sent to Google');
  my ($cookie) = grep { /^Set-Cookie: golf_state/ } @{ $resp->{headers} };
  like($cookie, qr{Path=/codegolf/api/; Max-Age=600; HttpOnly; Secure; SameSite=Lax}, 'state cookie flags');
  isnt(cookie_value(request('/login'), 'golf_state'), $state, 'state differs each time');
}

# --- callback rejections ---------------------------------------------------------
stub_claims(good_claims());
{
  my $state = 'a' x 32;
  is(request('/callback', query => { state => $state, code => 'c' })->{status}, 400, 'no state cookie');
  is(request('/callback', query => { state => $state, code => 'c' }, cookies => { golf_state => 'b' x 32 })->{status}, 400, 'state mismatch');
  is(request('/callback', query => { code => 'c' }, cookies => { golf_state => $state })->{status}, 400, 'no state param');
  is(request('/callback', query => { state => $state }, cookies => { golf_state => $state })->{status}, 400, 'no code');
  is(request('/callback', query => { state => $state, error => 'access_denied' }, cookies => { golf_state => $state })->{status}, 400, 'user denied');
  like(header(request('/callback', query => { state => $state, code => 'c' }), 'Set-Cookie'), qr/golf_state=; .*Max-Age=0/, 'state cookie is cleared');
  is(session_files(), 0, 'none of that created a session');
}

my @rejected = (
  [ 'personal gmail' => good_claims(email => 'ada@gmail.com', hd => undef), 403 ],
  [ 'lookalike domain' => good_claims(email => 'ada@usebutter.com.evil.com'), 403 ],
  [ 'subdomain' => good_claims(email => 'ada@evil.usebutter.com'), 403 ],
  [ 'domain in the local part' => good_claims(email => 'usebutter.com@gmail.com', hd => undef), 403 ],
  [ 'unverified email' => good_claims(email_verified => JSON::PP::false), 403 ],
  [ 'email_verified missing' => good_claims(email_verified => undef), 403 ],
  [ 'wrong audience' => good_claims(aud => 'someone-elses-app'), 403 ],
  [ 'wrong issuer' => good_claims(iss => 'https://evil.example.com'), 403 ],
  [ 'expired token' => good_claims(exp => $NOW - 1), 403 ],
  [ 'no expiry' => good_claims(exp => undef), 403 ],
  [ 'other hosted domain' => good_claims(hd => 'evil.com'), 403 ],
  [ 'no account id' => good_claims(sub => undef), 403 ],
  [ 'empty account id' => good_claims(sub => ''), 403 ],
);
for my $case (@rejected) {
  my ($name, $claims, $status) = @$case;
  stub_claims($claims);
  my $resp = sign_in();
  is($resp->{status}, $status, "rejects $name");
  ok(!cookie_value($resp, 'golf_session'), "  ...and sets no session cookie for $name");
}
is(session_files(), 0, 'no session files after all the rejections');

stub_response('{"error":"invalid_grant"}', 400);
like(sign_in()->{body}, qr/Google refused the login \(invalid_grant\)/, 'token endpoint error is reported');
stub_response('not json');
is(sign_in()->{status}, 502, 'garbage from Google is a 502');
stub_response('{"access_token":"x"}');
is(sign_in()->{status}, 502, 'no id_token is a 502');
stub_response('{"id_token":"only-one-part"}');
is(sign_in()->{status}, 502, 'malformed id_token is a 502');
stub_response("Could not connect to 'oauth2.googleapis.com:443': timed out", 599);
{
  my $resp = do { local $SIG{__WARN__} = sub {}; sign_in() };
  is($resp->{status}, 502, 'no HTTP answer at all (599) is a 502');
  like($resp->{body}, qr/could not reach Google/, '...with a plain message');
  unlike($resp->{body}, qr/timed out|oauth2/, '...that does not leak the transport error');
}

# --- a good login ----------------------------------------------------------------
stub_claims(good_claims());
my $session_cookie;
{
  my $resp = sign_in();
  is($resp->{status}, 302, 'good login redirects');
  is(header($resp, 'Location'), 'Location: /codegolf/', 'back to the site');
  $session_cookie = cookie_value($resp, 'golf_session');
  like($session_cookie, qr/^[0-9a-f]{64}$/, 'session cookie is 64 hex chars');
  my ($h) = grep { /^Set-Cookie: golf_session/ } @{ $resp->{headers} };
  like($h, qr{Path=/codegolf/; Max-Age=2592000; HttpOnly; Secure; SameSite=Lax}, 'session cookie flags, 30 days');
  is(session_files(), 1, 'one session file');

  is($last_post->[0], $cfg->{token_url}, 'token request goes to the token url');
  is_deeply($last_post->[1], {
    code => 'the-code', client_id => $cfg->{client_id}, client_secret => 'DUMMY-CLIENT-SECRET',
    redirect_uri => $cfg->{redirect_uri}, grant_type => 'authorization_code',
  }, 'token request has the code, client credentials, redirect_uri and grant_type');

  my $session = Golf::read_json("$dir/data/sessions/$session_cookie.json");
  is_deeply([@$session{qw(sub email name created expires)}], ['110169484474386276334', 'ada@usebutter.com', 'Ada Lovelace', $NOW, $NOW + 30 * 86400], 'session contents, including the stable account id');
  is((stat "$dir/data/sessions/$session_cookie.json")[2] & 07777, 0600, 'session file is private to the web user');
}

# --- me / logout -----------------------------------------------------------------
{
  my $me = request('/me', cookies => { golf_session => $session_cookie });
  is($me->{status}, 200, '/me with a session');
  is_deeply($json->decode($me->{body}), { name => 'Ada Lovelace', email => 'ada@usebutter.com', handle => undef, display_name => 'Ada Lovelace' }, 'returns name, email and the public display name');
  is(request('/me')->{body}, 'null', '/me without a cookie is null');
  is(request('/me', cookies => { golf_session => 'f' x 64 })->{body}, 'null', '/me with an unknown token is null');
  for my $bad ('../../config', "$session_cookie/../x", uc($session_cookie), substr($session_cookie, 0, 63), '') {
    is(request('/me', cookies => { golf_session => $bad })->{body}, 'null', "/me ignores malformed token '" . substr($bad, 0, 20) . "'");
  }

  stub_claims(good_claims(email => 'Grace@UseButter.com', name => "Grace\x01 Hopper"));
  my $grace = cookie_value(sign_in(), 'golf_session');
  my $me2 = $json->decode(request('/me', cookies => { golf_session => $grace })->{body});
  is_deeply([@$me2{qw(name email display_name)}], ['Grace Hopper', 'grace@usebutter.com', 'Grace Hopper'], 'email lowercased, control chars stripped from name');
  stub_claims(good_claims(email => 'bob@usebutter.com', name => undef));
  my $bob = cookie_value(sign_in(), 'golf_session');
  is(($json->decode(request('/me', cookies => { golf_session => $bob })->{body}))->{name}, 'bob', 'name falls back to the email prefix');

  my $out = request('/logout', cookies => { golf_session => $session_cookie });
  is($out->{status}, 302, 'logout redirects');
  like(header($out, 'Set-Cookie'), qr/golf_session=; .*Max-Age=0/, 'and clears the cookie');
  ok(!-e "$dir/data/sessions/$session_cookie.json", 'session file deleted');
  is(request('/me', cookies => { golf_session => $session_cookie })->{body}, 'null', '/me after logout is null');
  is(request('/logout')->{status}, 302, 'logout without a session is fine');
  ok(-e "$dir/data/sessions/$grace.json", "logging out one user leaves other sessions alone");
}

# --- manual exemptions -----------------------------------------------------------
{
  local $cfg->{allowed_emails} = ['friend@gmail.com', 'consultant@partner.example'];
  my $gmail = sub { good_claims(sub => 'g1', email => 'friend@gmail.com', hd => undef, name => 'Friend', @_) };

  stub_claims($gmail->());
  is(sign_in()->{status}, 302, 'a listed personal address can sign in');
  stub_claims($gmail->(email => 'Friend@GMail.com'));
  is(sign_in()->{status}, 302, '...whatever case Google reports it in');
  stub_claims(good_claims(sub => 'g2', email => 'consultant@partner.example', hd => 'partner.example'));
  is(sign_in()->{status}, 302, 'a listed address on another Workspace domain can sign in');

  for my $case (
    [ 'unlisted gmail' => $gmail->(email => 'stranger@gmail.com') ],
    [ 'a longer address ending in the listed one' => $gmail->(email => 'xfriend@gmail.com') ],
    [ 'the listed address as a prefix' => $gmail->(email => 'friend@gmail.com.evil.com') ],
    [ 'listed but unverified' => $gmail->(email_verified => JSON::PP::false) ],
    [ 'listed but for another app' => $gmail->(aud => 'someone-elses-app') ],
    [ 'listed but expired' => $gmail->(exp => $NOW - 1) ],
    [ 'listed but no account id' => $gmail->(sub => undef) ],
  ) {
    stub_claims($case->[1]);
    is(sign_in()->{status}, 403, "the allowlist does not admit $case->[0]");
  }

  local $cfg->{allowed_emails} = [];
  stub_claims($gmail->());
  is(sign_in()->{status}, 403, 'removing the address from the list locks it out again');
}
{
  open(my $fh, '>', "$dir/mixed-case.json") or die $!;
  print $fh $json->encode({ %{ base_config() }, allowed_emails => ['Friend@Gmail.com', 'OTHER@example.org'] });
  close $fh;
  local $ENV{GOLF_CONFIG} = "$dir/mixed-case.json";
  is_deeply(Golf::load_config()->{allowed_emails}, ['friend@gmail.com', 'other@example.org'], 'load_config lowercases allowed_emails');
}

# --- the same person with a new email ---------------------------------------------
{
  stub_claims(good_claims(sub => 'stable-id', email => 'old.name@usebutter.com', name => 'Pat Old'));
  my $before = cookie_value(sign_in(), 'golf_session');
  stub_claims(good_claims(sub => 'stable-id', email => 'new.name@usebutter.com', name => 'Pat New'));
  my $after = cookie_value(sign_in(), 'golf_session');
  my @ids = map { Golf::read_json("$dir/data/sessions/$_.json")->{sub} } ($before, $after);
  is_deeply(\@ids, ['stable-id', 'stable-id'], 'sessions before and after an email change share the same account id');
  is(Golf::read_json("$dir/data/sessions/$after.json")->{name}, 'Pat New', 'the name comes from the latest login');
}

# --- expiry ----------------------------------------------------------------------
{
  stub_claims(good_claims());
  my $token = cookie_value(sign_in(), 'golf_session');
  my $cookies = { golf_session => $token };
  my $just_before = { %$cfg, now_override => $NOW + 30 * 86400 - 1 };
  my $after = { %$cfg, now_override => $NOW + 30 * 86400 };
  my $req = { method => 'GET', path => '/me', query => {}, cookies => $cookies };
  like(Golf::handle($just_before, $req)->{body}, qr/Ada Lovelace/, 'a session is good until it expires');
  is(Golf::handle($after, $req)->{body}, 'null', 'an expired session is not accepted');
  ok(!-e "$dir/data/sessions/$token.json", '...and its file is deleted');
}

# --- the CGI as a process --------------------------------------------------------
{
  open(my $fh, '>', "$dir/config.json") or die $!;
  print $fh $json->encode($cfg);
  close $fh;
  local %ENV = (%ENV, GOLF_CONFIG => "$dir/config.json", REQUEST_METHOD => 'GET', PATH_INFO => '/me', QUERY_STRING => '', HTTP_COOKIE => "golf_session=$session_cookie");
  my $out = `perl $FindBin::Bin/../api/golf.pl`;
  like($out, qr{\AStatus: 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\n\r\nnull\z}, 'run as a process: headers and body');
  local $ENV{PATH_INFO} = '/login';
  like(`perl $FindBin::Bin/../api/golf.pl`, qr{\AStatus: 302 Found\r\n.*Location: https://accounts\.google\.com/}s, 'process: /login redirects');
  local $ENV{GOLF_CONFIG} = "$dir/missing.json";
  like(`perl $FindBin::Bin/../api/golf.pl 2>/dev/null`, qr{\AStatus: 500 }, 'process: missing config is a 500');
}

done_testing;
