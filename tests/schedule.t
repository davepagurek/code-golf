#!/usr/bin/perl
# Week numbering and open/reveal times, including the DST changes in Toronto.
use strict;
use warnings;
use FindBin;
use Test::More;
use Time::Local qw(timegm);

require "$FindBin::Bin/../api/golf.pl";

my $cfg = {
  timezone => 'America/Toronto',
  epoch_monday => '2026-12-07',
  open => { weekday => 'Mon', time => '00:00' },
  reveal => { weekday => 'Fri', time => '16:00' },
};

sub utc { my ($y, $m, $d, $h, $mi) = @_; return timegm(0, $mi, $h, $d, $m - 1, $y) }
sub week { Golf::current_week($cfg, $_[0]) }
sub state { Golf::week_state($cfg, $_[0], $_[1]) }
sub opens { Golf::week_event_epoch($cfg, $_[0], 'open') }
sub reveals { Golf::week_event_epoch($cfg, $_[0], 'reveal') }

# Week 0 is in winter time (EST, UTC-5).
is(opens(0), utc(2026, 12, 7, 5, 0), 'week 0 opens Mon 00:00 EST');
is(reveals(0), utc(2026, 12, 11, 21, 0), 'week 0 reveals Fri 16:00 EST');
is(opens(1), utc(2026, 12, 14, 5, 0), 'week 1 opens a week later');

is(week(opens(0) - 1), -1, 'one second before week 0: no week yet');
is(week(opens(0)), 0, 'week 0 at the moment it opens');
is(state(0, opens(0) - 1), 'future', 'week 0 is future before it opens');
is(state(0, opens(0)), 'open', 'week 0 is open when it opens');
is(state(0, reveals(0) - 1), 'open', 'still open one second before reveal');
is(state(0, reveals(0)), 'revealed', 'revealed at 16:00 Friday');
is(week(utc(2026, 12, 14, 4, 59)), 0, 'Sunday 23:59 is still week 0');
is(state(0, utc(2026, 12, 14, 4, 59)), 'revealed', 'weekend shows the finished week');
is(week(utc(2026, 12, 14, 5, 0)), 1, 'Monday 00:00 starts week 1');
is(state(1, utc(2026, 12, 14, 5, 0)), 'open', 'week 1 open');
is(state(2, utc(2026, 12, 14, 5, 0)), 'future', 'week 2 is future during week 1');
is(state(5, utc(2026, 12, 14, 5, 0)), 'future', 'week 5 is future during week 1');
is(state(-1, utc(2026, 12, 14, 5, 0)), 'future', 'negative week is never served');

# Spring forward is Sun 2027-03-14: week 13 opens in EST, week 14 in EDT (UTC-4).
is(opens(13), utc(2027, 3, 8, 5, 0), 'week 13 opens 00:00 EST');
is(opens(14), utc(2027, 3, 15, 4, 0), 'week 14 opens 00:00 EDT, 6 days 23 hours later');
is(reveals(13), utc(2027, 3, 12, 21, 0), 'week 13 reveals 16:00 EST');
is(reveals(14), utc(2027, 3, 19, 20, 0), 'week 14 reveals 16:00 EDT');
is(week(utc(2027, 3, 14, 12, 0)), 13, 'the DST Sunday is still week 13');
is(week(utc(2027, 3, 15, 3, 59)), 13, 'Mon 03:59Z (Sun 23:59 EDT) is week 13');
is(week(utc(2027, 3, 15, 4, 0)), 14, 'Mon 00:00 EDT is week 14');

# Fall back is Sun 2027-11-07: week 47 opens in EDT, week 48 in EST.
is(opens(47), utc(2027, 11, 1, 4, 0), 'week 47 opens 00:00 EDT');
is(opens(48), utc(2027, 11, 8, 5, 0), 'week 48 opens 00:00 EST, 7 days 1 hour later');
is(week(utc(2027, 11, 8, 4, 59)), 47, 'Sun 23:59 EST is still week 47');
is(week(utc(2027, 11, 8, 5, 0)), 48, 'Mon 00:00 EST is week 48');

# An open time that isn't midnight.
{
  my $late = { %$cfg, open => { weekday => 'Mon', time => '09:00' } };
  is(Golf::current_week($late, utc(2026, 12, 7, 10, 0)), -1, 'Mon 05:00 EST is before a 09:00 opening');
  is(Golf::current_week($late, utc(2026, 12, 7, 14, 0)), 0, 'Mon 09:00 EST opens week 0');
}

is(Golf::parse_week('7'), 7, 'parse_week accepts digits');
is(Golf::parse_week('0003'), 3, 'parse_week accepts leading zeros');
is(Golf::parse_week($_), undef, "parse_week rejects '$_'") for ('', '-1', '1.5', 'abc', '12345', '../1', '1 ');
is(Golf::parse_week(undef), undef, 'parse_week rejects undef');

done_testing;
