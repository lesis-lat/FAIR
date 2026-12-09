#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use English qw(-no_match_vars);
use File::Spec;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(
  load_cache
  load_graph
  new_graph
  graph_add_edge
  graph_add_node
  graph_get_node
  graph_get_edge
  graph_has_node
  graph_has_edge
  save_cache
);
use FAIR::Graph qw(explore_users update_graph_node);
use FAIR::Test::Directory;
use FAIR::Test::Output;

our $VERSION = '0.1.0';

Readonly my $FOLLOWERS     => 50;
Readonly my $FOLLOWING     => 7;
Readonly my $HOUR          => 3600;
Readonly my $TTL_HOURS     => 2;
Readonly my $POSTS_TTL     => 3;
Readonly my $LIMIT         => 4;
Readonly my $THIRD_VISIT   => 3;
Readonly my $TWO_KEYS      => 2;
Readonly my $LONG_AGO      => 1_000;
Readonly my $FAR_FUTURE    => 9_999_999_999;
Readonly my $DEEP          => 3;
Readonly my $TWO_RELATIONS => 2;

plan tests => 25;

my $workspace = FAIR::Test::Directory -> new();
my %profiles;
my %posts;
my @profile_calls;
my @posts_calls;
my $explorations = 0;

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

sub raw_profile {
    my ($username, %extra) = @_;

    return {
        username       => $username,
        fullName       => ucfirst $username,
        followersCount => $FOLLOWERS,
        followsCount   => $FOLLOWING,
        %extra,
    };
}

sub fresh_profile {
    my (%extra) = @_;

    return {
        full_name    => 'Cached',
        followers    => $FOLLOWERS,
        following    => $FOLLOWING,
        account_type => 'Public',
        latest_posts => [],
        cache_meta   => {profile_cached_at => time, posts_cached_at => time},
        %extra,
    };
}

sub says {
    my ($text, $expected, $label) = @_;

    my $found = index($text, $expected) >= 0;
    if (!$found) {
        diag $text;
    }
    return ok($found, $label);
}

sub explore {
    my (%args) = @_;

    @profile_calls = ();
    @posts_calls   = ();
    $explorations  = $explorations + 1;

    no warnings 'once';
    local *FAIR::Graph::fetch_profile = sub {
        my ($username, $key) = @_;

        push @profile_calls, "$username:$key";
        my $answer = $profiles{"$username:$key"} // $profiles{$username};
        if (ref $answer eq 'CODE') {
            return $answer ->();
        }
        return $answer;
    };
    local *FAIR::Graph::fetch_posts = sub {
        my ($username, $key, $limit) = @_;

        push @posts_calls, "$username:$limit";
        return $posts{$username} // [];
    };

    my $graph = $args{graph} // new_graph();
    my %call  = (
        username   => 'alice',
        api_keys   => ['key1'],
        cache      => {},
        cache_path => path_for("cache-$explorations.json"),
        graph      => $graph,
        %{$args{options} || {}},
    );
    my $run = FAIR::Test::Output -> capture(sub { explore_users(%call) });
    $run -> {graph} = $graph;
    $run -> {cache} = $call{cache};
    return $run;
}

subtest 'a node is created once and counted afterwards' => sub {
    plan tests => 3;

    my $graph = new_graph();
    update_graph_node($graph, 'alice');
    is_deeply(
        graph_get_node($graph, 'alice'),
        {count => 1, full_name => 'alice', followers => 0, following => 0},
        'a new node gets neutral attributes'
    );

    update_graph_node($graph, 'alice', full_name => 'Ignored');
    is(graph_get_node($graph, 'alice') -> {count}, 2, 'a revisit counts');

    graph_add_node($graph, 'bob', {});
    update_graph_node($graph, 'bob');
    is(graph_get_node($graph, 'bob') -> {count},
        2, 'a node without a count starts from one');
};

subtest 'a fetched profile is cached with its posts' => sub {
    plan tests => 9;

    %profiles = (alice => raw_profile('alice'));
    %posts    = (alice => [{post_id => 'p1', mentions => []}]);
    my $graph_path = path_for('alice-graph.json');
    my $run        = explore(
        options => {
            graph_path        => $graph_path,
            posts_limit       => $LIMIT,
            profile_ttl_hours => $TTL_HOURS,
            posts_ttl_hours   => $POSTS_TTL,
            cache_path        => path_for('fetched.json'),
        }
    );
    my $cached = $run    -> {cache}{alice};
    my $meta   = $cached -> {cache_meta};

    is_deeply(\@posts_calls, ["alice:$LIMIT"], 'the posts limit is passed');
    is($cached -> {latest_posts}[0]{post_id}, 'p1', 'the posts are kept');
    is($meta   -> {last_source}, 'api',             'the source is recorded');
    is(
        $meta -> {profile_expires_at} - $meta -> {profile_cached_at},
        $TTL_HOURS * $HOUR,
        'the profile expiry follows its lifetime'
    );
    is(
        $meta -> {posts_expires_at} - $meta -> {posts_cached_at},
        $POSTS_TTL * $HOUR,
        'the posts expiry follows their lifetime'
    );
    ok(exists load_cache(path_for('fetched.json')) -> {alice},
        'the cache reached disk');
    ok(-e $graph_path, 'a graph snapshot was saved');
    is(graph_get_node($run -> {graph}, 'alice') -> {followers},
        $FOLLOWERS, 'the node has the followers');
    like(
        $run -> {output},
        qr/Fetching\sprofile\salice\swith\skey\s1\/1/xms,
        'the fetch is announced'
    );
};

subtest 'a profile without a lifetime has no expiry' => sub {
    plan tests => 3;

    %profiles = (alice => raw_profile('alice'));
    %posts    = ();
    my $run  = explore();
    my $meta = $run -> {cache}{alice}{cache_meta};

    ok(!exists $meta -> {profile_expires_at}, 'the profile never expires');
    ok(!exists $meta -> {posts_expires_at},   'the posts never expire');
    ok(exists $meta  -> {posts_cached_at},    'the posts are stamped');
};

subtest 'a private profile is cached without posts' => sub {
    plan tests => 4;

    %profiles = (alice => raw_profile('alice', private => 1));
    my $run = explore();

    is_deeply(\@posts_calls, [], 'no posts are requested');
    ok(!exists $run -> {cache}{alice}{latest_posts}, 'no posts are kept');
    ok(!exists $run -> {cache}{alice}{cache_meta}{posts_cached_at},
        'no posts stamp is written');
    ok(
        !graph_has_node($run -> {graph}, 'alice'),
        'a private profile adds no node by itself'
    );
};

subtest 'the next key is tried after a failure' => sub {
    plan tests => 3;

    %profiles = (
        'alice:key1' => sub { croak "quota exceeded\n" },
        'alice:key2' => raw_profile('alice'),
    );
    my $run = explore(options => {api_keys => ['key1', 'key2', 'key3']});

    is_deeply(
        \@profile_calls,
        ['alice:key1', 'alice:key2'],
        'the third key is not needed'
    );
    ok(graph_has_node($run -> {graph}, 'alice'), 'the profile was used');
    unlike($run -> {output}, qr/WARN/xms, 'the early failure is forgiven');
};

subtest 'a profile that never arrives is reported' => sub {
    plan tests => 4;

    %profiles = (alice => sub { croak "network down\n" });
    my $run = explore();
    says(
        $run -> {output},
        '[WARN] Could not fetch profile for alice: network down',
        'the last error is shown'
    );
    is_deeply(
        graph_get_node($run -> {graph}, 'alice'),
        {count => 1, full_name => 'alice', followers => 0, following => 0},
        'the account still appears as a bare node'
    );

    %profiles = (alice => undef);
    $run      = explore(options => {api_keys => ['key1', 'key2']});
    says(
        $run -> {output},
        'No profile data returned for alice after 2 API key attempts'
          . ' (2 empty responses)',
        'empty answers are counted'
    );

    $run = explore(options => {api_keys => []});
    unlike($run -> {output}, qr/WARN/xms, 'without keys nothing is said');
};

subtest 'a snapshot that cannot be saved is only a warning' => sub {
    plan tests => 2;

    %profiles = (alice => raw_profile('alice'));
    my $run = explore(
        options => {
            graph_path =>
              File::Spec -> catfile($workspace, 'missing', 'graph.json'),
        }
    );

    like(
        $run -> {output},
        qr/\[WARN\]\sFailed\sto\ssave\sgraph\ssnapshot:\sCannot\swrite/xms,
        'the failure is reported'
    );
    ok(graph_has_node($run -> {graph}, 'alice'), 'the analysis went on');
};

subtest 'a cached profile is used and marked' => sub {
    plan tests => 4;

    my $profile = fresh_profile(cache_meta => undef);
    my $run =
      explore(options => {cache => {alice => $profile}, max_depth => 1});

    is_deeply(\@profile_calls, [], 'the API was not called');
    like(
        $run -> {output},
        qr/Using\scached\sprofile\salice/xms,
        'the cache use is announced'
    );
    is($profile -> {cache_meta}{last_source},
        'cache', 'the source is recorded');
    is(graph_get_node($run -> {graph}, 'alice') -> {following},
        $FOLLOWING, 'the cached counters are used');
};

subtest 'cached values that are missing get defaults' => sub {
    plan tests => 2;

    my $run = explore(
        options => {
            cache => {
                alice => {
                    cache_meta   => {profile_cached_at => time},
                    latest_posts => [],
                },
            },
        }
    );

    is_deeply(
        graph_get_node($run -> {graph}, 'alice'),
        {count => 1, full_name => 'alice', followers => 0, following => 0},
        'the node falls back to neutral values'
    );
    is_deeply(\@profile_calls, [], 'the API was not needed');
};

subtest 'a cached profile without posts stops the walk' => sub {
    plan tests => 3;

    my $run = explore(
        options => {
            cache => {
                alice => fresh_profile(
                    account_type => 'Private',
                    latest_posts => undef
                ),
                bob => fresh_profile(),
            },
        }
    );
    is_deeply(\@profile_calls, [], 'a private cached profile is enough');

    $run = explore(
        options => {cache => {alice => fresh_profile(latest_posts => undef)}}
    );
    ok(
        graph_has_node($run -> {graph}, 'alice'),
        'an empty post list is walked without relations'
    );

    my $profile = fresh_profile();
    delete $profile -> {latest_posts};
    $run = explore(
        options => {
            cache             => {alice => $profile},
            profile_ttl_hours => $TTL_HOURS,
        }
    );
    is_deeply(\@profile_calls, ['alice:key1'],
        'a public profile without posts is fetched again');
};

subtest 'relations in posts become edges and are explored' => sub {
    plan tests => 8;

    my $post = {
        post_id      => 'p9',
        mentions     => ['bob', q{}, undef, 'alice'],
        tagged_users => ['carol'],
        commenters   => ['bob'],
    };
    my $run = explore(
        options => {
            cache => {
                alice => fresh_profile(latest_posts => [$post]),
                bob   => fresh_profile(),
            },
            max_depth => 2,
        }
    );
    my $graph = $run -> {graph};
    my $edge  = graph_get_edge($graph, 'alice', 'bob');

    is($edge -> {weight}, $TWO_RELATIONS, 'a repeated relation is weighed');
    is_deeply(
        [map { $_ -> {type} } @{$edge -> {interactions}}],
        ['mention', 'comment'],
        'each interaction is kept'
    );
    is(graph_get_edge($graph, 'alice', 'carol') -> {interactions}[0]{type},
        'tag', 'a tag is an interaction');
    ok(!graph_has_edge($graph, 'alice', 'alice'), 'no edge to oneself');
    ok(!exists $graph -> {nodes}{q{}}, 'an empty relation is skipped');
    is_deeply(\@profile_calls, ['carol:key1'],
        'only the uncached relation is fetched');
    is(graph_get_node($graph, 'bob') -> {count},
        $THIRD_VISIT, 'every visit to bob is counted');
    is($edge -> {interactions}[0]{post_id}, 'p9', 'the post is recorded');
};

subtest 'the walk stops at the maximum depth' => sub {
    plan tests => 3;

    my $run = explore(
        options => {
            cache => {
                alice => fresh_profile(
                    latest_posts => [{post_id => 'p1', mentions => ['bob']}]
                ),
            },
            max_depth => 1,
        }
    );
    is_deeply(\@profile_calls, [], 'bob is beyond the depth');
    ok(graph_has_edge($run -> {graph}, 'alice', 'bob'),
        'bob is still linked');

    $run = explore(options => {depth => $DEEP, max_depth => 2});
    is_deeply([keys %{$run -> {graph}{nodes}}],
        [], 'a start beyond the depth does nothing');
};

subtest 'an explored profile is not visited twice' => sub {
    plan tests => 1;

    my $run = explore(options => {explored => {alice => 1}});
    is_deeply(\@profile_calls, [], 'nothing is fetched');
};

subtest 'the lifetime of a cached profile is honoured' => sub {
    plan tests => 6;

    my %cases = (
        'a zero lifetime always refetches' =>
          [fresh_profile(), {profile_ttl_hours => 0},],
        'a profile without a stamp is refetched' =>
          [fresh_profile(cache_meta => {}), {profile_ttl_hours => 1},],
        'an empty stamp is refetched' => [
            fresh_profile(cache_meta => {profile_cached_at => q{}}),
            {profile_ttl_hours => 1},
        ],
        'a stamp that is not a number is refetched' => [
            fresh_profile(cache_meta => {profile_cached_at => 'today'}),
            {profile_ttl_hours => 1},
        ],
        'an expired profile is refetched' => [
            fresh_profile(cache_meta => {profile_cached_at => $LONG_AGO}),
            {profile_ttl_hours => 1},
        ],
        'expired posts are refetched' => [
            fresh_profile(
                cache_meta => {
                    profile_cached_at => $FAR_FUTURE,
                    posts_cached_at   => $LONG_AGO,
                }
            ),
            {profile_ttl_hours => 1, posts_ttl_hours => 1},
        ],
    );

    %profiles = (alice => raw_profile('alice'));
    for my $label (sort keys %cases) {
        my ($profile, $options) = @{$cases{$label}};
        explore(
            options => {
                cache     => {alice => $profile},
                max_depth => 1,
                %{$options},
            }
        );
        is_deeply(\@profile_calls, ['alice:key1'], $label);
    }
};

subtest 'a fresh profile within its lifetime is kept' => sub {
    plan tests => 1;

    explore(
        options => {
            cache             => {alice => fresh_profile()},
            profile_ttl_hours => 1,
            posts_ttl_hours   => 1,
        }
    );
    is_deeply(\@profile_calls, [], 'nothing is fetched');
};

subtest 'a profile saved by another run is read from disk once' => sub {
    plan tests => 4;

    my $path = path_for('shared-cache.json');
    save_cache($path,
        {alice => fresh_profile(), bob => fresh_profile(full_name => 'Bob')});
    save_cache($path, {carol => fresh_profile()});

    my $cache = {};
    explore(options => {cache_path => $path, cache => $cache});
    is_deeply(\@profile_calls, [], 'the saved profile was used');
    is($cache -> {alice}{full_name}, 'Cached', 'it joined the cache');

    my $loads = 0;
    {
        no warnings 'once';
        local *FAIR::Graph::load_cache = sub {
            $loads = $loads + 1;
            return {};
        };
        explore(
            options => {
                username   => 'bob',
                cache_path => $path,
                cache      => {},
            }
        );
    }
    is($loads, 0, 'an unchanged file is not read again');

    %profiles = (dave => raw_profile('dave'));
    explore(options => {username => 'dave', cache_path => $path});
    is_deeply(\@profile_calls, ['dave:key1'],
        'a profile missing on disk is fetched');
};

subtest 'our own cache file is not read back' => sub {
    plan tests => 2;

    my $path  = path_for('own-cache.json');
    my $cache = {bob => fresh_profile()};
    save_cache($path, $cache);

    %profiles = (alice => raw_profile('alice'));
    my $run = explore(options => {cache_path => $path, cache => $cache});
    is_deeply(\@profile_calls, ['alice:key1'], 'the profile was fetched');

    my $stale = fresh_profile(cache_meta => {profile_cached_at => $LONG_AGO});
    save_cache(path_for('stale.json'), {alice => $stale});
    explore(
        options => {
            cache_path        => path_for('stale.json'),
            profile_ttl_hours => 1,
            api_keys          => ['key1', 'key2'],
        }
    );
    is(scalar @profile_calls, 1, 'a stale saved profile is refetched');
};

subtest 'an exploration needs only a profile, a graph and a cache path' =>
  sub {
    plan tests => 2;

    my $graph = new_graph();
    my $run   = FAIR::Test::Output -> capture(
        sub {
            explore_users(
                username   => 'alice',
                graph      => $graph,
                cache_path => path_for('minimal.json'),
            );
        }
    );

    is_deeply(
        graph_get_node($graph, 'alice'),
        {count => 1, full_name => 'alice', followers => 0, following => 0},
        'without keys the profile is a bare node'
    );
    is($run -> {output}, q{}, 'nothing is announced');
  };

subtest 'an undefined name falls back to the handle' => sub {
    plan tests => 1;

    my $graph = new_graph();
    update_graph_node(
        $graph, 'alice',
        full_name => undef,
        followers => undef
    );
    is_deeply(
        graph_get_node($graph, 'alice'),
        {count => 1, full_name => 'alice', followers => 0, following => 0},
        'the defaults apply'
    );
};

subtest 'an existing plain edge gains the interactions' => sub {
    plan tests => 2;

    my $graph = new_graph();
    $graph -> {nodes}{alice}      = {count => 1};
    $graph -> {nodes}{bob}        = {count => 1};
    $graph -> {edges}{alice}{bob} = {};

    explore(
        graph   => $graph,
        options => {
            cache => {
                alice => fresh_profile(
                    latest_posts => [{post_id => 'p1', mentions => ['bob']}],
                ),
            },
            max_depth => 1,
        }
    );
    my $edge = graph_get_edge($graph, 'alice', 'bob');

    is($edge -> {weight}, 2, 'a plain edge counts as one interaction');
    is_deeply(
        $edge -> {interactions},
        [{type => 'mention', post_id => 'p1'}],
        'the new interaction is recorded'
    );
};

subtest 'a changed cache file is read again' => sub {
    plan tests => 2;

    my $path = path_for('changing.json');
    save_cache($path, {alice => fresh_profile(full_name => 'First')});
    save_cache($path, {zed   => fresh_profile()});
    my $cache = {};
    explore(options => {cache_path => $path, cache => $cache});
    is($cache -> {alice}{full_name}, 'First', 'the first version is read');

    save_cache($path, {bob => fresh_profile(full_name => 'Second')});
    save_cache($path, {zed => fresh_profile(full_name => 'Zed again')});
    $cache = {};
    explore(
        options => {username => 'bob', cache_path => $path, cache => $cache});
    is($cache -> {bob}{full_name}, 'Second', 'the new version is read');
};

subtest 'zero and empty values are kept as given' => sub {
    plan tests => 4;

    my $graph = new_graph();
    update_graph_node($graph, 'alice', full_name => q{});
    is(graph_get_node($graph, 'alice') -> {full_name},
        q{}, 'an empty name is not replaced by the handle');

    graph_add_node($graph, 'bob', {count => 0});
    update_graph_node($graph, 'bob');
    is(graph_get_node($graph, 'bob') -> {count}, 1, 'a zero count grows');

    my $run = explore(
        options => {cache => {alice => fresh_profile(full_name => q{})}});
    is(graph_get_node($run -> {graph}, 'alice') -> {full_name},
        q{}, 'an empty cached name is kept');

    %profiles = (alice => raw_profile('alice'));
    explore(options => {posts_limit => 0});
    is_deeply(\@posts_calls, ['alice:0'], 'a zero posts limit is passed on');
};

subtest 'a zero depth is a real depth' => sub {
    plan tests => 2;

    my $run = explore(
        options => {cache => {alice => fresh_profile()}, max_depth => 0});
    ok(
        !graph_has_node($run -> {graph}, 'alice'),
        'a zero maximum explores nothing'
    );

    $run = explore(
        options => {
            cache     => {alice => fresh_profile()},
            depth     => 0,
            max_depth => 0,
        }
    );
    ok(
        graph_has_node($run -> {graph}, 'alice'),
        'a start at depth zero is within a zero maximum'
    );
};

subtest 'reusing a profile keeps its metadata and edge weights' => sub {
    plan tests => 2;

    my $profile =
      fresh_profile(latest_posts => [{post_id => 'p1', mentions => ['bob']}]);
    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob', {weight => 0});
    explore(
        graph   => $graph,
        options => {cache => {alice => $profile}, max_depth => 1}
    );

    ok(
        $profile -> {cache_meta}{profile_cached_at},
        'the stamps survive the cache mark'
    );
    is(graph_get_edge($graph, 'alice', 'bob') -> {weight},
        1, 'a zero weight grows by one');
};

subtest 'the exploration rejects arguments of the wrong shape' => sub {
    plan tests => 4;

    throws_ok { explore_users(username => 'alice', graph => new_graph()) }
    qr/Wrong\snumber\sof\sparameters/xms, 'a cache path is required';
    throws_ok {
        explore_users(
            username   => 'alice',
            graph      => new_graph(),
            cache_path => 'c.json',
            depth      => 'deep',
        );
    }
    qr/did\snot\spass\stype\sconstraint/xms, 'the depth is a number';
    throws_ok {
        explore_users(
            username   => 'alice',
            graph      => new_graph(),
            cache_path => 'c.json',
            colour     => 'red',
        );
    }
    qr/Unrecognized\sparameter/xms, 'unknown options are refused';
    throws_ok { update_graph_node(new_graph(), 'alice', followers => 'many') }
    qr/did\snot\spass\stype\sconstraint/xms, 'followers are counted';
};
