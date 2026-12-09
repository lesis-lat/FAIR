#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Readonly;
use Test::Exception;
use Test::More;
use Time::Piece;

use FAIR::Metrics qw(
  entropy
  temporal_entropy
  burstiness
  transform_burstiness
  fuzzy_low
  fuzzy_high
);

our $VERSION = '0.1.0';

Readonly my $SAMPLE_DAYS       => 3;
Readonly my $PERFECTLY_REGULAR => -1;
Readonly my $HALF              => 0.5;
Readonly my $UPPER_BOUND       => 10;
Readonly my $MIDPOINT          => 5;
Readonly my $SAMPLE_EPOCH      => 1_700_000_000;
Readonly my $QUARTER           => 0.25;
Readonly my $FOUR              => 4;
Readonly my $THREE_QUARTERS    => 0.75;

plan tests => 10;

sub at {
    my ($stamp) = @_;

    return Time::Piece -> strptime($stamp, '%Y-%m-%d %H:%M:%S');
}

subtest 'entropy measures character variety' => sub {
    plan tests => 5;

    is(entropy(undef), 0.0, 'an undefined text carries no entropy');
    is(entropy(q{}),   0.0, 'an empty text carries no entropy');
    is(entropy('aaaa'), 0.0,
        'a single repeated character carries no entropy');

    cmp_ok(entropy('ab'), '>', 0, 'two distinct characters carry entropy');
    cmp_ok(entropy('abcd'), '>', entropy('aabb'),
        'more variety means more entropy');
};

subtest 'temporal entropy measures spread across the hours' => sub {
    plan tests => 4;

    is(temporal_entropy(undef), 0.0, 'no timestamps means no entropy');
    is(temporal_entropy([]),    0.0, 'an empty list means no entropy');

    my @same_hour = map { at("2024-01-0$_ 10:00:00") } (1 .. $SAMPLE_DAYS);
    is(temporal_entropy(\@same_hour), 0.0, 'one hour means no spread');

    my @spread = (
        at('2024-01-01 01:00:00'),
        at('2024-01-01 09:00:00'),
        at('2024-01-01 17:00:00'),
    );
    cmp_ok(temporal_entropy(\@spread), '>', 0, 'distinct hours spread out');
};

subtest 'burstiness measures clustering' => sub {
    plan tests => 3;

    is(burstiness(undef), 0.0, 'no timestamps means no burstiness');
    is(burstiness([]),    0.0, 'an empty list means no burstiness');

    my @bursty = (
        at('2024-01-01 10:00:00'), at('2024-01-01 10:00:10'),
        at('2024-01-01 10:00:20'), at('2024-01-05 10:00:00'),
    );
    cmp_ok(burstiness(\@bursty), q{!=}, 0, 'a burst is detected');
};

subtest 'transform_burstiness maps the burst range onto regularity' => sub {
    plan tests => 4;

    is(transform_burstiness($PERFECTLY_REGULAR),
        1, 'a perfectly regular series scores one');
    is(transform_burstiness(1), 0, 'a maximally bursty series scores zero');
    is(transform_burstiness(0), $HALF,
        'the neutral value sits in the middle');

    cmp_ok(transform_burstiness($HALF),
        '<', transform_burstiness(0), 'more burst means a lower score');
};

subtest 'the fuzzy memberships mirror each other' => sub {
    plan tests => 6;

    is(fuzzy_low(0, 0, $UPPER_BOUND), 1, 'the lower bound is fully low');
    is(fuzzy_low($UPPER_BOUND, 0, $UPPER_BOUND),
        0, 'the upper bound is not low at all');
    is(fuzzy_low($MIDPOINT, 0, $UPPER_BOUND),
        $HALF, 'the midpoint is half low');

    is(fuzzy_high(0, 0, $UPPER_BOUND),
        0, 'the lower bound is not high at all');
    is(fuzzy_high($UPPER_BOUND, 0, $UPPER_BOUND),
        1, 'the upper bound is fully high');
    is(fuzzy_high($MIDPOINT, 0, $UPPER_BOUND),
        $HALF, 'the midpoint is half high');
};

subtest 'the metrics reject arguments of the wrong shape' => sub {
    plan tests => 3;

    throws_ok { entropy([1, 2]) }
    qr/did\snot\spass\stype\sconstraint/xms, 'entropy wants a string';

    throws_ok { temporal_entropy([$SAMPLE_EPOCH]) }
    qr/did\snot\spass\stype\sconstraint/xms,
      'temporal entropy wants Time::Piece values, not epochs';

    throws_ok { fuzzy_low('abc', 0, $UPPER_BOUND) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the fuzzy bounds want numbers';
};

subtest 'missing timestamps are skipped' => sub {
    plan tests => 4;

    is(temporal_entropy([undef, undef]), 0.0, 'only gaps means no entropy');
    is(
        temporal_entropy(
            [at('2024-01-01 01:00:00'), undef, at('2024-01-01 02:00:00')]
        ),
        1,
        'two hours around a gap carry one bit'
    );
    is(burstiness([at('2024-01-01 01:00:00'), undef]),
        0.0, 'one real timestamp has no burst');
    is(
        burstiness(
            [
                at('2024-01-01 01:00:00'), undef,
                at('2024-01-01 02:00:00'), at('2024-01-01 03:00:00'),
            ]
        ),
        $PERFECTLY_REGULAR,
        'the gap does not break the rhythm'
    );
};

subtest 'simultaneous posts have no burst' => sub {
    plan tests => 1;

    my $moment = at('2024-01-01 01:00:00');
    is(burstiness([$moment, $moment, $moment]),
        0.0, 'no gaps at all means no burst');
};

subtest 'the fuzzy memberships have default bounds' => sub {
    plan tests => 4;

    is(fuzzy_low($QUARTER), $HALF,         'low is measured up to one half');
    is(fuzzy_low($PERFECTLY_REGULAR), 1,   'below zero is fully low');
    is(fuzzy_high($THREE_QUARTERS), $HALF, 'high is measured from one half');
    is(fuzzy_high(2),               1,     'above one is fully high');
};

subtest 'the fuzzy memberships honour a lower bound above zero' => sub {
    plan tests => 2;

    is(fuzzy_low($SAMPLE_DAYS, 2, $FOUR),
        $HALF, 'the middle of two and four is half low');
    is(fuzzy_high($SAMPLE_DAYS, 2, $FOUR),
        $HALF, 'the middle of two and four is half high');
};
