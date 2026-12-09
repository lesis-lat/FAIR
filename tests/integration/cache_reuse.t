#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use File::Spec;
use Readonly;
use Test::More;

use FAIR::Cache qw(
  load_cache
  merge_cache_entries
  new_graph
  graph_get_node
  save_cache
);
use FAIR::Graph qw(explore_users);
use FAIR::Test::Directory;

our $VERSION = '0.1.0';

Readonly my $OLD_EPOCH   => 1;
Readonly my $NEWER_EPOCH => 2;
Readonly my $FOLLOWERS   => 42;

plan tests => 6;

my $workspace = FAIR::Test::Directory -> new();
my $api_calls = 0;

{
    no warnings 'redefine';    ## no critic (TestingAndDebugging::ProhibitNoWarnings)
    *FAIR::Graph::fetch_profile = sub {
        $api_calls = $api_calls + 1;
        return;
    };
}

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

sub cached_profile {
    my ($cached_at) = @_;

    return {
        full_name    => 'Alice Cached',
        followers    => $FOLLOWERS,
        following    => 1,
        latest_posts => [],
        cache_meta   => {
            profile_cached_at => $cached_at,
            posts_cached_at   => $cached_at,
        },
    };
}

sub explore {
    my (%args) = @_;

    $api_calls = 0;
    my $graph = new_graph(directed => 1);
    explore_users(
        username   => 'alice',
        api_keys   => ['test-key'],
        cache      => $args{cache},
        cache_path => $args{cache_path},
        graph      => $graph,
        max_depth  => 1,
        %{$args{options} || {}},
    );

    return $graph;
}

subtest 'an old cached profile is used without calling the API' => sub {
    plan tests => 2;

    my $graph = explore(
        cache      => {alice => cached_profile($OLD_EPOCH)},
        cache_path => path_for('old.json'),
    );

    is($api_calls, 0, 'the API was not called');
    is(graph_get_node($graph, 'alice') -> {followers},
        $FOLLOWERS, 'the cached followers were used');
};

subtest 'a profile saved by another run is picked up from disk' => sub {
    plan tests => 1;

    my $path = path_for('shared.json');
    save_cache($path, {alice => cached_profile($OLD_EPOCH)});
    explore(cache => {}, cache_path => $path);

    is($api_calls, 0, 'the profile on disk spared the API call');
};

subtest 'no-cache still fetches' => sub {
    plan tests => 1;

    my $path = path_for('refresh.json');
    save_cache($path, {alice => cached_profile($OLD_EPOCH)});
    explore(
        cache      => {},
        cache_path => $path,
        options    => {reuse_saved_cache => 0},
    );

    is($api_calls, 1, 'the API was called');
};

subtest 'an explicit lifetime still expires old profiles' => sub {
    plan tests => 1;

    explore(
        cache      => {alice => cached_profile($OLD_EPOCH)},
        cache_path => path_for('ttl.json'),
        options    => {profile_ttl_hours => 1},
    );

    is($api_calls, 1, 'the expired profile was fetched again');
};

subtest 'saving keeps the profiles written by other runs' => sub {
    plan tests => 2;

    my $path = path_for('concurrent.json');
    save_cache($path, {alice => cached_profile($OLD_EPOCH)});
    save_cache($path, {bob   => cached_profile($OLD_EPOCH)});

    my $saved = load_cache($path);
    ok(exists $saved -> {alice}, 'the first run kept its profile');
    ok(exists $saved -> {bob},   'the second run added its profile');
};

subtest 'the newest copy of a profile wins a merge' => sub {
    plan tests => 2;

    my $older = cached_profile($OLD_EPOCH);
    my $newer = cached_profile($NEWER_EPOCH);

    is(
        merge_cache_entries({alice => $newer}, {alice => $older}) -> {alice},
        $newer,
        'a stale copy in memory does not replace a newer one'
    );
    is(
        merge_cache_entries({alice => $older}, {alice => $newer}) -> {alice},
        $newer,
        'a newer copy in memory replaces the saved one'
    );
};
