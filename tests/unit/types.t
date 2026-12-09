#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use JSON::PP;
use Readonly;
use Test::More;
use Time::Piece;

use FAIR::Types qw(
  ApiKeyList
  CliArguments
  Flag
  Hours
  OverlayReport
  PostsLimit
  NodeId
  NodeIdList
  SocialGraph
  SocialGraphBundle
  TimestampList
  Username
);

our $VERSION = '0.1.0';

Readonly my $SAMPLE_EPOCH => 1_700_000_000;
Readonly my $HALF_HOUR    => 0.5;

plan tests => 9;

subtest 'a social graph needs its three parts' => sub {
    plan tests => 5;

    ok(SocialGraph -> check({directed => 1, nodes => {}, edges => {}}),
        'an empty directed graph is valid');
    ok(!SocialGraph -> check({directed => 'up', nodes => {}, edges => {}}),
        'the direction is a flag');
    ok(
        !SocialGraph -> check({nodes => {}, edges => {}}),
        'a graph without a direction is refused'
    );
    ok(!SocialGraph -> check({directed => 1, nodes => [], edges => {}}),
        'the nodes must be keyed');
    ok(!SocialGraph -> check('not a graph'), 'a plain string is refused');
};

subtest 'a bundle wraps a graph with its cache' => sub {
    plan tests => 3;

    my $graph = {directed => 1, nodes => {}, edges => {}};

    ok(SocialGraphBundle -> check({graph => $graph, cache => {}}),
        'a graph with a cache is valid');
    ok(SocialGraphBundle -> check({graph => $graph}),
        'the cache is optional');
    ok(!SocialGraphBundle -> check({cache => {}}),
        'the graph itself is required');
};

subtest 'identifiers must carry something' => sub {
    plan tests => 4;

    ok(NodeId    -> check('alice'), 'a handle is a node id');
    ok(!NodeId   -> check(q{}),     'an empty node id is refused');
    ok(Username  -> check('alice'), 'a handle is a username');
    ok(!Username -> check(q{}),     'an empty username is refused');
};

subtest 'lists hold the right kind of member' => sub {
    plan tests => 4;

    ok(NodeIdList   -> check(['alice', 'bob']), 'a list of handles is valid');
    ok(!NodeIdList  -> check(['alice', q{}]),   'an empty member is refused');
    ok(CliArguments -> check(['--username', 'alice']),
        'a list of arguments is valid');
    ok(!CliArguments -> check('--username'), 'a bare string is refused');
};

subtest 'timestamps must be Time::Piece values' => sub {
    plan tests => 3;

    my $moment =
      Time::Piece -> strptime('2024-01-01 10:00:00', '%Y-%m-%d %H:%M:%S');

    ok(TimestampList -> check([$moment]), 'a Time::Piece list is valid');
    ok(TimestampList -> check([undef]),   'a missing timestamp is tolerated');
    ok(!TimestampList -> check([$SAMPLE_EPOCH]),
        'a raw epoch is refused because the metrics call methods on it');
};

subtest 'a flag is a plain or JSON boolean' => sub {
    plan tests => 5;

    ok(Flag  -> check(1),              'one is a flag');
    ok(Flag  -> check(q{}),            'an empty string is a flag');
    ok(Flag  -> check(JSON::PP::true), 'a JSON true is a flag');
    ok(!Flag -> check('yes'),          'a word is not a flag');
    ok(!Flag -> check(2),              'two is not a flag');
};

subtest 'counts and windows are numbers' => sub {
    plan tests => 4;

    ok(PostsLimit  -> check(2),          'a whole number is a limit');
    ok(!PostsLimit -> check($HALF_HOUR), 'half a post is not a limit');
    ok(Hours       -> check($HALF_HOUR), 'half an hour is a window');
    ok(!Hours      -> check('soon'),     'a word is not a window');
};

subtest 'API keys are a list of strings' => sub {
    plan tests => 2;

    ok(ApiKeyList  -> check(['a', 'b']), 'two keys are valid');
    ok(!ApiKeyList -> check({a => 1}),   'a mapping is refused');
};

subtest 'an overlay report names its seeds' => sub {
    plan tests => 4;

    ok(OverlayReport -> check({seeds => ['alice', 'bob']}),
        'the seeds alone are enough');
    ok(OverlayReport -> check({seeds => ['alice'], pairs => [{}]}),
        'pairs are mappings');
    ok(!OverlayReport -> check({pairs => []}), 'the seeds are required');
    ok(!OverlayReport -> check({seeds => ['alice'], bridges => 'none'}),
        'the bridges are a list');
};
