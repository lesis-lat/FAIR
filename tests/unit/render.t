#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use Carp    qw(croak);
use Cwd     qw(getcwd);
use English qw(-no_match_vars);
use File::Spec;
use JSON::PP;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(new_graph graph_add_node graph_add_edge save_graph);
use FAIR::Test::Directory;
use FAIR::Visualization qw(
  generate_html
  generate_html_from_files
  render_html_document
);

our $VERSION = '0.1.0';

Readonly my $SMALLEST    => 3;
Readonly my $LARGEST     => 15;
Readonly my $MIDDLE      => 6;
Readonly my $MIDDLE_HITS => 4;
Readonly my $HEAVY       => 9;
Readonly my $WIDEST      => 5;
Readonly my $MANY        => 20;
Readonly my $SCORE       => 0.8;
Readonly my $FOLLOWERS   => 33;
Readonly my $FOLLOWING   => 44;
Readonly my $DEGREE      => 7;
Readonly my $THREE_TYPES => 3;
Readonly my $AT          => chr 64;

plan tests => 17;

my $workspace = FAIR::Test::Directory -> new();

sub payload_of {
    my ($html) = @_;

    my ($data) = $html =~ m{"application/json">(.*?)</script>}xms;
    return JSON::PP -> new -> decode($data);
}

sub render {
    my ($graph, $main_user, @options) = @_;

    return payload_of(
        render_html_document({graph => $graph}, $main_user, @options));
}

sub nodes_of {
    my ($payload) = @_;

    return {map { ($_ -> {id} => $_) } @{$payload -> {nodes}}};
}

sub star {
    my $graph = new_graph();
    graph_add_edge($graph, 'main',  'out');
    graph_add_edge($graph, 'in',    'main');
    graph_add_edge($graph, 'both',  'main');
    graph_add_edge($graph, 'main',  'both');
    graph_add_edge($graph, 'out',   'far');
    graph_add_edge($graph, 'other', 'far');
    return $graph;
}

subtest 'by default only the direct relations are drawn' => sub {
    plan tests => 4;

    my $nodes = nodes_of(render(star(), 'main'));

    is_deeply(
        [sort keys %{$nodes}],
        ['both', 'in', 'main', 'out'],
        'accounts further away are left out'
    );
    is($nodes -> {both}{interaction_type},
        'bidirectional', 'a mutual relation is bidirectional');
    is($nodes -> {in}{interaction_type},
        'outgoing', 'an account that points at main points out');
    is($nodes -> {out}{interaction_type},
        'incoming', 'an account main points at is pointed at');
};

subtest 'the whole graph can be drawn' => sub {
    plan tests => 2;

    my $nodes =
      nodes_of(render(star(), 'main', show_only_main_relations => 0));

    is(scalar keys %{$nodes}, $WIDEST + 1, 'every account is drawn');
    is($nodes -> {far}{interaction_type},
        'incoming', 'a far account is still typed');
};

subtest 'the suspicion view keeps the neighbourhood' => sub {
    plan tests => 3;

    my $payload = render(
        star(), 'main',
        show_only_main_relations => 0,
        suspicious_calc          => 1
    );

    is_deeply(
        [sort keys %{nodes_of($payload)}],
        ['both', 'in', 'main', 'out'],
        'only the neighbours of main are drawn'
    );
    ok($payload -> {suspicious_calc}, 'the page knows scores were computed');
    is($payload -> {title}, "Activity map for ${AT}main", 'main is named');
};

subtest 'an overlay draws every network' => sub {
    plan tests => 6;

    my $overlay = {
        seeds   => ['main', 'other'],
        pairs   => [{left => 'main', right => 'other', has_connection => 1}],
        bridges => [{id   => 'far',  sources => ['main', 'other']}],
    };
    my $payload = render(
        star(), 'main',
        overlay         => $overlay,
        suspicious_calc => 1
    );

    is(
        scalar @{$payload -> {nodes}},
        $WIDEST + 1,
        'the overlay ignores the suspicion filter'
    );
    is($payload -> {title}, "Overlay of ${AT}main, ${AT}other", 'both named');
    is($payload -> {file_base}, 'graph_main-vs-other', 'the file is named');
    is_deeply(
        $payload -> {overlay}{pairs}[0],
        {
            left             => 'main',
            right            => 'other',
            has_connection   => JSON::PP::true,
            is_direct        => JSON::PP::false,
            path             => [],
            path_length      => 0,
            shared_neighbors => [],
        },
        'a pair gets defaults'
    );
    is_deeply(
        $payload -> {overlay}{bridges}[0],
        {
            id      => 'far',
            sources => ['main', 'other'],
            is_seed => JSON::PP::false,
            degree  => 0,
        },
        'a bridge gets defaults'
    );
    is_deeply($payload -> {overlay}{seed_node_counts},
        {}, 'the counts default to nothing');
};

subtest 'an overlay can still be limited to main' => sub {
    plan tests => 3;

    my $payload = render(
        star(),
        'main',
        overlay => {
            seeds            => ['main', 'other'],
            seed_node_counts => {main => 1},
            bridges          => [{id => 'x', is_seed => 1, degree => 2}],
        },
        show_only_main_relations => 1
    );

    is(scalar @{$payload -> {nodes}}, $MIDDLE_HITS, 'the overlay is cut');
    is_deeply($payload -> {overlay}{pairs}, [], 'no pairs were given');
    is($payload -> {overlay}{bridges}[0]{degree}, 2, 'the degree is kept');
};

subtest 'an overlay without bridges lists none' => sub {
    plan tests => 1;

    my $payload = render(star(), 'main', overlay => {seeds => ['main', 'x']});
    is_deeply($payload -> {overlay}{bridges}, [], 'the bridges are empty');
};

subtest 'nodes without attributes fall back to the cache' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_node($graph, 'main');
    $graph -> {nodes}{bare} = undef;
    my $nodes = nodes_of(
        payload_of(
            render_html_document(
                {
                    graph => $graph,
                    cache => {bare => {followers => $FOLLOWERS}},
                },
                'main',
                show_only_main_relations => 0
            )
        )
    );

    is($nodes -> {bare}{followers}, $FOLLOWERS, 'the cache supplies it');
    is($nodes -> {main}{followers}, 0,          'nothing known is zero');
};

subtest 'a main profile missing from the graph is still drawn' => sub {
    plan tests => 2;

    my $payload = payload_of(
        render_html_document(
            {
                graph => new_graph(),
                cache => {
                    ghost => {
                        full_name => 'Ghost',
                        followers => $FOLLOWERS,
                        following => $FOLLOWING,
                    },
                },
            },
            'ghost'
        )
    );

    is_deeply(
        $payload -> {nodes},
        [
            {
                id               => 'ghost',
                full_name        => 'Ghost',
                size             => 8,
                interaction_type => 'none',
                followers        => $FOLLOWERS,
                following        => $FOLLOWING,
                suspicious_score => 0,
                sources          => [],
            },
        ],
        'the cached profile fills the lone node'
    );

    my $empty = render(new_graph(), 'nobody');
    is_deeply(
        [@{$empty -> {nodes}[0]}{qw(full_name followers following)}],
        [q{}, 0, 0],
        'an unknown profile is drawn with neutral values'
    );
};

subtest 'a node takes its details from the graph and the cache' => sub {
    plan tests => 6;

    my $graph = new_graph();
    graph_add_node($graph, 'main', {count => 1});
    graph_add_node($graph, 'big',  {count => $MANY, followers => 1});
    graph_add_node($graph, 'mid',  {count => $MIDDLE_HITS});
    graph_add_node($graph, 'lone', {count => 0});
    my $cache = {
        big => {
            full_name        => 'Big One',
            followers        => $FOLLOWERS,
            following        => $FOLLOWING,
            suspicious_score => {final_score => $SCORE},
            cache_meta       => {
                profile_cached_at => 1,
                posts_cached_at   => 2,
                last_source       => 'api',
            },
        },
        mid => {cache_meta => 'broken'},
    };
    my $nodes = nodes_of(
        payload_of(
            render_html_document(
                {graph => $graph, cache => $cache},
                'main',
                show_only_main_relations => 0
            )
        )
    );

    is($nodes -> {big}{size},  $LARGEST,  'a big account is capped');
    is($nodes -> {lone}{size}, $SMALLEST, 'a small account is floored');
    is($nodes -> {mid}{size},  $MIDDLE,   'others grow with their count');
    is_deeply(
        [@{$nodes -> {big}}{qw(full_name followers following)}],
        ['Big One', 1, $FOLLOWING],
        'the graph wins over the cache where both know'
    );
    is_deeply(
        [
            @{$nodes -> {big}}{
                qw(suspicious_score profile_cached_at posts_cached_at cache_source)
            }
        ],
        [$SCORE, 1, 2, 'api'],
        'the score and cache history are shown'
    );
    is_deeply(
        [@{$nodes -> {mid}}{qw(profile_cached_at cache_source)}],
        [q{}, q{}],
        'broken cache metadata is ignored'
    );
};

subtest 'links summarise their interactions' => sub {
    plan tests => 5;

    my $graph = new_graph();
    graph_add_edge(
        $graph, 'main', 'a',
        {
            weight       => $HEAVY,
            interactions => [
                {type => 'tag',     date      => '2024-01-01'},
                {type => 'comment', timestamp => '2024-03-01'},
                {
                    type       => 'comment',
                    created_at => q{},
                    taken_at   => '2024-02-01'
                },
                {type => 'tag'},
                {},
            ],
        }
    );
    graph_add_edge($graph, 'main', 'b', {interactions => [{type => 'z'}]});
    graph_add_edge($graph, 'main', 'c', {interactions => []});
    graph_add_edge($graph, 'main', 'd', {interactions => 'many'});

    my $payload = render($graph, 'main');
    my %links   = map { ($_ -> {target} => $_) } @{$payload -> {links}};

    is_deeply(
        [sort keys %links],
        ['a', 'b'],
        'links without interactions are hidden'
    );
    is($links{a}{width}, $WIDEST, 'the width is capped');
    is($links{a}{type},  'tag',   'a tie goes to the later name');
    is_deeply(
        [@{$links{a}}{qw(interaction_count last_interaction)}],
        [$WIDEST, '2024-03-01'],
        'the latest interaction is found'
    );
    is_deeply([$links{b}{width}, $links{b}{last_interaction}],
        [1, q{}], 'a link without weight or dates gets defaults');
};

subtest 'the dominant type is the most frequent one' => sub {
    plan tests => 2;

    my $graph = new_graph();
    graph_add_edge(
        $graph, 'main', 'a',
        {
            interactions => [
                {type => 'mention'},
                {type => 'comment'},
                {type => 'comment'},
                {type => 'zebra'},
            ],
        }
    );
    my $link = render($graph, 'main') -> {links}[0];

    is($link -> {type}, 'comment', 'the most frequent type wins');
    is(scalar keys %{$link -> {types}},
        $THREE_TYPES, 'every type is counted');
};

subtest 'the file base follows the output file' => sub {
    plan tests => 2;

    is(
        render(new_graph(), 'main', output_file => 'out/page.HTM')
          -> {file_base},
        'page',
        'the extension is dropped'
    );
    is(render(new_graph(), 'main', output_file => q{}) -> {file_base},
        'graph_main', 'an empty output file is ignored');
};

subtest 'the page is named after a valid handle' => sub {
    plan tests => 2;

    my $origin = getcwd();
    chdir $workspace or croak "cannot enter $workspace: $OS_ERROR";
    my $file =
      generate_html({graph => new_graph(), cache => {}}, 'alice.b_1');
    my $exists = -e File::Spec -> catfile($workspace, 'graph_alice.b_1.html');
    chdir $origin or croak "cannot return to $origin: $OS_ERROR";

    is($file, 'graph_alice.b_1.html', 'the default name uses the handle');
    ok($exists, 'the page was written');
};

subtest 'a page can be built from saved files' => sub {
    plan tests => 3;

    my $graph = new_graph();
    graph_add_edge($graph, 'alice', 'bob');
    my $graph_path = File::Spec -> catfile($workspace, 'saved.json');
    save_graph($graph_path, $graph);
    my $output = File::Spec -> catfile($workspace, 'saved.html');

    is(
        generate_html_from_files(
            $graph_path, File::Spec -> catfile($workspace, 'no-cache.json'),
            'alice',     output_file => $output
        ),
        $output,
        'the page path is returned'
    );
    ok(-s $output, 'the page has content');

    throws_ok {
        generate_html_from_files($graph_path, $graph_path, 'alice',
            colour => 'red')
    }
    qr/Unrecognized\sparameter/xms, 'unknown options are refused';
};

subtest 'a page that cannot be written is reported' => sub {
    plan tests => 2;

  SKIP: {
        if (!-w '/dev/full') {
            skip 'this system has no /dev/full', 1;
        }
        throws_ok {
            generate_html({graph => new_graph()},
                'alice', output_file => '/dev/full')
        }
        qr/Cannot\swrite/xms, 'a full disk is reported';
    }

    throws_ok {
        generate_html(
            {graph => new_graph()},
            'alice',
            output_file => File::Spec -> catfile($workspace, 'no', 'x.html')
        )
    }
    qr/Cannot\swrite/xms, 'the failure is explained';
};

subtest 'zero and empty values are drawn as given' => sub {
    plan tests => 6;

    my $graph = new_graph();
    graph_add_node($graph, 'main',
        {full_name => q{}, followers => 0, following => 0});
    graph_add_edge(
        $graph, 'main', 'a',
        {
            weight       => 0,
            interactions =>
              [{type => q{}, created_at => q{}, taken_at => '2024-02-01'},],
        }
    );
    my $payload = payload_of(
        render_html_document(
            {
                graph => $graph,
                cache => {
                    main => {
                        full_name => 'Cached',
                        followers => $FOLLOWERS,
                        following => $FOLLOWING,
                    },
                },
            },
            'main'
        )
    );
    my $main = nodes_of($payload) -> {main};
    my $link = $payload           -> {links}[0];

    is($main -> {full_name}, q{}, 'an empty name in the graph wins');
    is($main -> {followers}, 0,   'zero followers in the graph win');
    is($main -> {following}, 0,   'zero following in the graph wins');
    is($link -> {width},     0,   'a zero weight is drawn thin');
    is($link -> {type},      q{}, 'an empty type is kept');
    is($link -> {last_interaction},
        '2024-02-01', 'an empty date falls through to the next one');
};

subtest 'the renderers reject arguments of the wrong shape' => sub {
    plan tests => 5;

    my $bundle = {graph => new_graph()};

    throws_ok { render_html_document({}, 'alice') }
    qr/did\snot\spass\stype\sconstraint/xms, 'a bundle needs a graph';
    throws_ok { render_html_document($bundle, q{}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'main must be named';
    throws_ok { render_html_document($bundle, 'a', overlay => {pairs => []}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'an overlay names its seeds';
    throws_ok { render_html_document($bundle, 'a', suspicious_calc => 'yes') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the suspicion switch is a flag';
    throws_ok { generate_html($bundle, 'a', output_file => []) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the output file is a path';
};
