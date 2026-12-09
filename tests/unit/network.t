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
use HTTP::Tiny;
use JSON::PP;
use Readonly;
use Test::Exception;
use Test::More;

use FAIR::Cache qw(
  load_cache
  load_graph
  new_graph
  graph_add_node
  graph_add_edge
  save_cache
  save_graph
);
use FAIR::Network::Run;
use FAIR::Test::Apify;
use FAIR::Test::Directory;
use FAIR::Test::Output;
use FAIR::Storage qw(data_path);

our $VERSION = '0.1.0';

Readonly my $FOLLOWERS     => 21;
Readonly my $MANY_BRIDGES  => 12;
Readonly my $LISTED        => 10;
Readonly my $FOUR_PROFILES => 4;
Readonly my $AT            => chr 64;

plan tests => 19;

my $origin = getcwd();
my @requests;
my $home = workspace();

sub workspace {
    my $directory = FAIR::Test::Directory -> new();
    chdir $directory or croak "cannot enter $directory: $OS_ERROR";

    open my $handle, '>', 'keys.env' or croak "cannot write keys: $OS_ERROR";
    print {$handle} "test-token\n";
    close $handle or croak "cannot close keys: $OS_ERROR";

    return $directory;
}

sub leave {
    chdir $home or croak "cannot return to $home: $OS_ERROR";
    return;
}

sub fair {
    my (@arguments) = @_;

    @requests = ();
    no warnings 'once';
    local *HTTP::Tiny::post = FAIR::Test::Apify -> responder(
        profiles => {
            alice => {username => 'alice', followersCount => $FOLLOWERS},
            bob   => {username => 'bob'},
        },
        posts => {
            alice => [{id => 'p1', mentions => ['shared']}],
            bob   => [{id => 'p2', mentions => ['shared']}],
        },
        requests => \@requests,
    );

    my $run = FAIR::Test::Output -> capture(
        sub { return FAIR::Network::Run -> new([@arguments]) });
    $run -> {text} = join q{}, grep { defined } @{$run -> {result}};
    return $run;
}

sub says {
    my ($text, $expected, $label) = @_;

    my $found = index($text, $expected) >= 0;
    if (!$found) {
        diag $text;
    }
    return ok($found, $label);
}

sub save_profile_graph {
    my ($name, @edges) = @_;

    my $graph = new_graph();
    graph_add_node($graph, $name);
    for my $edge (@edges) {
        graph_add_edge($graph, @{$edge});
    }
    save_graph(data_path("graph_${name}.json"), $graph);
    return;
}

subtest 'the help is shown when asked or when nothing is asked' => sub {
    plan tests => 3;

    like(fair() -> {text}, qr/Core\sCommands/xms, 'no arguments');
    like(
        fair('--username', 'alice', '--help') -> {text},
        qr/--overlay\s<handle[|]all>/xms,
        'an explicit request'
    );
    like(
        fair('--help') -> {text},
        qr/perl\sfair[.]pl\s--overlay\sall/xms,
        'the examples are listed'
    );
};

subtest 'a single profile is analysed, scored and drawn' => sub {
    plan tests => 7;

    workspace();
    my $run = fair(
        '--username',        "${AT}alice",
        '--depth',           '1',
        '--posts',           '2',
        '--suspicious-calc', '--profile-ttl-hours',
        '1',                 '--posts-ttl-hours',
        '1',                 '--no-cache',
    );
    my $cache = load_cache('data/cache.json');

    like(
        $run -> {text},
        qr/Analyzing\sprofile\sset:\salice\s[(]depth=1,\sposts=2[)]/xms,
        'the plan is announced'
    );
    like(
        $run -> {text},
        qr/Graph\swritten\sto\sdata[\/]graph_alice[.]html/xms,
        'the page is announced'
    );
    like(
        $run -> {text},
        qr/Analysis\ssaved\sto\sdata[\/]graph_alice[.]json/xms,
        'the analysis is announced'
    );
    my @chunks = split /\n(?=[{])/xms, $run -> {text};
    is(JSON::PP -> new -> decode(pop @chunks) -> {followers},
        $FOLLOWERS, 'the profile is printed last');
    ok(exists $cache -> {alice}{cache_meta}{profile_expires_at},
        'the profile window was passed on');
    ok(-e 'data/graph_alice.html', 'the page exists');
    like($requests[0]{url}, qr/token=test-token\z/xms,
        'the local test key was used');
    leave();
};

subtest 'a profile that cannot be drawn is reported' => sub {
    plan tests => 2;

    workspace();
    no warnings 'once';
    local *FAIR::Component::Visualization::Render::new = sub { return 0 };
    my $run = fair('--username', 'nobody', '--depth', '1');

    like(
        $run -> {text},
        qr/Failed\sto\sgenerate\sHTML\sgraph/xms,
        'the failure is reported'
    );
    unlike($run -> {text},
        qr/[{]/xms, 'a profile that was never fetched is not printed');
    leave();
};

subtest 'a single profile needs a valid handle and windows' => sub {
    plan tests => 5;

    is(fair('--depth', '1') -> {result}[0], 0, 'no handle does nothing');
    like(
        fair('--username', 'a/b') -> {text},
        qr/Invalid\sInstagram\shandle/xms,
        'a bad handle is refused'
    );
    like(
        fair('--username', 'alice', '--profile-ttl-hours', '-1') -> {text},
        qr/--profile-ttl-hours\smust\sbe\s>=\s0/xms,
        'a negative profile window is refused'
    );
    like(
        fair('--username', 'alice', '--posts-ttl-hours', '-1') -> {text},
        qr/--posts-ttl-hours\smust\sbe\s>=\s0/xms,
        'a negative posts window is refused'
    );
    is_deeply(\@requests, [], 'no API call was made');
};

subtest 'two profiles are analysed and overlaid' => sub {
    plan tests => 6;

    workspace();
    my $run = fair(
        '--username',          'alice',
        '--compare-with',      'bob',
        '--depth',             '1',
        '--suspicious-calc',   '--no-cache',
        '--profile-ttl-hours', '1',
        '--posts-ttl-hours',   '1',
    );

    says(
        $run -> {text},
        'Analyzing profile set: alice vs bob (depth=1, posts=3)',
        'the comparison is announced'
    );
    like(
        $run -> {text},
        qr/[@]alice\s<->\s[@]bob:\sconnected\s[(]2\shops[)]/xms,
        'the connection is reported'
    );
    like(
        $run -> {text},
        qr/written\sto\sdata[\/]graph_alice-vs-bob[.]html/xms,
        'the overlay page is announced'
    );
    ok(-e 'data/graph_bob.json', 'each profile was saved');
    like($run -> {text},
        qr/"followers"\s:\s21/xms, 'the main profile is printed');
    is(scalar @requests, $FOUR_PROFILES, 'two profiles with their posts');
    leave();
};

subtest 'a comparison without its main profile prints no profile' => sub {
    plan tests => 1;

    workspace();
    my $run =
      fair('--username', 'nobody', '--compare-with', 'bob', '--depth', '1');
    unlike($run -> {text}, qr/"followers"/xms, 'nothing to print');
    leave();
};

subtest 'a comparison needs valid, distinct handles' => sub {
    plan tests => 6;

    is(fair('--compare-with', 'bob') -> {result}[0],
        0, 'no main handle does nothing');
    is(fair('--username', 'alice', '--compare-with', q{ }) -> {result}[0],
        0, 'no other handle does nothing');
    like(
        fair('--username', 'a b', '--compare-with', 'bob') -> {text},
        qr/Invalid\sInstagram\shandle:\sa\sb/xms,
        'a bad main handle'
    );
    like(
        fair('--username', 'alice', '--compare-with', 'bob,c-d') -> {text},
        qr/Invalid\sInstagram\shandle:\sc-d/xms,
        'a bad other handle'
    );
    like(
        fair(
            '--username',          'alice', '--compare-with', 'bob',
            '--profile-ttl-hours', '-2'
        ) -> {text},
        qr/--profile-ttl-hours\smust\sbe/xms,
        'a negative profile window'
    );
    like(
        fair(
            '--username',        'alice', '--compare-with', 'bob',
            '--posts-ttl-hours', '-2'
        ) -> {text},
        qr/--posts-ttl-hours\smust\sbe/xms,
        'a negative posts window'
    );
};

subtest 'an overlay of saved profiles reports the bridges' => sub {
    plan tests => 5;

    workspace();
    save_profile_graph('alice', ['alice', 'bob']);
    save_profile_graph('bob',   ['bob',   'carol']);
    my $run = fair(
        '--overlay',         'alice,bob',
        '--suspicious-calc', '--output-file',
        'page.html'
    );
    my $default = fair('--overlay', 'alice,bob', '--output-file', q{});

    says(
        $run -> {text},
        "${AT}alice <-> ${AT}bob: connected (direct) alice -> bob",
        'a direct connection is named'
    );
    like(
        $run -> {text},
        qr/present\sin\s2[+]\sprofile\snetworks:\s1/xms,
        'one bridge'
    );
    ok(-e 'page.html', 'the chosen page name is used');
    like(
        $default -> {text},
        qr/written\sto\sdata[\/]graph_alice-vs-bob[.]html/xms,
        'an empty page name falls back to the default'
    );
    ok(-e 'data/graph_alice-vs-bob.json', 'the merged graph is saved');
    leave();
};

subtest 'unconnected profiles are reported as such' => sub {
    plan tests => 2;

    workspace();
    save_profile_graph('alice');
    save_profile_graph('bob');
    my $run = fair('--overlay', 'alice', '--overlay', 'bob');

    says(
        $run -> {text},
        "${AT}alice <-> ${AT}bob: no connection | 0 shared neighbors",
        'no connection'
    );
    like($run -> {text}, qr/networks:\s0/xms, 'no bridges');
    leave();
};

subtest 'only the ten strongest bridges are listed' => sub {
    plan tests => 2;

    workspace();
    my @bridges = map { "bridge$_" } 1 .. $MANY_BRIDGES;
    save_profile_graph('alice', map { ['alice', $_] } @bridges);
    save_profile_graph('bob',   map { ['bob',   $_] } @bridges);
    my $run = fair('--overlay', 'alice,bob');

    like($run -> {text}, qr/networks:\s12/xms, 'every bridge is counted');
    my @listed = $run -> {text} =~ /^\[INFO\]\s{3}bridge/gxms;
    is(scalar @listed, $LISTED, 'only ten are listed');
    leave();
};

subtest 'a large overlay gets a short name' => sub {
    plan tests => 1;

    workspace();
    for my $name ('ann', 'ben', 'cat', 'dan') {
        save_profile_graph($name);
    }
    my $run = fair('--overlay', 'ann,ben,cat,dan');

    like(
        $run -> {text},
        qr/written\sto\sdata[\/]graph_overlay-ann-plus-3[.]html/xms,
        'the page is named after the first profile'
    );
    leave();
};

subtest 'all saved profiles can be overlaid' => sub {
    plan tests => 3;

    workspace();
    save_profile_graph('alice');
    save_profile_graph('bob');
    save_profile_graph('alice_vs_bob');
    save_profile_graph('broken');
    my $overlay = new_graph();
    graph_add_node($overlay, 'x', {overlay_sources => ['alice']});
    save_graph(data_path('graph_old.json'),          $overlay);
    save_graph(data_path('graph_not-a-handle.json'), new_graph());

    my $run = fair('--overlay', ' ALL ', '--overlay', 'broken');

    like(
        $run -> {text},
        qr/Overlaying\s3\ssaved\sprofiles:\sbroken,\salice,\sbob\n/xms,
        'only real profiles are taken, the named one first'
    );
    unlike($run -> {text},
        qr/alice_vs_bob|old/xms, 'earlier overlays are skipped');
    ok(-e 'data/graph_all-profiles.html', 'the page for all is written');
    leave();
};

subtest 'a profile name that only looks like an overlay is kept' => sub {
    plan tests => 1;

    workspace();
    save_profile_graph('alice');
    save_profile_graph('x_vs_y');
    my $run = fair('--overlay', 'all');

    like(
        $run -> {text},
        qr/profiles:\salice,\sx_vs_y/xms,
        'a name whose parts are not saved is a profile'
    );
    leave();
};

subtest 'an overlay needs enough saved profiles' => sub {
    plan tests => 4;

    workspace();
    save_profile_graph('alice');

    like(
        fair('--overlay', 'all') -> {text},
        qr/--overlay\sall\sfound\sfewer\sthan\stwo/xms,
        'all needs two'
    );
    like(
        fair('--overlay', 'alice') -> {text},
        qr/needs\sat\sleast\stwo\sdifferent\sprofiles/xms,
        'one is not enough'
    );
    like(
        fair('--overlay', 'alice,b+c') -> {text},
        qr/Invalid\sInstagram\shandle:\sb[+]c/xms,
        'a bad handle'
    );
    like(
        fair('--overlay', 'alice,bob') -> {text},
        qr/No\ssaved\sanalysis\sfor\s[@]bob.*--username\sbob/xms,
        'a missing analysis is named with its fix'
    );
    leave();
};

subtest 'an overlay that cannot be drawn or reported says so' => sub {
    plan tests => 2;

    workspace();
    save_profile_graph('alice');
    save_profile_graph('bob');
    no warnings 'once';
    local *FAIR::Component::Visualization::Render::new = sub { return 0 };
    local *FAIR::Component::Graph::Connection::new     = sub { return 0 };
    my $run = fair('--overlay', 'alice,bob');

    like(
        $run -> {text},
        qr/Failed\sto\sgenerate\sHTML\sgraph/xms,
        'the failure is reported'
    );
    unlike($run -> {text}, qr/<->/xms, 'no pairs are reported');
    leave();
};

subtest 'the overlay flag wins over the comparison' => sub {
    plan tests => 1;

    local $SIG{__WARN__} = sub { return };
    like(fair('--compare-with', 'bob', '--overlay', 'alice') -> {text},
        qr/needs\sat\sleast\stwo/xms, 'the overlay rules apply');
};

subtest 'the comparison flag wins over a single profile' => sub {
    plan tests => 1;

    like(fair('--username', 'alice', '--compare-with', 'alice') -> {text},
        qr/must\sbe\sdifferent/xms, 'the comparison rules apply');
};

subtest 'the commands reject arguments of the wrong shape' => sub {
    plan tests => 3;

    throws_ok { FAIR::Network::Run -> new('--help') }
    qr/did\snot\spass\stype\sconstraint/xms, 'the arguments are a list';
    throws_ok { FAIR::Network::Help -> new([[]]) }
    qr/did\snot\spass\stype\sconstraint/xms, 'the arguments are strings';
    throws_ok { FAIR::Network::Overlay -> new() }
    qr/Wrong\snumber\sof\sparameters/xms, 'the arguments are required';
};

subtest 'the other commands check their arguments too' => sub {
    plan tests => 2;

    throws_ok { FAIR::Network::Profile -> new({}) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a profile wants a list';
    throws_ok { FAIR::Network::Compare -> new(undef) }
    qr/did\snot\spass\stype\sconstraint/xms, 'a comparison wants a list';
};

chdir $origin or croak "cannot return to $origin: $OS_ERROR";
