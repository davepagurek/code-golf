#!/usr/bin/perl
# Code Golf API. One CGI script; the endpoint is in PATH_INFO (see the rewrite in ../.htaccess).
# Core modules only (plus IO::Socket::SSL for https), since the droplet runs Perl 5.26: no CGI.pm.
use strict;
use warnings;

package Golf;

use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use HTTP::Tiny;
use JSON::PP ();
use MIME::Base64 qw(decode_base64);
use POSIX qw(floor mktime tzset);
use Time::Local qw(timegm);

my $ROOT = dirname(dirname(File::Spec->rel2abs(__FILE__)));
my $JSON = JSON::PP->new->utf8->canonical->allow_nonref;

my %STATUS_TEXT = (
  200 => 'OK', 302 => 'Found', 400 => 'Bad Request', 403 => 'Forbidden', 404 => 'Not Found',
  405 => 'Method Not Allowed', 413 => 'Payload Too Large', 500 => 'Internal Server Error',
  502 => 'Bad Gateway',
);

# --- Config -------------------------------------------------------------------

sub load_config {
  my $path = $ENV{GOLF_CONFIG} || "$ROOT/config.json";
  my $cfg = read_json($path);
  die "cannot read config $path\n" unless $cfg;
  for my $key (qw(data_dir problems_dir)) {
    $cfg->{$key} = "$ROOT/$cfg->{$key}" unless $cfg->{$key} =~ m{^/};
  }
  $cfg->{allowed_emails} = [ map { lc } @{ $cfg->{allowed_emails} || [] } ];
  $cfg->{base_path} = '/codegolf/' unless defined $cfg->{base_path};
  return $cfg;
}

# test_mode is for the tests only; it lets them pin the clock.
sub now {
  my ($cfg) = @_;
  return $cfg->{test_mode} && defined $cfg->{now_override} ? $cfg->{now_override} : time;
}

# --- Files --------------------------------------------------------------------

sub read_json {
  my ($path) = @_;
  open(my $fh, '<:raw', $path) or return undef;
  local $/;
  my $text = <$fh>;
  close $fh;
  my $data = eval { $JSON->decode($text) };
  return $data;
}

# Write to a unique temp file (private to the web user) in the same directory, then rename() over the target.
# rename() is atomic, so readers see the old file or the new one, never half of one.
sub write_json_atomic {
  my ($path, $data) = @_;
  my $tmp = "$path.tmp." . random_hex(8);
  open(my $fh, '>:raw', $tmp) or die "cannot write $tmp: $!\n";
  chmod 0600, $tmp;
  print $fh $JSON->encode($data);
  close $fh or die "cannot close $tmp: $!\n";
  rename($tmp, $path) or do { unlink $tmp; die "cannot rename $tmp: $!\n" };
}

sub random_hex {
  my ($bytes) = @_;
  open(my $fh, '<:raw', '/dev/urandom') or die "cannot open /dev/urandom: $!\n";
  read($fh, my $buf, $bytes) == $bytes or die "short read from /dev/urandom\n";
  close $fh;
  return unpack('H*', $buf);
}

# --- Request helpers (the parts of CGI.pm we need) ------------------------------

sub url_decode {
  my ($s) = @_;
  $s =~ tr/+/ /;
  $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
  return $s;
}

sub url_encode {
  my ($s) = @_;
  $s =~ s/([^A-Za-z0-9\-._~])/sprintf('%%%02X', ord($1))/ge;
  return $s;
}

sub parse_query {
  my ($query) = @_;
  my %params;
  for my $pair (split /&/, defined $query ? $query : '') {
    next unless length $pair;
    my ($key, $value) = split /=/, $pair, 2;
    $params{ url_decode($key) } = url_decode(defined $value ? $value : '');
  }
  return \%params;
}

sub parse_cookies {
  my ($header) = @_;
  my %cookies;
  for my $pair (split /;\s*/, defined $header ? $header : '') {
    my ($name, $value) = split /=/, $pair, 2;
    next unless defined $name && defined $value && length $name;
    $cookies{$name} = $value unless exists $cookies{$name};
  }
  return \%cookies;
}

# Reads a request body of Content-Length bytes. Refuses before reading if it is over $max.
# -> ($body) or (undef, $reason)
sub read_body {
  my ($fh, $length, $max) = @_;
  return (undef, 'missing body') unless $length && $length =~ /^\d+$/ && $length > 0;
  return (undef, 'too large') if $length > $max;
  binmode $fh;
  my $body = '';
  while (length($body) < $length) {
    my $got = read($fh, $body, $length - length($body), length($body));
    return (undef, 'short body') unless $got;
  }
  return ($body);
}

# --- Response helpers ---------------------------------------------------------

sub json_resp {
  my ($status, $data, @headers) = @_;
  return { status => $status, type => 'application/json', body => $JSON->encode($data), headers => \@headers };
}

sub text_resp {
  my ($status, $text, @headers) = @_;
  return { status => $status, type => 'text/plain; charset=utf-8', body => "$text\n", headers => \@headers };
}

sub redirect {
  my ($url, @headers) = @_;
  return { status => 302, type => 'text/plain; charset=utf-8', body => '', headers => ["Location: $url", @headers] };
}

sub render {
  my ($resp) = @_;
  my $status = $resp->{status};
  return join('', map {"$_\r\n"}
    "Status: $status $STATUS_TEXT{$status}",
    "Content-Type: $resp->{type}",
    'Cache-Control: no-store',
    @{ $resp->{headers} || [] },
  ) . "\r\n" . $resp->{body};
}

sub set_cookie {
  my ($name, $value, $max_age, $path) = @_;
  return "Set-Cookie: $name=$value; Path=$path; Max-Age=$max_age; HttpOnly; Secure; SameSite=Lax";
}

sub clear_cookie {
  my ($name, $path) = @_;
  return set_cookie($name, '', 0, $path);
}

sub safe_eq {
  my ($a, $b) = @_;
  return 0 unless length($a) == length($b);
  my $diff = 0;
  $diff |= ord(substr($a, $_, 1)) ^ ord(substr($b, $_, 1)) for 0 .. length($a) - 1;
  return $diff == 0;
}

sub is_true {
  my ($v) = @_;
  return 0 unless defined $v;
  return ref($v) ? ($v ? 1 : 0) : ($v eq 'true' ? 1 : 0);
}

# --- Schedule -----------------------------------------------------------------
# Week N opens at `open` on the Monday epoch_monday + 7N days and is revealed at `reveal`
# on its Friday, all in the configured timezone. Calendar-date math goes through noon UTC,
# so a DST change can never shift a week by a day.

my %WEEKDAY = (Mon => 0, Tue => 1, Wed => 2, Thu => 3, Fri => 4, Sat => 5, Sun => 6);

sub set_tz {
  my ($cfg) = @_;
  $ENV{TZ} = $cfg->{timezone};
  tzset();
}

sub parse_ymd {
  my ($s) = @_;
  $s =~ /^(\d{4})-(\d{2})-(\d{2})$/ or die "bad date '$s'\n";
  return ($1, $2 + 0, $3 + 0);
}

sub add_days {
  my ($y, $m, $d, $n) = @_;
  my @g = gmtime(timegm(0, 0, 12, $d, $m - 1, $y) + $n * 86400);
  return ($g[5] + 1900, $g[4] + 1, $g[3]);
}

# $event is 'open' or 'reveal'. -> unix time
sub week_event_epoch {
  my ($cfg, $week, $event) = @_;
  my $spec = $cfg->{$event};
  my ($y, $m, $d) = add_days(parse_ymd($cfg->{epoch_monday}), 7 * $week + $WEEKDAY{ $spec->{weekday} });
  my ($hour, $min) = split /:/, $spec->{time};
  set_tz($cfg);
  return mktime(0, $min, $hour, $d, $m - 1, $y - 1900, 0, 0, -1);
}

# The newest week that has opened by $now; -1 before week 0 opens.
sub current_week {
  my ($cfg, $now) = @_;
  set_tz($cfg);
  my @local = localtime($now);
  my ($y0, $m0, $d0) = parse_ymd($cfg->{epoch_monday});
  my $days = (timegm(0, 0, 12, $local[3], $local[4], $local[5] + 1900) - timegm(0, 0, 12, $d0, $m0 - 1, $y0)) / 86400;
  my $week = floor($days / 7);
  $week-- while $week >= 0 && week_event_epoch($cfg, $week, 'open') > $now;
  $week++ while week_event_epoch($cfg, $week + 1, 'open') <= $now;
  return $week < 0 ? -1 : $week;
}

# 'future' (not open yet), 'open' (accepting submissions) or 'revealed' (closed, code visible)
sub week_state {
  my ($cfg, $week, $now) = @_;
  return 'future' if $week < 0 || $week > current_week($cfg, $now);
  return $now < week_event_epoch($cfg, $week, 'reveal') ? 'open' : 'revealed';
}

# "7" -> 7; anything else -> undef
sub parse_week {
  my ($s) = @_;
  return (defined $s && $s =~ /^\d{1,4}$/) ? $s + 0 : undef;
}

# --- Sessions -----------------------------------------------------------------

sub api_path { return "$_[0]{base_path}api/" }

sub session_path {
  my ($cfg, $token) = @_;
  return undef unless defined $token && $token =~ /^[0-9a-f]{64}$/;
  return "$cfg->{data_dir}/sessions/$token.json";
}

sub create_session {
  my ($cfg, $user) = @_;
  my $token = random_hex(32);
  my $now = now($cfg);
  my $session = { sub => $user->{sub}, email => $user->{email}, name => $user->{name}, created => $now, expires => $now + 86400 * $cfg->{session_days} };
  make_path("$cfg->{data_dir}/sessions", { mode => 0700 });
  write_json_atomic(session_path($cfg, $token), $session);
  return $token;
}

# -> { email, name, ... } or undef
sub load_session {
  my ($cfg, $req) = @_;
  my $path = session_path($cfg, $req->{cookies}{golf_session}) or return undef;
  my $session = read_json($path) or return undef;
  if (!$session->{expires} || $session->{expires} <= now($cfg)) {
    unlink $path;
    return undef;
  }
  return $session;
}

sub destroy_session {
  my ($cfg, $req) = @_;
  my $path = session_path($cfg, $req->{cookies}{golf_session});
  unlink $path if $path;
}

# --- Google OAuth -------------------------------------------------------------

sub h_login {
  my ($cfg, $req) = @_;
  my $state = random_hex(16);
  my @params = (
    [client_id => $cfg->{client_id}],
    [redirect_uri => $cfg->{redirect_uri}],
    [response_type => 'code'],
    [scope => 'openid email profile'],
    [state => $state],
    [hd => $cfg->{allowed_domain}],
    [prompt => 'select_account'],
  );
  my $url = $cfg->{auth_url} . '?' . join('&', map { "$_->[0]=" . url_encode($_->[1]) } @params);
  return redirect($url, set_cookie('golf_state', $state, 600, api_path($cfg)));
}

# Form-encoded POST. -> ($status, $content); status 599 means we never got an HTTP answer
# (no route, bad certificate, timeout, or IO::Socket::SSL missing for https).
sub post_form {
  my ($url, $fields) = @_;
  my $res = HTTP::Tiny->new(timeout => 10, verify_SSL => 1)->post_form($url, $fields);
  return ($res->{status}, $res->{content});
}

# Trades the authorization code for tokens at Google's token endpoint.
# -> ($claims) or (undef, $reason)
sub exchange_code {
  my ($cfg, $code) = @_;
  my ($status, $response) = post_form($cfg->{token_url}, {
    code => $code,
    client_id => $cfg->{client_id},
    client_secret => $cfg->{client_secret},
    redirect_uri => $cfg->{redirect_uri},
    grant_type => 'authorization_code',
  });
  if (!defined $status || $status == 599) {
    warn "golf.pl: token request failed: " . (defined $response ? $response : 'no response') . "\n";
    return (undef, 'could not reach Google');
  }

  my $token = eval { $JSON->decode($response) };
  return (undef, 'unreadable response from Google') unless ref $token eq 'HASH';
  return (undef, "Google refused the login ($token->{error})") if defined $token->{error};
  my $id_token = $token->{id_token};
  return (undef, 'no id_token in response') unless defined $id_token && !ref $id_token;

  # No signature check needed: the token came straight from Google over TLS (OIDC Core 3.1.3.7).
  my (undef, $payload) = split /\./, $id_token;
  return (undef, 'malformed id_token') unless defined $payload && length $payload;
  $payload =~ tr{-_}{+/};
  my $claims = eval { $JSON->decode(decode_base64($payload)) };
  return (undef, 'malformed id_token') unless ref $claims eq 'HASH';
  return ($claims);
}

# Anyone whose verified email is @allowed_domain may sign in, plus any exact address listed in
# allowed_emails (for the odd personal account). Everything else about the token is checked either way.
# -> (1, { sub, email, name }) or (0, $reason)
sub check_claims {
  my ($cfg, $claims) = @_;
  my $domain = lc $cfg->{allowed_domain};
  my $iss = defined $claims->{iss} ? $claims->{iss} : '';
  return (0, 'Unexpected token issuer.') unless $iss =~ m{^(?:https://)?accounts\.google\.com$};
  return (0, 'That login was issued for a different app.') unless defined $claims->{aud} && !ref $claims->{aud} && $claims->{aud} eq $cfg->{client_id};
  return (0, 'That login has expired. Please try again.') unless $claims->{exp} && $claims->{exp} > now($cfg);
  return (0, 'Your email address is not verified.') unless is_true($claims->{email_verified});
  return (0, 'Login did not include an account id.') unless defined $claims->{sub} && !ref $claims->{sub} && length $claims->{sub};

  my $email = lc(defined $claims->{email} ? $claims->{email} : '');
  my $listed = grep { $_ eq $email } @{ $cfg->{allowed_emails} };
  if (!$listed) {
    return (0, "Only \@$domain accounts can sign in.") unless $email =~ /^[^@\s]+\@\Q$domain\E$/;
    return (0, "Only \@$domain accounts can sign in.") if defined $claims->{hd} && lc($claims->{hd}) ne $domain;
  }

  my $name = defined $claims->{name} ? $claims->{name} : '';
  $name =~ s/[[:cntrl:]]//g;
  $name = substr($name, 0, 100);
  ($name) = $email =~ /^([^@]+)/ unless length $name;
  return (1, { sub => $claims->{sub}, email => $email, name => $name });
}

sub h_callback {
  my ($cfg, $req) = @_;
  my $q = $req->{query};
  my $clear_state = clear_cookie('golf_state', api_path($cfg));
  my $state_cookie = $req->{cookies}{golf_state};

  return text_resp(400, 'Login was cancelled or failed.', $clear_state) if defined $q->{error};
  return text_resp(400, 'Bad login state. Please try signing in again.', $clear_state)
    unless defined $q->{state} && defined $state_cookie && length $state_cookie && safe_eq($q->{state}, $state_cookie);
  return text_resp(400, 'Missing login code.', $clear_state) unless defined $q->{code} && length $q->{code};

  my ($claims, $why) = exchange_code($cfg, $q->{code});
  return text_resp(502, "Login failed: $why.", $clear_state) unless $claims;

  my ($ok, $user) = check_claims($cfg, $claims);
  return text_resp(403, $user, $clear_state) unless $ok;

  my $token = create_session($cfg, $user);
  return redirect($cfg->{base_path}, $clear_state,
    set_cookie('golf_session', $token, 86400 * $cfg->{session_days}, $cfg->{base_path}));
}

sub h_logout {
  my ($cfg, $req) = @_;
  destroy_session($cfg, $req);
  return redirect($cfg->{base_path}, clear_cookie('golf_session', $cfg->{base_path}));
}

sub h_me {
  my ($cfg, $req) = @_;
  my $session = load_session($cfg, $req);
  return json_resp(200, $session ? { name => $session->{name}, email => $session->{email} } : undef);
}

# --- Routing ------------------------------------------------------------------

my %ROUTES = (
  login => ['GET', \&h_login],
  callback => ['GET', \&h_callback],
  logout => ['GET', \&h_logout],
  me => ['GET', \&h_me],
);

# $req: { method, path, query => {}, cookies => {} }  ->  response hashref
sub handle {
  my ($cfg, $req) = @_;
  (my $name = $req->{path}) =~ s{^/}{};
  my $route = $ROUTES{$name} or return json_resp(404, { error => 'not found' });
  return json_resp(405, { error => 'method not allowed' }, "Allow: $route->[0]") unless $req->{method} eq $route->[0];
  return $route->[1]->($cfg, $req);
}

sub run {
  umask 077;
  binmode STDOUT;
  my $cfg = eval { load_config() };
  if (!$cfg) {
    warn "golf.pl: $@";
    print render(json_resp(500, { error => 'server misconfigured' }));
    return;
  }
  my $req = {
    method => $ENV{REQUEST_METHOD} || 'GET',
    path => defined $ENV{PATH_INFO} ? $ENV{PATH_INFO} : '',
    query => parse_query($ENV{QUERY_STRING}),
    cookies => parse_cookies($ENV{HTTP_COOKIE}),
  };
  my $resp = eval { handle($cfg, $req) };
  if (!$resp) {
    warn "golf.pl: $@";
    $resp = json_resp(500, { error => 'server error' });
  }
  print render($resp);
}

__PACKAGE__->run unless caller;

1;
