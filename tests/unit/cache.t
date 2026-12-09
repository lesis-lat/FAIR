#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use English qw(-no_match_vars);
use File::Spec;
use JSON::PP;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(
  load_cache
  save_cache
  merge_cache_entries
  cache_is_own_write
  new_graph
  save_graph
  load_graph
  graph_nodes
  graph_edges
  graph_has_node
  graph_add_node
  graph_get_node
  graph_has_edge
  graph_add_edge
  graph_get_edge
  graph_successors
  graph_predecessors
  graph_neighbors
  graph_degree
  graph_subgraph
  graph_merge
  graph_shortest_path
  graph_shared_neighbors
);
use FAIR::Test::Directory;

our $VERSION = '0.1.0';

Readonly my $OLD_EPOCH    => 100;
Readonly my $NEW_EPOCH    => 200;
Readonly my $NEWEST_EPOCH => 300;
Readonly my $COUNT_SUM    => 5;
Readonly my $THREE        => 3;
Readonly my $WEIGHT_SUM   => 4;
Readonly my $LARGE_GRAPH  => 200;

plan tests => 27;

my $workspace = FAIR::Test::Directory -> new();

sub path_for {
    my ($name) = @_;

    return File::Spec -> catfile($workspace, $name);
}

sub write_raw {
    my ($name, $content) = @_;

    my $path = path_for($name);
    open my $handle, '>', $path or croak "cannot write $path: $OS_ERROR";
    print {$handle} $content;
    close $handle or croak "cannot close $path: $OS_ERROR";
    return $path;
}

sub read_json {
    my ($path) = @_;

    open my $handle, '<', $path or croak "cannot read $path: $OS_ERROR";
    local $INPUT_RECORD_SEPARATOR = undef;
    my $content = <$handle>;
    close $handle or croak "cannot close $path: $OS_ERROR";
    return JSON::PP -> new -> decode($content);
}

sub stamped {
    my (%meta) = @_;

    return {full_name => 'Someone', cache_meta => {%meta}};
}

subtest 'a cache that cannot be read is empty' => sub {
    plan tests => 4;

    is_deeply(load_cache(), {}, 'no path is an empty cache');
    is_deeply(load_cache(write_raw('empty.json', q{})),
        {}, 'an empty file is an empty cache');
    is_deeply(load_cache(write_raw('broken.json', '{not json')),
        {}, 'a broken file is an empty cache');
    is_deeply(load_cache(write_raw('list.json', '[1,2]')),
        {}, 'a file without a mapping is an empty cache');
};

subtest 'a cache remembers what it wrote itself' => sub {
    plan tests => 5;

    my $path  = path_for('own.json');
    my $cache = {alice => {full_name => 'Alice'}};

    is(cache_is_own_write($path, $cache), 0, 'nothing was written yet');

    save_cache($path, $cache);
    is(cache_is_own_write($path, $cache), 1, 'the write is recognised');
    is(cache_is_own_write($path, {%{$cache}}),
        0, 'another hash is not the one written');

    write_raw('own.json', '{"bob":{"full_name":"Bob, written elsewhere"}}');
    is(cache_is_own_write($path, $cache),
        0, 'a file changed by someone else is not ours');

    unlink $path or croak "cannot remove $path: $OS_ERROR";
    is(cache_is_own_write($path, $cache), 0, 'a removed file is not ours');
};

subtest 'saving again keeps what was saved before' => sub {
    plan tests => 3;

    my $path  = path_for('again.json');
    my $cache = {alice => {full_name => 'Alice'}};

    save_cache($path, $cache);
    delete $cache -> {alice};
    $cache -> {bob} = {full_name => 'Bob'};
    save_cache($path, $cache);

    my $saved = load_cache($path);
    ok(exists $saved  -> {bob}, 'the new profile is saved');
    ok(!exists $saved -> {alice},
        'a profile dropped from our own copy is not resurrected');

    write_raw('again.json', '{"carol":{"full_name":"Carol"}}');
    save_cache($path, $cache);
    ok(
        exists load_cache($path) -> {carol},
        'a profile written by another run is kept'
    );
};

subtest 'a later cache in the same run keeps the earlier profiles' => sub {
    plan tests => 1;

    my $path = path_for('sequential.json');
    for my $username ('alice', 'bob', 'carol') {
        my $cache = {$username => {full_name => ucfirst $username}};
        save_cache($path, $cache);
    }

    is_deeply(
        [sort keys %{load_cache($path)}],
        ['alice', 'bob', 'carol'],
        'a new cache is never taken for a freed one at the same address'
    );
};

subtest 'a newer profile on disk makes the next save read it again' => sub {
    plan tests => 3;

    my $path  = path_for('newer-on-disk.json');
    my $newer = {alice => stamped(profile_cached_at => $NEW_EPOCH)};
    save_cache($path, $newer);

    my $older = {
        alice => stamped(profile_cached_at => $OLD_EPOCH),
        ghost => undef,
    };
    save_cache($path, $older);

    is(cache_is_own_write($path, $older),
        0, 'the file holds a profile we do not');
    is(load_cache($path) -> {alice}{cache_meta}{profile_cached_at},
        $NEW_EPOCH, 'the newer profile stayed on disk');

    my $empty = {ghost => undef};
    save_cache(path_for('ghost.json'), $empty);
    is(cache_is_own_write(path_for('ghost.json'), $empty),
        1, 'an empty entry can be ours');
};

subtest 'the newest copy of a profile wins a merge' => sub {
    plan tests => 6;

    my $older  = stamped(profile_cached_at => $OLD_EPOCH);
    my $newer  = stamped(posts_cached_at   => $NEW_EPOCH);
    my $newest = stamped(
        profile_cached_at => $NEWEST_EPOCH,
        posts_cached_at   => $OLD_EPOCH
    );

    is(merge_cache_entries({}, {alice => $older}) -> {alice},
        $older, 'a new profile is added');
    is(
        merge_cache_entries({alice => $newer}, {alice => $older}) -> {alice},
        $newer,
        'the posts stamp counts as well'
    );
    is(
        merge_cache_entries({alice => $newest}, {alice => $newer}) -> {alice},
        $newest,
        'the latest stamp of an entry decides'
    );
    is(
        merge_cache_entries({alice => $older}, {alice => $older}) -> {alice},
        $older,
        'a tie keeps the current copy'
    );

    my $unstamped = {full_name => 'Plain'};
    is(
        merge_cache_entries({alice => 'junk'}, {alice => $unstamped})
          -> {alice},
        $unstamped,
        'an entry that is not a profile never wins'
    );
    is(
        merge_cache_entries({alice => stamped(profile_cached_at => 'soon')},
            {alice => $unstamped}) -> {alice},
        $unstamped,
        'a stamp that is not a number is ignored'
    );
};

subtest 'a stamp kept outside the metadata is ignored' => sub {
    plan tests => 1;

    my $current = {full_name => 'Current'};
    is(
        merge_cache_entries({alice => {cache_meta => 'yesterday'}},
            {alice => $current}) -> {alice},
        $current,
        'metadata that is not a mapping counts as no stamp'
    );
};

subtest 'a new graph knows its direction' => sub {
    plan tests => 5;

    is(new_graph() -> {directed}, 1, 'a graph is directed by default');
    is(new_graph(directed => 0) -> {directed}, 0, 'it can be undirected');
    is(new_graph(directed => undef) -> {directed},
        0, 'an undefined direction is undirected');
    is(new_graph(directed => JSON::PP::true) -> {directed},
        1, 'a JSON true is directed');
    throws_ok { new_graph(directed => 'sideways') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the direction is a flag';
};

subtest 'an undirected graph mirrors its edges' => sub {
    plan tests => 4;

    my $graph = new_graph(directed => 0);
    graph_add_edge($graph, 'alice', 'bob', {weight => 1});
    graph_add_edge($graph, 'alice', 'bob', {kind   => 'tag'});

    ok(graph_has_edge($graph, 'bob', 'alice'), 'the reverse edge exists');
    is_deeply(
        graph_get_edge($graph, 'bob', 'alice'),
        {weight => 1, kind => 'tag'},
        'the reverse edge holds the same attributes'
    );
    ok(graph_has_node($graph, 'bob'), 'the target became a node');
    is_deeply([graph_successors($graph, 'carol')],
        [], 'an unknown node has no successors');
};

subtest 'a node keeps the attributes added to it' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_node($graph, 'alice', {full_name => 'Alice'});
    graph_add_node($graph, 'alice', {followers => 2});
    graph_add_node($graph, 'alice', undef);

    is_deeply(
        graph_get_node($graph, 'alice'),
        {full_name => 'Alice', followers => 2},
        'attributes accumulate'
    );
    is(graph_degree($graph, 'alice'), 0, 'a lonely node has no degree');
};

subtest 'a saved graph is plain JSON' => sub {
    plan tests => 4;

    my $path = path_for('plain-graph.json');
    save_graph($path);
    my $payload = read_json($path);

    ok(
        JSON::PP::is_bool($payload -> {directed}),
        'the direction is a JSON boolean'
    );
    ok($payload -> {directed}, 'an absent graph is saved as directed');
    is_deeply(
        [$payload -> {nodes}, $payload -> {edges}],
        [[],                  []],
        'it holds nothing'
    );

    save_graph($path, new_graph(directed => 0));
    ok(!read_json($path) -> {directed}, 'an undirected graph says so');
};

subtest 'values JSON cannot hold are written as text' => sub {
    plan tests => 3;

    my $path  = path_for('coerced-graph.json');
    my $graph = new_graph();
    my $code  = sub { return 1 };
    $graph -> {nodes}{alice} = {callback => $code, missing => undef};
    $graph -> {nodes}{bob}   = undef;
    $graph -> {edges}{alice} = {bob => undef};
    $graph -> {edges}{carol} = undef;

    save_graph($path, $graph);
    my $payload = read_json($path);
    my %nodes =
      map { ($_ -> {id} => $_ -> {attributes}) } @{$payload -> {nodes}};

    like($nodes{alice}{callback}, qr/\ACODE/xms, 'the code is stringified');
    is($nodes{alice}{missing}, q{}, 'an undefined value becomes empty');
    is_deeply($payload -> {edges}[0]{attributes},
        {}, 'missing edge attributes are written as empty');
};

subtest 'a graph file that cannot be read gives a fresh graph' => sub {
    plan tests => 4;

    for my $case (
        ['no path',       undef],
        ['a broken file', write_raw('broken-graph.json', '{oops')],
        ['a list',        write_raw('list-graph.json',   '[{"id":"alice"}]')],
        ['a missing file', path_for('absent-graph.json')],
      )
    {
        my ($label, $path) = @{$case};
        my $graph = load_graph($path);
        is_deeply($graph, new_graph(directed => 1), "$label is ignored");
    }
};

subtest 'a damaged graph file keeps what makes sense' => sub {
    plan tests => 5;

    my $path = write_raw(
        'damaged-graph.json',
        JSON::PP -> new -> encode(
            {
                directed => JSON::PP::false,
                nodes    => [
                    {id => 'alice', attributes => {full_name => 'Alice'}},
                    {id => 'bob',   attributes => 'not a mapping'},
                    {id         => q{}},
                    {attributes => {}},
                    'not a node',
                ],
                edges => [
                    {source => 'alice', target => 'carol'},
                    {
                        source     => 'bob',
                        target     => 'alice',
                        attributes => {weight => 2},
                    },
                    {source => 'dave'},
                    {source => 'frank', target => 'gina'},
                    {target => 'erin'},
                    'not an edge',
                ],
            }
        )
    );
    my $graph = load_graph($path);

    is($graph -> {directed}, 0, 'the direction is read');
    is_deeply(
        [sort(graph_nodes($graph))],
        ['alice', 'bob', 'carol', 'frank', 'gina'],
        'only nodes with an id or an edge are kept'
    );
    is_deeply(graph_get_node($graph, 'bob'),
        {}, 'attributes that are not a mapping are dropped');
    is(graph_get_edge($graph, 'carol', 'alice') -> {weight},
        undef, 'the mirrored edge has no attributes');
    is(graph_get_edge($graph, 'alice', 'bob') -> {weight},
        2, 'an undirected edge is mirrored with its attributes');
};

subtest 'node and edge lists that are not lists are ignored' => sub {
    plan tests => 1;

    my $path = write_raw('odd-graph.json',
        '{"directed":true,"nodes":{"alice":{}},"edges":"none"}');

    is_deeply(
        load_graph($path),
        new_graph(directed => 1),
        'nothing is read from the wrong shapes'
    );
};

subtest 'edges without targets are skipped while listing' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob');
    $graph -> {edges}{ghost} = undef;

    is(scalar(my @edges = graph_edges($graph)), 1, 'one real edge');
    is_deeply([graph_predecessors($graph, 'bob')],
        ['alice'], 'the predecessors skip the empty entry');
};

subtest 'a subgraph copies only what is allowed' => sub {
    plan tests => 5;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob',   {weight => 2});
    graph_add_edge($graph, 'alice', 'carol', {weight => 1});
    graph_add_edge($graph, 'dave',  'alice');
    $graph -> {nodes}{bob}         = undef;
    $graph -> {edges}{bob}         = undef;
    $graph -> {edges}{alice}{erin} = undef;
    $graph -> {nodes}{erin}        = {};

    my $subgraph = graph_subgraph($graph, ['alice', 'bob', 'erin', 'nobody']);

    is_deeply(
        [sort(graph_nodes($subgraph))],
        ['alice', 'bob', 'erin'],
        'unknown nodes are not invented'
    );
    is_deeply(graph_get_node($subgraph, 'bob'),
        {}, 'missing attributes become empty');
    ok(graph_has_edge($subgraph,  'alice', 'bob'), 'an allowed edge stays');
    ok(!graph_has_edge($subgraph, 'alice', 'carol'),
        'an edge to an excluded node goes');
    is_deeply(graph_get_edge($subgraph, 'alice', 'erin'),
        {}, 'an edge without attributes is copied empty');
};

subtest 'merging graphs adds up what they share' => sub {
    plan tests => 7;

    my $base = new_graph();
    graph_add_node($base, 'alice',
        {count => 2, full_name => q{}, city => 'Lisbon'});
    graph_add_node($base, 'bob', {count => undef, city => undef});
    $base -> {nodes}{carol} = undef;
    graph_add_edge($base, 'alice', 'bob',
        {weight => 1, interactions => [{type => 'tag'}]});
    graph_add_edge($base, 'bob', 'alice');
    $base -> {edges}{bob}{alice} = undef;

    my $extra = new_graph();
    graph_add_node($extra, 'alice',
        {count => $THREE, full_name => 'Alice', city => 'Porto', age => 1});
    graph_add_node($extra, 'bob',   {count     => undef, city => 'Faro'});
    graph_add_node($extra, 'carol', {full_name => 'Carol'});
    graph_add_edge($extra, 'alice', 'bob',
        {weight => $THREE, interactions => [{type => 'comment'}]});
    graph_add_edge($extra, 'bob', 'alice');
    $extra -> {edges}{bob}{alice} = undef;

    my $merged = graph_merge($base, $extra);
    my $alice  = graph_get_node($merged, 'alice');

    is($alice -> {count},     $COUNT_SUM, 'the counts add up');
    is($alice -> {full_name}, 'Alice',    'an empty name is filled in');
    is($alice -> {city},      'Lisbon',   'a known value is kept');
    is($alice -> {age},       1,          'a new attribute is added');
    is_deeply(
        [@{graph_get_node($merged, 'bob')}{qw(count city)}],
        [0, 'Faro'],
        'missing counts add up to nothing and a missing value is filled'
    );
    is_deeply(
        graph_get_edge($merged, 'alice', 'bob'),
        {
            weight       => $WEIGHT_SUM,
            interactions => [{type => 'tag'}, {type => 'comment'}],
        },
        'the edge weights and interactions add up'
    );
    is_deeply(
        graph_get_edge($merged, 'bob', 'alice'),
        {weight => 0, interactions => []},
        'empty edges merge into an empty edge'
    );
};

subtest 'an undirected side makes the merge undirected' => sub {
    plan tests => 3;

    is(graph_merge(new_graph(), new_graph()) -> {directed},
        1, 'two directed graphs stay directed');
    is(graph_merge(new_graph(directed => 0), new_graph()) -> {directed},
        0, 'the left side can undirect it');
    is(graph_merge(new_graph(), new_graph(directed => 0)) -> {directed},
        0, 'the right side can undirect it');
};

subtest 'the shortest path ignores direction' => sub {
    plan tests => 6;

    my $graph = new_graph();
    graph_add_edge($graph, 'bob',   'alice');
    graph_add_edge($graph, 'bob',   'carol');
    graph_add_edge($graph, 'carol', 'dave');
    graph_add_edge($graph, 'alice', 'dave');
    graph_add_node($graph, 'lonely');

    is_deeply(
        graph_shortest_path($graph, 'alice', 'carol'),
        ['alice', 'bob', 'carol'],
        'the path walks edges backwards'
    );
    is_deeply(graph_shortest_path($graph, 'alice', 'alice'),
        ['alice'], 'a node reaches itself');
    is_deeply(graph_shortest_path($graph, 'alice', 'nobody'),
        [], 'an unknown end has no path');
    is_deeply(graph_shortest_path($graph, 'nobody', 'alice'),
        [], 'an unknown start has no path');
    is_deeply(graph_shortest_path($graph, 'lonely', 'alice'),
        [], 'an isolated start has no path');
    is_deeply(graph_shortest_path($graph, 'alice', 'lonely'),
        [], 'an isolated end has no path');
};

subtest 'the shortest path skips empty edge lists' => sub {
    plan tests => 1;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob');
    $graph -> {edges}{ghost} = undef;

    is_deeply(
        graph_shortest_path($graph, 'bob', 'alice'),
        ['bob', 'alice'],
        'the path is still found'
    );
};

subtest 'shared neighbours are sorted and exclusive' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'zed');
    graph_add_edge($graph, 'alice', 'bob');
    graph_add_edge($graph, 'carol', 'zed');
    graph_add_edge($graph, 'bob',   'carol');
    graph_add_edge($graph, 'carol', 'erin');

    is_deeply(
        graph_shared_neighbors($graph, 'alice', 'carol'),
        ['bob', 'zed'],
        'both directions count'
    );
    is_deeply([sort(graph_neighbors($graph, 'erin'))],
        ['carol'], 'a leaf has one neighbour');
};

subtest 'the JSON codec falls back to the pure Perl one' => sub {
    plan tests => 2;

    local $INC{'Cpanel/JSON/XS.pm'} = undef;
    delete $INC{'Cpanel/JSON/XS.pm'};
    local @INC = (
        sub {
            my ($hook, $file) = @_;

            if ($file eq 'Cpanel/JSON/XS.pm') {
                croak 'not installed';
            }
            return;
        },
        @INC
    );

    my $codec = FAIR::Cache::_new_json_codec();    ## no critic (Subroutines::ProtectPrivateSubs)
    isa_ok($codec, 'JSON::PP');
    is($codec -> encode({a => 1}), '{"a":1}', 'the fallback encodes');
};

subtest 'files that cannot be written are reported' => sub {
    plan tests => 3;

    my $missing = File::Spec -> catfile($workspace, 'no-such-dir', 'x.json');

    throws_ok { save_cache($missing, {}) } qr/Cannot\slock/xms,
      'a cache in a missing directory cannot be locked';
    throws_ok { save_graph($missing, new_graph()) } qr/Cannot\swrite/xms,
      'a graph in a missing directory cannot be written';

    my $directory = path_for('occupied');
    mkdir $directory or croak "cannot create $directory: $OS_ERROR";
    write_raw(File::Spec -> catfile('occupied', 'inside'), 'x');
    throws_ok { load_cache($directory) } qr/Cannot\sclose/xms,
      'a directory cannot be read as a cache';
};

subtest 'a full disk is reported when the file is closed' => sub {
    if (!-w '/dev/full') {
        plan skip_all => 'this system has no /dev/full';
    }
    plan tests => 2;

    throws_ok { save_graph('/dev/full', new_graph()) }
    qr/Cannot\sclose/xms, 'the failed flush is not ignored';

    my $large = new_graph();
    for my $index (1 .. $LARGE_GRAPH) {
        graph_add_node($large, "node$index",
            {full_name => 'x' x $LARGE_GRAPH});
    }
    throws_ok { save_graph('/dev/full', $large) }
    qr/Cannot\swrite/xms, 'a failed write is not ignored';
};

subtest 'the cache helpers reject arguments of the wrong shape' => sub {
    plan tests => 4;

    throws_ok { save_cache(q{}, {}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a path is required';
    throws_ok { save_cache(path_for('x.json'), []) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the cache is a mapping';
    throws_ok { cache_is_own_write(path_for('x.json'), 'alice') }
    qr/did\snot\spass\stype\sconstraint/xms, 'only a mapping can be ours';
    throws_ok { merge_cache_entries({}, undef) }
    qr/did\snot\spass\stype\sconstraint/xms, 'both sides are mappings';
};

subtest 'the graph helpers reject arguments of the wrong shape' => sub {
    plan tests => 4;

    my $graph = new_graph();

    throws_ok { graph_add_edge($graph, 'alice', q{}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'an edge needs a target';
    throws_ok { graph_merge($graph, {}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'both sides are graphs';
    throws_ok { save_graph(path_for('y.json'), {nodes => {}}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'only graphs are saved';
    throws_ok { graph_shortest_path($graph, 'alice') }
    qr/Wrong\snumber\sof\sparameters/xms, 'a path needs two ends';
};
