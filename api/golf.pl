#!/usr/bin/perl
# Code Golf API. One CGI script; the endpoint is in PATH_INFO (see the rewrite in ../.htaccess).
# Core modules only (plus IO::Socket::SSL for https), since the droplet runs Perl 5.26: no CGI.pm.
use strict;
use warnings;

package Golf;

use feature 'fc';
use Digest::SHA qw(hmac_sha256_hex sha1_hex);
use Encode ();
use Fcntl qw(:flock);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use HTTP::Tiny;
use JSON::PP ();
use MIME::Base64 qw(decode_base64);
use POSIX qw(_exit floor mktime tzset);
use Time::Local qw(timegm);

my $ROOT = dirname(dirname(File::Spec->rel2abs(__FILE__)));
my $JSON = JSON::PP->new->utf8->canonical->allow_nonref;

my %STATUS_TEXT = (
  200 => 'OK', 302 => 'Found', 400 => 'Bad Request', 401 => 'Unauthorized', 403 => 'Forbidden', 404 => 'Not Found',
  405 => 'Method Not Allowed', 409 => 'Conflict', 413 => 'Payload Too Large', 500 => 'Internal Server Error',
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
  $cfg->{deploy_branch} = 'main' unless defined $cfg->{deploy_branch};
  $cfg->{git} = 'git' unless defined $cfg->{git};
  $cfg->{git_timeout} = 120 unless defined $cfg->{git_timeout};
  $cfg->{deploy_dir} = $ROOT unless defined $cfg->{deploy_dir};
  $cfg->{deploy_dir} = "$ROOT/$cfg->{deploy_dir}" unless $cfg->{deploy_dir} =~ m{^/};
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

sub ensure_dir {
  my ($path) = @_;
  make_path($path, { mode => 0700 }) unless -d $path;
  return $path;
}

# Runs $code while holding an exclusive lock on $path (created if needed). Locks are only used
# where a file is read, changed and written back, or where a rule spans several files.
sub with_lock {
  my ($path, $code) = @_;
  ensure_dir(dirname($path));
  open(my $fh, '>>', $path) or die "cannot open lock $path: $!\n";
  flock($fh, LOCK_EX) or die "cannot lock $path: $!\n";
  my @result = eval { $code->() };
  my $err = $@;
  close $fh;
  die $err if $err;
  return wantarray ? @result : $result[0];
}

sub list_dir {
  my ($path) = @_;
  opendir(my $dh, $path) or return ();
  my @names = grep { !/^\./ } readdir $dh;
  closedir $dh;
  return sort @names;
}

# --- Text rules ---------------------------------------------------------------

# What JavaScript's String.prototype.trim() strips, so the server scores the same bytes the browser did.
my $JS_SPACE = qr/[\x09-\x0D\x20\xA0\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]/;

sub js_trim {
  my ($s) = @_;
  $s =~ s/\A$JS_SPACE+//;
  $s =~ s/$JS_SPACE+\z//;
  return $s;
}

sub utf8_length { return length Encode::encode('UTF-8', $_[0]) }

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
    [prompt => 'select_account'],
  );
  # hd narrows Google's account chooser to one Workspace domain. That is only a convenience (the real check is
  # in check_claims), but it would hide the exempted accounts, so it is left out when there are any.
  push @params, [hd => $cfg->{allowed_domain}] unless @{ $cfg->{allowed_emails} || [] };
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

  touch_account($cfg, $user);
  prune_sessions($cfg);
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
  return json_resp(200, undef) unless $session;
  my ($account) = get_account($cfg, $session);
  return json_resp(200, { email => $account->{email}, name => $account->{google_name},
    handle => $account->{handle}, display_name => display_name($account) });
}

# --- Accounts -----------------------------------------------------------------
# One file per Google account id (sub), named by its hash. email and google_name are refreshed at
# every login; handle is the user's own choice. The public display name is the handle, else google_name.

sub user_id { return sha1_hex(Encode::encode('UTF-8', $_[0])) }
sub accounts_lock { return "$_[0]{data_dir}/accounts.lock" }
sub account_path { return "$_[0]{data_dir}/accounts/$_[1].json" }

sub display_name {
  my ($account) = @_;
  return defined $account->{handle} && length $account->{handle} ? $account->{handle} : $account->{google_name};
}

# Creates or refreshes the account for a user who just logged in. -> user id
sub touch_account {
  my ($cfg, $user) = @_;
  my $uid = user_id($user->{sub});
  with_lock(accounts_lock($cfg), sub {
    ensure_dir("$cfg->{data_dir}/accounts");
    my $account = read_json(account_path($cfg, $uid)) || { created => now($cfg) };
    @$account{qw(sub email google_name)} = ($user->{sub}, $user->{email}, $user->{name});
    write_json_atomic(account_path($cfg, $uid), $account);
  });
  return $uid;
}

# The signed-in user's account (made on the spot for a session that predates accounts).
sub get_account {
  my ($cfg, $session) = @_;
  my $uid = user_id($session->{sub});
  my $account = read_json(account_path($cfg, $uid));
  if (!$account) {
    touch_account($cfg, { sub => $session->{sub}, email => $session->{email}, name => $session->{name} });
    $account = read_json(account_path($cfg, $uid));
  }
  return ($account, $uid);
}

sub prune_sessions {
  my ($cfg) = @_;
  my $dir = "$cfg->{data_dir}/sessions";
  for my $name (list_dir($dir)) {
    my $session = read_json("$dir/$name");
    unlink "$dir/$name" if !$session || !$session->{expires} || $session->{expires} <= now($cfg);
  }
}

# --- Problems and submissions -------------------------------------------------

sub require_session {
  my ($cfg, $req) = @_;
  my $session = load_session($cfg, $req);
  return $session ? ($session) : (undef, json_resp(401, { error => 'not signed in' }));
}

# The raw body of a request: from $req->{body} if the caller supplied one (tests), else read from the
# CGI's STDIN using Content-Length, refusing before reading if it is over $max.
# -> ($body) or (undef, $reason)
sub raw_body {
  my ($req, $max) = @_;
  return length($req->{body}) > $max ? (undef, 'too large') : ($req->{body}) if defined $req->{body};
  return read_body($req->{body_fh} || \*STDIN, $req->{content_length}, $max);
}

# A JSON object from a POST body. The Content-Type check doubles as CSRF protection: a cross-site
# form cannot send application/json, and a cross-site fetch() that does is stopped by the CORS preflight.
# -> ($data) or (undef, $error_response)
sub json_body {
  my ($cfg, $req) = @_;
  return (undef, json_resp(400, { error => 'expected application/json' }))
    unless ($req->{content_type} || '') =~ m{^application/json\s*(?:;|$)}i;
  my ($raw, $why) = raw_body($req, 6 * $cfg->{max_code_bytes} + 1024);   # JSON escaping can make code up to 6x longer
  return (undef, json_resp($why eq 'too large' ? 413 : 400, { error => $why })) unless defined $raw;
  my $data = eval { $JSON->decode($raw) };
  return (undef, json_resp(400, { error => 'invalid JSON' })) unless ref $data eq 'HASH';
  return ($data);
}

# Validates a week number and returns its state.
# -> ($week, $state) or (undef, undef, $error_response). Weeks that haven't opened are 404.
sub resolve_week {
  my ($cfg, $param) = @_;
  my $week = parse_week($param);
  return (undef, undef, json_resp(400, { error => 'bad week' })) unless defined $week;
  my $state = week_state($cfg, $week, now($cfg));
  return (undef, undef, json_resp(404, { error => 'no such week' })) if $state eq 'future';
  return ($week, $state);
}

sub problem_dir { return sprintf('%s/%03d', $_[0]{problems_dir}, $_[1]) }

# problem.md = optional "---" frontmatter (title, tags) + Markdown statement; cases.json = {"cases":[...]}.
# -> { title, tags, statement, cases } or undef
sub load_problem {
  my ($cfg, $week) = @_;
  my $dir = problem_dir($cfg, $week);
  open(my $fh, '<:raw', "$dir/problem.md") or return undef;
  local $/;
  my $bytes = <$fh>;
  close $fh;
  my $md = eval { Encode::decode('UTF-8', $bytes, Encode::FB_CROAK) };
  return undef unless defined $md;

  my %meta;
  if ($md =~ s/\A---\r?\n(.*?)\r?\n---\r?\n//s) {
    for my $line (split /\r?\n/, $1) {
      $meta{$1} = $2 if $line =~ /^(\w+):\s*(.*?)\s*$/;
    }
  }
  $md =~ s/\A(?:\r?\n)+//;
  my @tags = defined $meta{tags} && $meta{tags} =~ /^\[(.*)\]$/ ? grep { length } split(/\s*,\s*/, $1) : ();
  my $cases = read_json("$dir/cases.json");
  return undef unless $cases && ref $cases->{cases} eq 'ARRAY';
  return { title => (length($meta{title} || '') ? $meta{title} : "Week $week"), tags => \@tags, statement => $md, cases => $cases->{cases} };
}

sub week_dir { return sprintf('%s/submissions/%03d', $_[0]{data_dir}, $_[1]) }
sub best_path { return week_dir($_[0], $_[1]) . "/$_[2].json" }
sub draft_path { return week_dir($_[0], $_[1]) . "/$_[2].draft.json" }
sub lock_path { return week_dir($_[0], $_[1]) . "/$_[2].lock" }

# Every solution that became the user's best, oldest first. The last one is the current best.
# Files written before revisions were kept only know the best itself.
sub revisions_of {
  my ($best) = @_;
  return $best->{revisions} if ref $best->{revisions} eq 'ARRAY' && @{ $best->{revisions} };
  return [ { map { $_ => $best->{$_} } qw(code bytes submitted_at) } ];
}

# Every user's best solution for a week, best first (fewest bytes, then earliest).
# People whose account is gone are left out. -> [{ uid, name, bytes, submitted_at, code, revisions }]
sub week_entries {
  my ($cfg, $week) = @_;
  my @entries;
  for my $file (list_dir(week_dir($cfg, $week))) {
    next unless $file =~ /^([0-9a-f]{40})\.json$/;
    my $uid = $1;
    my $best = read_json(best_path($cfg, $week, $uid)) or next;
    my $account = read_json(account_path($cfg, $uid)) or next;
    push @entries, { uid => $uid, name => display_name($account), bytes => 0 + $best->{bytes},
      submitted_at => 0 + $best->{submitted_at}, code => $best->{code}, revisions => revisions_of($best) };
  }
  return [ sort { $a->{bytes} <=> $b->{bytes} || $a->{submitted_at} <=> $b->{submitted_at} || $a->{uid} cmp $b->{uid} } @entries ];
}

sub rank_of {
  my ($entries, $uid) = @_;
  for my $i (0 .. $#$entries) {
    return $i + 1 if $entries->[$i]{uid} eq $uid;
  }
  return undef;
}

sub h_current {
  my ($cfg, $req) = @_;
  my $now = now($cfg);
  my $week = current_week($cfg, $now);
  my $problem = $week >= 0 ? load_problem($cfg, $week) : undef;
  return json_resp(200, { week => ($week >= 0 ? $week : undef), title => undef, state => 'none' }) unless $problem;
  return json_resp(200, {
    week => $week, title => $problem->{title}, tags => $problem->{tags}, state => week_state($cfg, $week, $now),
    opens_at => week_event_epoch($cfg, $week, 'open'), closes_at => week_event_epoch($cfg, $week, 'reveal'),
    max_code_bytes => 0 + $cfg->{max_code_bytes},
  });
}

sub h_problem {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return $deny unless $session;
  my ($week, $state, $err) = resolve_week($cfg, $req->{query}{week});
  return $err if $err;
  my $problem = load_problem($cfg, $week) or return json_resp(404, { error => 'no problem that week' });
  return json_resp(200, { %$problem, week => $week, state => $state,
    closes_at => week_event_epoch($cfg, $week, 'reveal'), max_code_bytes => 0 + $cfg->{max_code_bytes} });
}

# The caller's own draft and best solution for a week.
sub h_entry {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return $deny unless $session;
  my ($week, $state, $err) = resolve_week($cfg, $req->{query}{week});
  return $err if $err;
  my $uid = user_id($session->{sub});
  my $best = read_json(best_path($cfg, $week, $uid));
  my $draft = read_json(draft_path($cfg, $week, $uid));
  my ($rank, $total);
  if ($best) {
    my $entries = week_entries($cfg, $week);
    ($rank, $total) = (rank_of($entries, $uid), scalar @$entries);
    $best = { %$best, rank => $rank, total => $total };
    delete $best->{revisions};   # shown on the leaderboard once the week is revealed
  }
  return json_resp(200, { week => $week, state => $state, draft => $draft, best => $best });
}

# Shared by draft and submit: a signed-in user, a JSON body, an open week with a problem, and a string `code`.
# -> ($session, $week, $code) or (undef, undef, undef, $error_response)
sub code_request {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return (undef, undef, undef, $deny) unless $session;
  my ($body, $bad) = json_body($cfg, $req);
  return (undef, undef, undef, $bad) unless $body;
  my ($week, $state, $err) = resolve_week($cfg, $body->{week});
  return (undef, undef, undef, $err) if $err;
  return (undef, undef, undef, json_resp(403, { error => 'this week is closed' })) unless $state eq 'open';
  return (undef, undef, undef, json_resp(404, { error => 'no problem that week' })) unless -f problem_dir($cfg, $week) . '/problem.md';
  my $code = $body->{code};
  return (undef, undef, undef, json_resp(400, { error => 'code must be a string' })) if !defined $code || ref $code;
  return ($session, $week, $code);
}

sub too_big { return json_resp(413, { error => "code is over the $_[0]{max_code_bytes} byte limit" }) }

# Saves work in progress. Any code is fine (it doesn't have to pass), and only its owner ever sees it.
sub h_draft {
  my ($cfg, $req) = @_;
  my ($session, $week, $code, $err) = code_request($cfg, $req);
  return $err if $err;
  return too_big($cfg) if utf8_length($code) > $cfg->{max_code_bytes};
  my $uid = user_id($session->{sub});
  ensure_dir(week_dir($cfg, $week));
  write_json_atomic(draft_path($cfg, $week, $uid), { code => $code, saved_at => now($cfg) });
  return json_resp(200, { saved => JSON::PP::true });
}

# The browser only enables Submit once every case passes; the server can't re-run the code,
# so it records the claim. A submission replaces the user's best only if it is shorter,
# and each new best is also added to `revisions`, so the reveal can show how they got there.
sub h_submit {
  my ($cfg, $req) = @_;
  my ($session, $week, $code, $err) = code_request($cfg, $req);
  return $err if $err;
  $code = js_trim($code);
  return json_resp(400, { error => 'code is empty' }) unless length $code;
  my $bytes = utf8_length($code);
  return too_big($cfg) if $bytes > $cfg->{max_code_bytes};

  my $uid = user_id($session->{sub});
  get_account($cfg, $session);   # make sure there is a name to show
  ensure_dir(week_dir($cfg, $week));
  my $now = now($cfg);
  my ($improved, $best_bytes) = with_lock(lock_path($cfg, $week, $uid), sub {
    my $best = read_json(best_path($cfg, $week, $uid));
    my $better = !$best || $bytes < $best->{bytes};
    if ($better) {
      my $new = { code => $code, bytes => $bytes, submitted_at => $now };
      my @revisions = ($best ? @{ revisions_of($best) } : (), $new);
      write_json_atomic(best_path($cfg, $week, $uid), { %$new, revisions => \@revisions });
    }
    write_json_atomic(draft_path($cfg, $week, $uid), { code => $code, saved_at => $now });
    return ($better ? 1 : 0, $better ? $bytes : $best->{bytes});
  });
  my $entries = week_entries($cfg, $week);
  return json_resp(200, { improved => ($improved ? JSON::PP::true : JSON::PP::false), bytes => $bytes,
    best_bytes => $best_bytes, rank => rank_of($entries, $uid), total => scalar @$entries });
}

# Public. Rows carry a display name and score only. Code is added for signed-in callers once the
# week is revealed, and always for the caller's own row (also returned separately as `mine`).
# `revisions` are added for signed-in callers once the week is revealed.
sub h_leaderboard {
  my ($cfg, $req) = @_;
  my $now = now($cfg);
  my $param = $req->{query}{week};
  if (!defined $param) {
    my $current = current_week($cfg, $now);
    return json_resp(404, { error => 'no such week' }) if $current < 0;
    $param = $current;
  }
  my ($week, $state, $err) = resolve_week($cfg, $param);
  return $err if $err;

  my $session = load_session($cfg, $req);
  my $me = $session ? user_id($session->{sub}) : '';
  my $limit = defined $req->{query}{limit} && $req->{query}{limit} =~ /^\d+$/ && $req->{query}{limit} > 0 ? $req->{query}{limit} : 100;
  $limit = 200 if $limit > 200;

  my $entries = week_entries($cfg, $week);
  my @rows;
  my $mine;
  for my $i (0 .. $#$entries) {
    my $entry = $entries->[$i];
    my $is_mine = $session && $entry->{uid} eq $me;
    my $row = { rank => $i + 1, name => $entry->{name}, bytes => $entry->{bytes}, submitted_at => $entry->{submitted_at} };
    $row->{code} = $entry->{code} if $session && ($state eq 'revealed' || $is_mine);
    $row->{revisions} = $entry->{revisions} if $session && $state eq 'revealed';
    $row->{mine} = JSON::PP::true if $is_mine;
    $mine = $row if $is_mine;
    push @rows, $row if $i < $limit;
  }
  return json_resp(200, { week => $week, state => $state, total => scalar @$entries, entries => \@rows, mine => $mine });
}

# Public: every finished week that has a problem, newest first, with its winner.
sub h_archive {
  my ($cfg, $req) = @_;
  my $now = now($cfg);
  my @weeks;
  for my $week (reverse 0 .. current_week($cfg, $now)) {
    next unless week_state($cfg, $week, $now) eq 'revealed';
    my $problem = load_problem($cfg, $week) or next;
    my $entries = week_entries($cfg, $week);
    push @weeks, { week => $week, title => $problem->{title}, tags => $problem->{tags}, entries => scalar @$entries,
      winner => @$entries ? { name => $entries->[0]{name}, bytes => $entries->[0]{bytes} } : undef };
  }
  return json_resp(200, { weeks => \@weeks });
}

# --- Account endpoints --------------------------------------------------------

sub h_account {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return $deny unless $session;
  my ($account) = get_account($cfg, $session);
  return json_resp(200, { email => $account->{email}, google_name => $account->{google_name},
    handle => $account->{handle}, display_name => display_name($account) });
}

# {handle: "..."} sets the public handle; an empty one goes back to the Google name.
sub h_account_set {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return $deny unless $session;
  my ($body, $bad) = json_body($cfg, $req);
  return $bad unless $body;
  return json_resp(400, { error => 'handle must be a string' }) if !defined $body->{handle} || ref $body->{handle};
  my $handle = js_trim($body->{handle});
  return json_resp(400, { error => 'handle must be 30 characters or fewer' }) if length($handle) > 30;
  return json_resp(400, { error => 'handle has characters that are not allowed' }) if $handle =~ /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/;

  my ($account, $uid) = get_account($cfg, $session);
  my $result = with_lock(accounts_lock($cfg), sub {
    if (length $handle) {
      for my $file (list_dir("$cfg->{data_dir}/accounts")) {
        next unless $file =~ /^([0-9a-f]{40})\.json$/ && $1 ne $uid;
        my $other = read_json("$cfg->{data_dir}/accounts/$file") or next;
        return json_resp(409, { error => 'that name is already taken' }) if fc(display_name($other)) eq fc($handle);
      }
    }
    my $fresh = read_json(account_path($cfg, $uid)) || $account;
    if (length $handle) { $fresh->{handle} = $handle } else { delete $fresh->{handle} }
    write_json_atomic(account_path($cfg, $uid), $fresh);
    return json_resp(200, { handle => $fresh->{handle}, display_name => display_name($fresh) });
  });
  return $result;
}

# Removes everything stored about one account: the account file, all drafts and bests in every week,
# and every session for it. The account file goes last so a half-finished delete can be retried.
sub delete_user_data {
  my ($cfg, $uid, $sub) = @_;
  for my $week (list_dir("$cfg->{data_dir}/submissions")) {
    next unless $week =~ /^\d+$/;
    my $dir = "$cfg->{data_dir}/submissions/$week";
    unlink "$dir/$uid.json", "$dir/$uid.draft.json", "$dir/$uid.lock";
  }
  my $sessions = "$cfg->{data_dir}/sessions";
  for my $file (list_dir($sessions)) {
    my $session = read_json("$sessions/$file");
    unlink "$sessions/$file" if $session && defined $session->{sub} && $session->{sub} eq $sub;
  }
  with_lock(accounts_lock($cfg), sub { unlink account_path($cfg, $uid) });
}

# {confirm_email: "..."} must match the signed-in email. There is no undo.
sub h_account_delete {
  my ($cfg, $req) = @_;
  my ($session, $deny) = require_session($cfg, $req);
  return $deny unless $session;
  my ($body, $bad) = json_body($cfg, $req);
  return $bad unless $body;
  my $confirm = defined $body->{confirm_email} && !ref $body->{confirm_email} ? lc js_trim($body->{confirm_email}) : '';
  return json_resp(400, { error => 'type your email address to confirm' }) unless length $confirm && $confirm eq lc $session->{email};
  delete_user_data($cfg, user_id($session->{sub}), $session->{sub});
  return json_resp(200, { deleted => JSON::PP::true }, clear_cookie('golf_session', $cfg->{base_path}));
}

# --- Deploy webhook -----------------------------------------------------------
# GitHub calls this on every push. A request is trusted only if its X-Hub-Signature-256 is the HMAC-SHA256
# of the raw body under webhook_secret. A push to deploy_branch makes the checkout at deploy_dir match
# origin; anything else is acknowledged and ignored. Whoever holds the secret can replace this site's code.

my $MAX_WEBHOOK_BODY = 10 * 1024 * 1024;

# Runs git with its output going to $log. -> true if it exited 0 (false if it failed or timed out)
sub git {
  my ($cfg, $log, @args) = @_;
  my $pid = fork();
  die "cannot fork: $!\n" unless defined $pid;
  if (!$pid) {
    open(STDIN, '<', '/dev/null');
    open(STDOUT, '>&', $log);
    open(STDERR, '>&', $log);
    $ENV{HOME} = $cfg->{data_dir};   # don't read the web user's own git config
    $ENV{GIT_TERMINAL_PROMPT} = '0';
    delete @ENV{qw(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE)};
    exec($cfg->{git}, @args) or do { print STDERR "cannot run $cfg->{git}: $!\n"; _exit(127) };
  }
  my $finished = eval {
    local $SIG{ALRM} = sub { die "timeout\n" };
    alarm $cfg->{git_timeout};
    waitpid($pid, 0);
    alarm 0;
    1;
  };
  if (!$finished) {
    kill 'TERM', $pid;
    waitpid($pid, 0);
    print $log "git " . join(' ', @args[0 .. 2]) . " timed out after $cfg->{git_timeout}s\n";
    return 0;
  }
  return $? == 0;
}

# Makes the checkout match origin/<deploy_branch>. One deploy at a time. Everything git says goes to
# data/deploy.log, never to the HTTP response. -> short commit id, or undef on failure
sub deploy {
  my ($cfg, $note) = @_;
  my $branch = $cfg->{deploy_branch};
  ensure_dir($cfg->{data_dir});
  return with_lock("$cfg->{data_dir}/deploy.lock", sub {
    open(my $log, '>>', "$cfg->{data_dir}/deploy.log") or die "cannot write deploy.log: $!\n";
    select((select($log), $| = 1)[0]);
    print $log '[' . gmtime(time) . " UTC] deploying $note\n";
    my $dir = $cfg->{deploy_dir};
    if (!-d "$dir/.git") {
      print $log "$dir is not a git checkout; refusing to touch it\n";
      return undef;
    }
    my $ref = "refs/remotes/origin/$branch";
    # deploy_dir comes from our own config, so tell git it is safe even when another user owns it
    # (git 2.35.2+ refuses otherwise, and only reads this setting from global or command-line config).
    my @in_repo = ('-c', "safe.directory=$dir", '-C', $dir);
    git($cfg, $log, @in_repo, 'fetch', '--quiet', 'origin', "+refs/heads/$branch:$ref") or return undef;
    git($cfg, $log, @in_repo, 'reset', '--hard', '--quiet', $ref) or return undef;
    my $sha = do {
      local $ENV{HOME} = $cfg->{data_dir};
      open(my $fh, '-|', $cfg->{git}, @in_repo, 'rev-parse', '--short', 'HEAD') or return undef;
      my $line = <$fh>;
      close $fh;
      defined $line ? $line =~ s/\s+\z//r : undef;
    };
    print $log "deployed " . (defined $sha ? $sha : '?') . "\n";
    return $sha;
  });
}

sub h_webhook {
  my ($cfg, $req) = @_;
  my $secret = $cfg->{webhook_secret};
  return json_resp(404, { error => 'not found' }) unless defined $secret && length $secret;

  if ($cfg->{deploy_branch} !~ m{\A\w[\w./-]*\z} || $cfg->{deploy_branch} =~ /\.\./) {
    warn "golf.pl: deploy_branch '$cfg->{deploy_branch}' is not a plain branch name\n";
    return json_resp(500, { error => 'server misconfigured' });
  }
  my ($raw, $why) = raw_body($req, $MAX_WEBHOOK_BODY);
  return json_resp($why eq 'too large' ? 413 : 400, { error => $why }) unless defined $raw;
  my $given = $req->{headers}{'x-hub-signature-256'};
  return json_resp(400, { error => 'bad signature' })
    unless defined $given && safe_eq($given, 'sha256=' . hmac_sha256_hex($raw, $secret));

  my $event = $req->{headers}{'x-github-event'} || '';
  return json_resp(200, { ok => JSON::PP::true, message => 'pong' }) if $event eq 'ping';
  return json_resp(200, { ignored => 'event' }) unless $event eq 'push';
  my $push = eval { $JSON->decode($raw) };
  return json_resp(400, { error => 'send the payload as application/json' }) unless ref $push eq 'HASH';
  return json_resp(200, { ignored => 'branch' })
    unless defined $push->{ref} && $push->{ref} eq "refs/heads/$cfg->{deploy_branch}" && !is_true($push->{deleted});

  my $after = defined $push->{after} && $push->{after} =~ /\A[0-9a-f]{40}\z/ ? substr($push->{after}, 0, 10) : 'unknown commit';
  my $sha = deploy($cfg, "push $after to $cfg->{deploy_branch}");
  return json_resp(500, { error => 'deploy failed' }) unless defined $sha;
  return json_resp(200, { deployed => $sha });
}

# --- Routing ------------------------------------------------------------------

my %ROUTES = (
  login => { GET => \&h_login },
  callback => { GET => \&h_callback },
  logout => { GET => \&h_logout },
  me => { GET => \&h_me },
  current => { GET => \&h_current },
  problem => { GET => \&h_problem },
  entry => { GET => \&h_entry },
  draft => { POST => \&h_draft },
  submit => { POST => \&h_submit },
  leaderboard => { GET => \&h_leaderboard },
  archive => { GET => \&h_archive },
  account => { GET => \&h_account, POST => \&h_account_set },
  'account/delete' => { POST => \&h_account_delete },
  webhook => { POST => \&h_webhook },
);

# $req: { method, path, query => {}, cookies => {}, headers => { lowercase-name => value }, content_type,
#         content_length, body_fh | body }  ->  response hashref
sub handle {
  my ($cfg, $req) = @_;
  (my $name = $req->{path}) =~ s{^/}{};
  my $methods = $ROUTES{$name} or return json_resp(404, { error => 'not found' });
  my $handler = $methods->{ $req->{method} }
    or return json_resp(405, { error => 'method not allowed' }, 'Allow: ' . join(', ', sort keys %$methods));
  return $handler->($cfg, $req);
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
    headers => { map { (my $name = lc substr($_, 5)) =~ tr/_/-/; ($name => $ENV{$_}) } grep { /^HTTP_/ } keys %ENV },
    content_type => $ENV{CONTENT_TYPE},
    content_length => $ENV{CONTENT_LENGTH},
    body_fh => \*STDIN,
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
